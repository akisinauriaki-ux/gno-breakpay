// Package hunter implements BreakPay's deterministic adversarial corpus
// fuzzer & counter-example finder. It discovers crashing, non-deterministic,
// or invariant-violating inputs against candidate /p/ solvers and formats
// ready-to-broadcast BreakFast or Commit-Reveal gnokey commands.
package hunter

import (
	"errors"
	"fmt"
	"math/bits"
	"strconv"
	"strings"
)

// ErrNilSolver indicates a caller passed a nil candidate function.
var ErrNilSolver = errors.New("solver function must not be nil")

// SolverFunc mirrors gno.land/p/breakpay/core.SolverFunc.
type SolverFunc func(input string) string

// Finding captures a proven counter-example discovered by HuntAMM.
type Finding struct {
	Found         bool   `json:"found"`
	ProbesTested  int    `json:"probes_tested"`
	CounterInput  string `json:"counter_input,omitempty"`
	ExpectedOut   string `json:"expected_output,omitempty"`
	ActualOut     string `json:"actual_output,omitempty"`
	Category      string `json:"category,omitempty"` // "panic", "non_deterministic", "spec_violation"
	Reason        string `json:"reason,omitempty"`
	GnokeyCommand string `json:"gnokey_command,omitempty"`
}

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

// ReferenceAMMSwap computes the exact 128-bit overflow-free floor
// constant-product swap matching gno.land/p/breakpay/demo_solvers.AmmClean
// bit-for-bit across the entire positive int64 domain.
//
// Mathematical safety proof for all 0 < x, y, dx <= math.MaxInt64:
//   - denom = uint64(x) + uint64(dx) <= 2^64 - 2 (no uint64 overflow).
//   - dx < denom => dx*y < denom*y < denom*2^63 => hi < denom (bits.Div64 never panics).
//   - dy = floor(dx*y/denom) < y <= math.MaxInt64 (always fits in int64).
func ReferenceAMMSwap(input string) string {
	x, y, dx, ok := ParseSwapInput(input)
	if !ok || x <= 0 || y <= 0 || dx <= 0 {
		return "ERR"
	}
	hi, lo := bits.Mul64(uint64(dx), uint64(y))
	denom := uint64(x) + uint64(dx)
	dy, _ := bits.Div64(hi, lo, denom)
	return strconv.FormatUint(dy, 10)
}

// AdversarialAMMCorpus returns a curated, deterministic corpus targeting
// classic AI-slop failures: division-by-zero, rounding-up k-invariant drains,
// negative reserves, int64 multiplication/addition overflows, and malformed CSV.
func AdversarialAMMCorpus() []string {
	return []string{
		"0,1000,0",
		"1000,1000,100",
		"1000,1000,1",
		"3,5,2",
		"-10,1000,10",
		"1000,-10,10",
		"1000,1000,-1",
		"0,0,0",
		"9223372036854775807,100,10",
		"1000000000000,1000000000000,1000000000",
		"",
		"not,a,number",
		"1000,1000",
		"1000,1000,1000",
	}
}

func safeInvoke(fn SolverFunc, input string) (out string, panicked bool, panicMsg string) {
	defer func() {
		if r := recover(); r != nil {
			panicked = true
			panicMsg = fmt.Sprint(r)
		}
	}()
	return fn(input), false, ""
}

// HuntAMM executes every probe in corpus (or AdversarialAMMCorpus if empty)
// against solver using Dual-Call Determinism + Panic Recovery + ReferenceAMMSwap,
// returning the first proven counter-example ready for on-chain slashing.
func HuntAMM(solver SolverFunc, corpus []string, arenaPkgPath string, subID uint64) (Finding, error) {
	if solver == nil {
		return Finding{}, ErrNilSolver
	}
	if len(corpus) == 0 {
		corpus = AdversarialAMMCorpus()
	}

	tested := 0
	for _, probe := range corpus {
		tested++
		expected := ReferenceAMMSwap(probe)
		out1, pan1, msg1 := safeInvoke(solver, probe)
		out2, pan2, msg2 := safeInvoke(solver, probe)

		if pan1 || pan2 {
			msg := msg1
			if !pan1 {
				msg = msg2
			}
			return Finding{
				Found:         true,
				ProbesTested:  tested,
				CounterInput:  probe,
				ExpectedOut:   expected,
				Category:      "panic",
				Reason:        "panic: " + msg,
				GnokeyCommand: FormatBreakFastCmd(arenaPkgPath, subID, probe),
			}, nil
		}
		if out1 != out2 {
			return Finding{
				Found:         true,
				ProbesTested:  tested,
				CounterInput:  probe,
				ExpectedOut:   expected,
				ActualOut:     out1 + " != " + out2,
				Category:      "non_deterministic",
				Reason:        fmt.Sprintf("non-deterministic closure: out1=%q out2=%q", out1, out2),
				GnokeyCommand: FormatBreakFastCmd(arenaPkgPath, subID, probe),
			}, nil
		}
		if out1 != expected {
			return Finding{
				Found:         true,
				ProbesTested:  tested,
				CounterInput:  probe,
				ExpectedOut:   expected,
				ActualOut:     out1,
				Category:      "spec_violation",
				Reason:        fmt.Sprintf("spec violation: got %q want %q", out1, expected),
				GnokeyCommand: FormatBreakFastCmd(arenaPkgPath, subID, probe),
			}, nil
		}
	}
	return Finding{Found: false, ProbesTested: tested}, nil
}

// FormatBreakFastCmd formats the exact Onyx gnokey command to claim the 95%
// slashing payout using the discovered counter-example input.
func FormatBreakFastCmd(arenaPkgPath string, subID uint64, input string) string {
	if arenaPkgPath == "" {
		arenaPkgPath = "gno.land/r/breakpay/arena"
	}
	return fmt.Sprintf(
		"gnokey maketx call -pkgpath %q -func BreakFast -args %d -args %q -gas-fee 1000000ugnot -gas-wanted 5000000 -broadcast -chainid onyx-1 -remote https://rpc.onyx.testnets.gno.land:443 <KEY>",
		arenaPkgPath,
		subID,
		input,
	)
}

// BuiltinDemoSolver returns one of BreakPay's built-in demo solver profiles
// ("slop_panic", "slop_rounding", "stateful_closure", or "clean") for instant
// offline/MCP demonstrations.
func BuiltinDemoSolver(profile string) (SolverFunc, error) {
	switch profile {
	case "slop_panic":
		return func(input string) string {
			x, y, dx, ok := ParseSwapInput(input)
			if !ok {
				return "ERR"
			}
			return strconv.FormatInt((dx*y)/(x+dx), 10)
		}, nil
	case "slop_rounding":
		return func(input string) string {
			x, y, dx, ok := ParseSwapInput(input)
			if !ok || x <= 0 || y <= 0 || dx <= 0 {
				return "ERR"
			}
			denom := x + dx
			return strconv.FormatInt((dx*y+denom-1)/denom, 10)
		}, nil
	case "stateful_closure":
		calls := 0
		return func(input string) string {
			calls++
			if calls%2 == 1 {
				return ReferenceAMMSwap(input)
			}
			return "999999"
		}, nil
	case "clean":
		return ReferenceAMMSwap, nil
	default:
		return nil, fmt.Errorf("unknown solver profile %q", profile)
	}
}
