// Package demo_solvers provides pure stateless /p/ AMM swap solver candidates
// and a deterministic invariant/differential verifier for BreakPay Engine 1's
// live Onyx Glass Cage demonstration:
//   - AmmSlopPanic:    passes smoke tests, crashes on zero-reserve input ("0,0,10")
//   - AmmSlopRounding: never panics, subtly rounds UP and violates k-invariant
//   - AmmClean:        overflow-safe floor-rounding AMM that survives every attack
package demo_solvers

import (
	"math/bits"
	"strconv"
	"strings"
)

// ParseSwapInput parses "reserveIn,reserveOut,amountIn" into three int64 values.
func ParseSwapInput(input string) (x, y, dx int64, ok bool) {
	parts := strings.Split(input, ",")
	if len(parts) != 3 {
		return 0, 0, 0, false
	}
	var err error
	x, err = strconv.ParseInt(strings.TrimSpace(parts[0]), 10, 64)
	if err != nil {
		return 0, 0, 0, false
	}
	y, err = strconv.ParseInt(strings.TrimSpace(parts[1]), 10, 64)
	if err != nil {
		return 0, 0, 0, false
	}
	dx, err = strconv.ParseInt(strings.TrimSpace(parts[2]), 10, 64)
	if err != nil {
		return 0, 0, 0, false
	}
	return x, y, dx, true
}

// AmmSlopPanic simulates lazy AI-generated code: works on happy-path inputs
// like "1000,1000,100" but PANICS with division-by-zero when x+dx == 0.
func AmmSlopPanic(input string) string {
	x, y, dx, ok := ParseSwapInput(input)
	if !ok {
		return "ERR"
	}
	// BUG: misses x <= 0 || y <= 0 || dx <= 0 guard -> divides by zero on "0,1000,0"!
	dy := (dx * y) / (x + dx)
	return strconv.FormatInt(dy, 10)
}

// AmmSlopRounding simulates subtle AI slop that never panics and passes basic
// positive-output checks, yet rounds UP by 1 unit — draining the AMM pool by
// breaking the constant-product invariant (x+dx)*(y-dy) >= x*y!
func AmmSlopRounding(input string) string {
	x, y, dx, ok := ParseSwapInput(input)
	if !ok || x <= 0 || y <= 0 || dx <= 0 {
		return "ERR"
	}
	denom := x + dx
	// BUG: ceiling division rounds output UP in attacker's favor!
	dy := (dx*y + denom - 1) / denom
	return strconv.FormatInt(dy, 10)
}

// AmmClean is a rock-solid, panic-free, exact 128-bit overflow-free constant-product
// swap solver that strictly preserves (x+dx)*(y-dy) >= x*y across the entire positive int64 domain.
func AmmClean(input string) string {
	x, y, dx, ok := ParseSwapInput(input)
	if !ok || x <= 0 || y <= 0 || dx <= 0 {
		return "ERR"
	}
	hi, lo := bits.Mul64(uint64(dx), uint64(y))
	denom := uint64(x) + uint64(dx)
	dy, _ := bits.Div64(hi, lo, denom)
	return strconv.FormatUint(dy, 10)
}

// AmmInvariantSpec deterministically checks whether output satisfies the
// constant-product AMM specification for any arbitrary string input:
//   - Invalid or non-positive inputs MUST return "ERR" (never panic).
//   - Valid inputs MUST return exact floor(dx*y/(x+dx)) preserving k-invariant.
func AmmInvariantSpec(input string, output string) bool {
	expected := AmmClean(input)
	return output == expected
}
