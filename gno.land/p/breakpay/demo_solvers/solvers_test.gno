package demo_solvers

import "testing"

func TestSolvers_SmokeVsAdversarial(t *testing.T) {
	// Notice AmmSlopPanic passes the naive happy-path smoke input "1000,1000,100"
	if !AmmInvariantSpec("1000,1000,100", AmmSlopPanic("1000,1000,100")) {
		t.Fatalf("expected AmmSlopPanic to pass happy-path smoke input")
	}
	// Notice AmmSlopRounding passes exact divisible input "1000,1000,1000" -> 500
	if !AmmInvariantSpec("1000,1000,1000", AmmSlopRounding("1000,1000,1000")) {
		t.Fatalf("expected AmmSlopRounding to pass divisible smoke input")
	}
	// AmmSlopRounding FAILS k-invariant on non-divisible input "1000,1000,100" (returns 91 instead of 90!)
	if AmmInvariantSpec("1000,1000,100", AmmSlopRounding("1000,1000,100")) {
		t.Fatalf("expected AmmSlopRounding to fail k-invariant on 1000,1000,100")
	}
	// AmmClean passes every adversarial edge case cleanly
	edges := []string{"", "garbage", "0,1000,0", "-5,1000,10", "1000,1000,100", "1000,1000,1000", "9223372036854775807,100,10"}
	for _, in := range edges {
		if !AmmInvariantSpec(in, AmmClean(in)) {
			t.Fatalf("AmmClean failed on %q", in)
		}
	}
}
