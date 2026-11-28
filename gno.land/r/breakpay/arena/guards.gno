package arena

import (
	"chain"
	"chain/runtime"
	"strconv"

	"gno.land/p/breakpay/core"
)

// RegisterGuard registers a live Gno.land realm under BreakPay Engine 2
// (Standing Trustless Bug Bounty + Automatic Emergency Circuit Breaker).
//
// The caller must fund the arena with at least 1 ugnot in the same transaction
// (either via -send on maketx call or banker transfer before calling in maketx run).
// probe must return (true, ...) at registration time so broken realms cannot
// register pre-broken bounties.
func RegisterGuard(
	cur realm,
	name string,
	realmPkgPath string,
	withdrawDelayBlocks int64,
	probe core.HealthProbeFunc,
	pauseHook func(cur realm),
) uint64 {
	enterGuard()
	defer exitGuard()

	core.ValidateText("name", name, core.MaxTitleBytes)
	core.ValidateText("realmPkgPath", realmPkgPath, core.MaxPkgPathBytes)
	if probe == nil {
		panic("health probe must not be nil")
	}
	if withdrawDelayBlocks == 0 {
		withdrawDelayBlocks = core.DefaultWithdrawDelay
	}
	if withdrawDelayBlocks < core.MinWithdrawDelay {
		panic("withdraw delay below minimum blocks")
	}

	ok, reason := probe()
	if !ok {
		panic("target realm must be healthy at registration: " + reason)
	}

	bounty := claimReceivedUGNOT(cur, 1)
	id := uint64(len(guards) + 1)
	g := &LiveGuard{
		ID:                  id,
		Name:                name,
		RealmPkgPath:        realmPkgPath,
		Sponsor:             cur.Previous().Address(),
		Bounty:              bounty,
		WithdrawDelayBlocks: withdrawDelayBlocks,
		Status:              GuardActive,
		Probe:               probe,
		PauseHook:           pauseHook,
	}
	guards = append(guards, g)

	chain.Emit(
		"BreakPayGuardRegistered",
		"guardID", strconv.FormatUint(id, 10),
		"name", name,
		"realm", realmPkgPath,
		"bounty", strconv.FormatInt(bounty, 10),
	)
	return id
}

// TopUpGuard adds additional ugnot to an active Engine 2 bug bounty.
func TopUpGuard(cur realm, guardID uint64) int64 {
	enterGuard()
	defer exitGuard()

	g := mustGetGuard(guardID)
	if g.Status != GuardActive {
		panic("guard is not active")
	}
	added := claimReceivedUGNOT(cur, 1)
	g.Bounty = core.SafeAddInt64(g.Bounty, added)
	chain.Emit(
		"BreakPayGuardToppedUp",
		"guardID", strconv.FormatUint(guardID, 10),
		"added", strconv.FormatInt(added, 10),
		"newBounty", strconv.FormatInt(g.Bounty, 10),
	)
	return g.Bounty
}

// RequestWithdrawGuard initiates the mandatory timelock countdown before a
// sponsor can withdraw a standing bug bounty. Prevents sponsors from rugging
// white-hats who are actively preparing an exploit proof.
func RequestWithdrawGuard(cur realm, guardID uint64) int64 {
	enterGuard()
	defer exitGuard()

	g := mustGetGuard(guardID)
	if g.Status != GuardActive {
		panic("guard is not active")
	}
	if cur.Previous().Address() != g.Sponsor {
		panic("only sponsor may request withdrawal")
	}
	if g.WithdrawRequestedAt != 0 {
		panic("withdrawal already requested")
	}
	now := runtime.ChainHeight()
	g.WithdrawRequestedAt = now
	unlockAt := core.SafeAddInt64(now, g.WithdrawDelayBlocks)
	chain.Emit(
		"BreakPayWithdrawRequested",
		"guardID", strconv.FormatUint(guardID, 10),
		"unlockHeight", strconv.FormatInt(unlockAt, 10),
	)
	return unlockAt
}

// CancelWithdrawGuard aborts a pending sponsor withdrawal request.
func CancelWithdrawGuard(cur realm, guardID uint64) {
	enterGuard()
	defer exitGuard()

	g := mustGetGuard(guardID)
	if g.Status != GuardActive {
		panic("guard is not active")
	}
	if cur.Previous().Address() != g.Sponsor {
		panic("only sponsor may cancel withdrawal")
	}
	g.WithdrawRequestedAt = 0
}

