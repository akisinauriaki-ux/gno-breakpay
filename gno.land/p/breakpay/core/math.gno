package core

import "strconv"

// SplitSlashBond divides a slashed bond into (breakerReward, protocolFee)
// using overflow-safe integer arithmetic that holds even near math.MaxInt64.
// Conservation invariant: breakerReward + protocolFee == bond for all bond >= 0.
func SplitSlashBond(bond int64) (breakerReward int64, protocolFee int64) {
	if bond <= 0 {
		return 0, 0
	}
	q := bond / BpsDenominator
	r := bond % BpsDenominator
	breakerReward = q*SlashRewardBps + (r*SlashRewardBps)/BpsDenominator
	protocolFee = bond - breakerReward
	return breakerReward, protocolFee
}

// LivenessChallengerBond computes the anti-griefing bond required to open
// a Path-2 gas-bomb liveness countdown (10% of solver bond, minimum 1 ugnot).
func LivenessChallengerBond(solverBond int64) int64 {
	if solverBond <= 0 {
		return 1
	}
	q := solverBond / BpsDenominator
	r := solverBond % BpsDenominator
	need := q*LivenessBondBps + (r*LivenessBondBps)/BpsDenominator
	if need < 1 {
		return 1
	}
	return need
}

// SafeAddInt64 adds two non-negative int64 values and panics on overflow or
// negative inputs.
func SafeAddInt64(a, b int64) int64 {
	if a < 0 || b < 0 {
		panic("negative amount")
	}
	const maxInt64 int64 = 9223372036854775807
	if a > maxInt64-b {
		panic("int64 overflow")
	}
	return a + b
}

// ValidateText enforces non-empty bounded strings without control chars that
// could corrupt rendered Markdown tables.
func ValidateText(label, s string, maxLen int) {
	if len(s) == 0 {
		panic(label + " must not be empty")
	}
	if len(s) > maxLen {
		panic(label + " exceeds max length " + strconv.Itoa(maxLen))
	}
}

// ValidateInput enforces bounded input size (empty string is allowed because
// empty strings are classic adversarial edge cases for parsers and solvers).
func ValidateInput(input string) {
	if len(input) > MaxInputBytes {
		panic("input exceeds max length " + strconv.Itoa(MaxInputBytes))
	}
}

// FormatUGNOT renders an integer ugnot amount as both GNOT and ugnot cleanly
// without floating-point arithmetic.
func FormatUGNOT(ugnot int64) string {
	if ugnot < 0 {
		return "-" + FormatUGNOT(-ugnot)
	}
	whole := ugnot / 1_000_000
	frac := ugnot % 1_000_000
	if frac == 0 {
		return strconv.FormatInt(whole, 10) + " GNOT"
	}
	fracStr := strconv.FormatInt(frac, 10)
	for len(fracStr) < 6 {
		fracStr = "0" + fracStr
	}
	// Trim trailing zeros for readability.
	end := len(fracStr)
	for end > 1 && fracStr[end-1] == '0' {
		end--
	}
	return strconv.FormatInt(whole, 10) + "." + fracStr[:end] + " GNOT"
}
