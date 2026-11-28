// Package arena implements BreakPay — the Dual-Engine Zero-Committee Bug
// Bounty & Anti-Slop Verification Protocol for Gno.land:
//
//   - Engine 2 (Live Realm Guards): Standing trustless bug bounties + atomic
//     3-step maketx run exploit verification + automatic EmergencyPause hooks
//   - timelocked sponsor withdrawals.
//   - Engine 1 (Anti-Slop /p/ Glass Cage): Deterministic /p/ code bounties
//     (Invariant, Differential, Witness modes) with refundable security bonds,
//     standard-Go recover() crash catching (100% live-Onyx safe), dual-call
//     determinism checks, 2-path gas-bomb liveness countdowns, and optional
//     2-step commit-reveal anti-front-running.
package arena

import (
	"chain"
	"chain/banker"
	"chain/runtime/unsafe"

	"gno.land/p/breakpay/core"
)

// GuardStatus represents the lifecycle of an Engine 2 Live Realm Bug Bounty.
type GuardStatus uint8

const (
	GuardActive GuardStatus = iota
	GuardTriggered
	GuardWithdrawn
)

func (s GuardStatus) String() string {
	switch s {
	case GuardActive:
		return "ACTIVE"
	case GuardTriggered:
		return "TRIGGERED"
	case GuardWithdrawn:
		return "WITHDRAWN"
	default:
		return "UNKNOWN"
	}
}

// BountyStatus represents the lifecycle of an Engine 1 Anti-Slop /p/ Bounty.
type BountyStatus uint8

const (
	BountyOpen BountyStatus = iota
	BountySettled
	BountyCancelled
)

func (s BountyStatus) String() string {
	switch s {
	case BountyOpen:
		return "OPEN"
	case BountySettled:
		return "SETTLED"
	case BountyCancelled:
		return "CANCELLED"
	default:
		return "UNKNOWN"
	}
}

// SubStatus represents the lifecycle of a /p/ solver submission inside the Glass Cage.
type SubStatus uint8

const (
	SubActive SubStatus = iota
	SubSlashed
	SubWon
	SubRefunded
)

func (s SubStatus) String() string {
	switch s {
	case SubActive:
		return "ACTIVE"
	case SubSlashed:
		return "SLASHED"
	case SubWon:
		return "WINNER"
	case SubRefunded:
		return "REFUNDED"
	default:
		return "UNKNOWN"
	}
}

// LivenessStatus represents the lifecycle of a Path-2 Gas-Bomb Liveness Challenge.
type LivenessStatus uint8

const (
	LivenessOpen LivenessStatus = iota
	LivenessProvenAlive
	LivenessSlashedDefault
	LivenessSlashedInvalid
)

func (s LivenessStatus) String() string {
	switch s {
	case LivenessOpen:
		return "OPEN"
	case LivenessProvenAlive:
		return "PROVEN_ALIVE"
	case LivenessSlashedDefault:
		return "SLASHED_TIMEOUT"
	case LivenessSlashedInvalid:
		return "SLASHED_INVALID"
	default:
		return "UNKNOWN"
	}
}

// LiveGuard is an Engine 2 standing bug bounty + atomic circuit breaker
// protecting a deployed Gno.land realm.
type LiveGuard struct {
	ID                  uint64
	Name                string
	RealmPkgPath        string
	Sponsor             address
	Bounty              int64
	WithdrawDelayBlocks int64
	WithdrawRequestedAt int64 // 0 = no pending withdrawal
	Status              GuardStatus
	Probe               core.HealthProbeFunc
	PauseHook           func(cur realm)

	// Same-block atomic exploit sandwich state (auto-expires next block).
	AttemptActive bool
	AttemptCaller address
	AttemptHeight int64

	// Audit receipt populated on Triggered.
	Winner            address
	BreakReason       string
	TriggeredAtHeight int64
	PayoutSent        int64
	PausedTriggered   bool
}

// Bounty is an Engine 1 deterministic /p/ code bounty.
type Bounty struct {
	ID              uint64
	Title           string
	Description     string
	Mode            core.VerificationMode
	Sponsor         address
	Prize           int64
	MinBond         int64
	ChallengeBlocks int64
	LivenessBlocks  int64
	CommitThreshold int64 // bonds >= threshold require 2-step commit-reveal
	SmokeInputs     []string
	Spec            core.SpecCheckFunc
	Status          BountyStatus
	CreatedAtHeight int64
	WinnerSubID     uint64
	WinnerAddr      address
	SubIDs          []uint64
}