// ExecuteWithdrawGuard completes a timelocked withdrawal after the mandatory
// delay has elapsed. If an exploit succeeded during the timelock window, the
// guard status is already GuardTriggered and this panics cleanly.
func ExecuteWithdrawGuard(cur realm, guardID uint64) int64 {
	enterGuard()
	defer exitGuard()

	g := mustGetGuard(guardID)
	if g.Status != GuardActive {
		panic("guard is not active")
	}
	if cur.Previous().Address() != g.Sponsor {
		panic("only sponsor may execute withdrawal")
	}
	if g.WithdrawRequestedAt == 0 {
		panic("no withdrawal request pending")
	}
	unlockAt := core.SafeAddInt64(g.WithdrawRequestedAt, g.WithdrawDelayBlocks)
	if runtime.ChainHeight() < unlockAt {
		panic("withdrawal timelock not yet expired")
	}

	// Checks-Effects-Interactions: update state before transfer.
	amount := g.Bounty
	g.Bounty = 0
	g.Status = GuardWithdrawn
	g.WithdrawRequestedAt = 0
	releaseUGNOT(cur, g.Sponsor, amount)

	chain.Emit(
		"BreakPayGuardWithdrawn",
		"guardID", strconv.FormatUint(guardID, 10),
		"amount", strconv.FormatInt(amount, 10),
	)
	return amount
}

// BeginExploitAttempt is Step 1 of the atomic 3-step maketx run exploit
// sandwich. It verifies that the target realm is healthy BEFORE the exploit
// and pins the attempt to (caller, currentBlockHeight).
//
// Anti-griefing guarantee: an abandoned attempt from an earlier block expires
// automatically once ChainHeight() advances, so no troll can permanently lock
// a guard by calling Begin without Finalize.
func BeginExploitAttempt(cur realm, guardID uint64) {
	enterGuard()
	defer exitGuard()

	g := mustGetGuard(guardID)
	if g.Status != GuardActive {
		panic("guard is not active")
	}
	if g.Bounty <= 0 {
		panic("guard bounty is empty")
	}
	now := runtime.ChainHeight()
	if g.AttemptActive && g.AttemptHeight == now {
		panic("exploit attempt already active in this block")
	}

	ok, reason := g.Probe()
	if !ok {
		panic("target already unhealthy before exploit: " + reason)
	}

	g.AttemptActive = true
	g.AttemptCaller = cur.Previous().Address()
	g.AttemptHeight = now
}

// FinalizeExploitAttempt is Step 3 of the atomic 3-step maketx run sandwich.
// If the target realm's health probe now reports false, BreakPay atomically
// wires the full GNOT bug bounty to the white-hat AND invokes EmergencyPause
// on the target realm in the exact same transaction.
func FinalizeExploitAttempt(cur realm, guardID uint64) (bool, string) {
	enterGuard()
	defer exitGuard()

	g := mustGetGuard(guardID)
	if g.Status != GuardActive {
		panic("guard is not active")
	}
	if !g.AttemptActive {
		panic("no active exploit attempt")
	}
	caller := cur.Previous().Address()
	if g.AttemptCaller != caller {
		panic("exploit attempt caller mismatch")
	}
	now := runtime.ChainHeight()
	if g.AttemptHeight != now {
		panic("exploit attempt must finalize in same block")
	}

	// Clear active lock before evaluating probe.
	g.AttemptActive = false
	g.AttemptCaller = ""
	g.AttemptHeight = 0

	ok, reason := g.Probe()
	if ok {
		return false, "still healthy"
	}

	// Checks-Effects-Interactions: finalize guard state BEFORE payouts or pause hook.
	payout := g.Bounty
	g.Bounty = 0
	g.Status = GuardTriggered
	g.WithdrawRequestedAt = 0
	g.Winner = caller
	g.BreakReason = reason
	g.TriggeredAtHeight = now
	g.PayoutSent = payout
	totalPaidOut = core.SafeAddInt64(totalPaidOut, payout)

	releaseUGNOT(cur, caller, payout)
	if g.PauseHook != nil {
		g.PauseHook(cross(cur))
		g.PausedTriggered = true
	}

	chain.Emit(
		"BreakPayGuardTriggered",
		"guardID", strconv.FormatUint(guardID, 10),
		"winner", string(caller),
		"payout", strconv.FormatInt(payout, 10),
		"paused", strconv.FormatBool(g.PausedTriggered),
		"reason", reason,
	)
	return true, reason
}

// GetGuard returns an immutable value copy of a registered LiveGuard (zero
// mutable pointer escape across realm boundaries).
func GetGuard(guardID uint64) (LiveGuard, bool) {
	if guardID == 0 || guardID > uint64(len(guards)) {
		return LiveGuard{}, false
	}
	cp := *guards[guardID-1]
	cp.Probe = nil
	cp.PauseHook = nil
	return cp, true
}

// GuardCount returns the total number of registered Engine 2 guards.
func GuardCount() int {
	return len(guards)
}

func mustGetGuard(guardID uint64) *LiveGuard {
	if guardID == 0 || guardID > uint64(len(guards)) {
		panic("guard not found")
	}
	return guards[guardID-1]
}
