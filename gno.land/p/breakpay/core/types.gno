// Package core provides stateless types, overflow-safe accounting math,
// domain-separated commit-reveal hashing, and Onyx gnoweb transaction link
// builders shared by BreakPay realms and external Gno builders.
package core

// VerificationMode defines the mathematically exact on-chain verification
// pattern used by a BreakPay Engine 1 bounty.
type VerificationMode uint8

const (
	// ModeInvariant checks round-trip, conservation, or crash-freedom invariants.
	ModeInvariant VerificationMode = iota
	// ModeDifferential compares a candidate /p/ solver against a reference function.
	ModeDifferential
	// ModeWitness verifies a hard-to-compute output via a fast O(N) predicate.
	ModeWitness
)

// String returns the human-readable verification mode label.
func (m VerificationMode) String() string {
	switch m {
	case ModeInvariant:
		return "Invariant"
	case ModeDifferential:
		return "Differential"
	case ModeWitness:
		return "Witness"
	default:
		return "Unknown"
	}
}

// Valid reports whether m is a defined verification mode.
func (m VerificationMode) Valid() bool {
	return m <= ModeWitness
}

// SolverFunc is a pure stateless function exported from a /p/ package.
// Taking an immutable string input and returning a string prevents shared
// mutable slice aliasing across calls.
type SolverFunc func(input string) string

// SpecCheckFunc deterministically verifies whether output satisfies the
// bounty specification for input.
type SpecCheckFunc func(input string, output string) bool

// HealthProbeFunc is a read-only invariant check registered by a live /r/
// realm under BreakPay Engine 2. Returning ok == false proves a live exploit
// violated the target realm's safety invariant.
type HealthProbeFunc func() (ok bool, reason string)

// DenomUGNOT is the canonical native denomination on Gno.land.
const DenomUGNOT = "ugnot"

// Hard protocol safety bounds preventing storage bloat and gas griefing.
const (
	MaxInputBytes           = 4096
	MaxTitleBytes           = 120
	MaxPkgPathBytes         = 160
	MaxSmokeInputs          = 16
	MaxSubmissionsPerBounty = 64
	MaxOpenChallengesPerSub = 8
	MinWithdrawDelay        = int64(10)
	DefaultWithdrawDelay    = int64(50)
	MinChallengeBlocks      = int64(1)
	MinLivenessBlocks       = int64(1)
	SlashRewardBps          = int64(9500) // 95.00% to breaker
	ProtocolBurnBps         = int64(500)  // 5.00% retained/burned to block self-break wash
	LivenessBondBps         = int64(1000) // 10.00% anti-griefing challenger bond
	BpsDenominator          = int64(10000)
)