// Submission is a /p/ pure-function candidate competing inside an Engine 1 bounty.
type Submission struct {
	ID                uint64
	BountyID          uint64
	Owner             address
	PkgPath           string
	Fn                core.SolverFunc
	Bond              int64
	SubmittedAtHeight int64
	ChallengeEndsAt   int64
	Status            SubStatus
	OpenChallenges    int
	Breaker           address
	BreakInput        string
	BreakReason       string
	BreakerReward     int64
}

// CommitRecord stores a 2-step anti-front-running commitment for a submission.
type CommitRecord struct {
	Hash         string
	CommitHeight int64
	Used         bool
}

// LivenessChallenge is a Path-2 gas-bomb / cross-realm-abort countdown trap.
type LivenessChallenge struct {
	ID             uint64
	SubID          uint64
	Challenger     address
	ChallengerBond int64
	Input          string
	CreatedHeight  int64
	DeadlineHeight int64
	Status         LivenessStatus
	Note           string
}

// Persistent realm storage (append-only slices indexed by ID-1 for deterministic O(1) lookup
// and bounded pagination without non-deterministic map iteration).
var (
	selfAddr            = chain.PackageAddress(unsafe.CurrentRealm().PkgPath())
	guards              []*LiveGuard
	bounties            []*Bounty
	submissions         []*Submission
	challenges          []*LivenessChallenge
	commits             = make(map[string]*CommitRecord) // key: "<subID>:<breakerAddr>"
	totalAccountedUGNOT int64                            // global solvency invariant: arenaBalance >= totalAccountedUGNOT
	protocolFees        int64                            // 5% anti-self-break protocol reserve
	totalPaidOut        int64
	totalSlashed        int64
	reentryLocked       bool
)

func enterGuard() {
	if reentryLocked {
		panic("reentrant call blocked")
	}
	reentryLocked = true
}

func exitGuard() {
	reentryLocked = false
}

// claimReceivedUGNOT measures genuine newly-arrived ugnot sitting in this
// realm's banker balance above totalAccountedUGNOT.
//
// Security rationale (Interrealm Phase 3): relying on unsafe.OriginSend()
// inside maketx run scripts is vulnerable to phantom-payment spoofing where an
// intermediate script spends its send-envelope elsewhere. Measuring the actual
// banker balance delta works safely for BOTH direct maketx call (-send) AND
// maketx run transfers while preserving the global solvency invariant:
//
//	banker.GetCoin(arenaAddr, "ugnot") >= totalAccountedUGNOT.
func claimReceivedUGNOT(cur realm, minRequired int64) int64 {
	if minRequired <= 0 {
		panic("minRequired must be positive")
	}
	bkr := banker.NewReadonlyBanker()
	bal := bkr.GetCoin(cur.Address(), core.DenomUGNOT)
	received := bal - totalAccountedUGNOT
	if received < minRequired {
		panic("insufficient ugnot received by arena")
	}
	totalAccountedUGNOT = core.SafeAddInt64(totalAccountedUGNOT, received)
	return received
}

// releaseUGNOT debits totalAccountedUGNOT BEFORE transferring native ugnot
// (strict Checks-Effects-Interactions).
func releaseUGNOT(cur realm, to address, amount int64) {
	if amount <= 0 {
		return
	}
	if amount > totalAccountedUGNOT {
		panic("accounting underflow")
	}
	totalAccountedUGNOT -= amount
	bkr := banker.NewBanker(banker.BankerTypeRealmSend, cur)
	bkr.SendCoins(cur.Address(), to, chain.Coins{{Denom: core.DenomUGNOT, Amount: amount}})
}

// CheckArenaSolvency is BreakPay's own self-invariant probe: the realm's
// actual ugnot balance must always cover 100% of accounted bounties, bonds,
// and burned anti-slop reserves. Uses dynamic package address so it remains
// accurate under any deployment namespace on Onyx or mainnet.
func CheckArenaSolvency() (bool, string) {
	bal := banker.NewReadonlyBanker().GetCoin(selfAddr, core.DenomUGNOT)
	if bal < totalAccountedUGNOT {
		return false, "arena insolvent: balance < totalAccountedUGNOT"
	}
	return true, "ok"
}
