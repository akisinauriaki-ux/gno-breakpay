package hunter_test

import (
	"errors"
	"math"
	"strconv"
	"strings"
	"testing"

	"github.com/breakpay/breakpay-bot/internal/hunter"
)

func TestHuntAMM_Profiles(t *testing.T) {
	t.Parallel()

	cases := []struct {
		profile      string
		wantFound    bool
		wantCategory string
		wantInput    string
	}{
		{"slop_panic", true, "panic", "0,1000,0"},
		{"slop_rounding", true, "spec_violation", "1000,1000,100"},
		{"stateful_closure", true, "non_deterministic", "0,1000,0"},
		{"clean", false, "", ""},
	}
	for _, tc := range cases {
		t.Run(tc.profile, func(t *testing.T) {
			t.Parallel()
			fn, err := hunter.BuiltinDemoSolver(tc.profile)
			if err != nil {
				t.Fatalf("BuiltinDemoSolver(%q) error: %v", tc.profile, err)
			}
			res, err := hunter.HuntAMM(fn, nil, "gno.land/r/breakpay/arena", 3)
			if err != nil {
				t.Fatalf("HuntAMM error: %v", err)
			}
			if res.Found != tc.wantFound {
				t.Fatalf("Found=%v want %v (res=%+v)", res.Found, tc.wantFound, res)
			}
			if tc.wantFound && res.ProbesTested <= 0 {
				t.Fatalf("expected ProbesTested > 0, got %d", res.ProbesTested)
			}
			if !tc.wantFound && res.ProbesTested != len(hunter.AdversarialAMMCorpus()) {
				t.Fatalf("clean solver should run full corpus (%d), got %d", len(hunter.AdversarialAMMCorpus()), res.ProbesTested)
			}
			if res.Category != tc.wantCategory {
				t.Fatalf("Category=%q want %q", res.Category, tc.wantCategory)
			}
			if tc.wantInput != "" && res.CounterInput != tc.wantInput {
				t.Fatalf("CounterInput=%q want %q", res.CounterInput, tc.wantInput)
			}
			if tc.wantFound && !strings.Contains(res.GnokeyCommand, "BreakFast") {
				t.Fatalf("expected BreakFast gnokey command, got %q", res.GnokeyCommand)
			}
		})
	}
}

func TestHuntAMM_ErrorsAndEdges(t *testing.T) {
	t.Parallel()

	if _, err := hunter.HuntAMM(nil, nil, "", 1); !errors.Is(err, hunter.ErrNilSolver) {
		t.Fatalf("expected ErrNilSolver, got %v", err)
	}
	if _, err := hunter.BuiltinDemoSolver("nonexistent"); err == nil {
		t.Fatal("expected error for unknown profile")
	}
	// Verify second-call panic branch is caught cleanly.
	calls := 0
	secondCallPanic := func(in string) string {
		calls++
		if calls == 2 {
			panic("boom on second call")
		}
		return hunter.ReferenceAMMSwap(in)
	}
	res, err := hunter.HuntAMM(secondCallPanic, []string{"1000,1000,100"}, "", 9)
	if err != nil || !res.Found || res.Category != "panic" || !strings.Contains(res.Reason, "boom on second call") {
		t.Fatalf("expected second-call panic finding, got res=%+v err=%v", res, err)
	}
	if !strings.Contains(res.GnokeyCommand, "gno.land/r/breakpay/arena") {
		t.Fatalf("expected default arena pkg path in command, got %q", res.GnokeyCommand)
	}
}

func TestParseSwapInput(t *testing.T) {
	t.Parallel()

	x, y, dx, ok := hunter.ParseSwapInput(" 100 , 200 , 50 ")
	if !ok || x != 100 || y != 200 || dx != 50 {
		t.Fatalf("expected (100,200,50,true), got (%d,%d,%d,%v)", x, y, dx, ok)
	}
	for _, bad := range []string{"", "1,2", "1,2,3,4", "bad,2,3", "1,bad,3", "1,2,bad"} {
		if _, _, _, ok := hunter.ParseSwapInput(bad); ok {
			t.Fatalf("ParseSwapInput(%q) must return ok=false", bad)
		}
	}
}

func TestReferenceAMMSwap_OverflowAndInvariant(t *testing.T) {
	t.Parallel()

	cases := []struct {
		in   string
		want string
	}{
		{"1000,1000,100", "90"},
		{"1000,1000,1000", "500"},
		{"0,1000,10", "ERR"},
		{"1000,0,10", "ERR"},
		{"1000,1000,0", "ERR"},
		{"-1,1000,10", "ERR"},
		{"9223372036854775807,100,10", "0"},
		{"1000000000000,1000000000000,1000000000", "999000999"},
		{"1,9223372036854775807,9223372036854775806", "9223372036854775806"},
		{"bad", "ERR"},
		{"1,bad,3", "ERR"},
		{"1,2,bad", "ERR"},
	}
	for _, tc := range cases {
		if got := hunter.ReferenceAMMSwap(tc.in); got != tc.want {
			t.Fatalf("ReferenceAMMSwap(%q) = %q, want %q", tc.in, got, tc.want)
		}
	}
}

func FuzzReferenceAMMSwap(f *testing.F) {
	f.Add("1000,1000,100")
	f.Add("0,0,0")
	f.Add("9223372036854775807,10,10")
	f.Add("1000000000000,1000000000000,1000000000")
	f.Add("")

	f.Fuzz(func(t *testing.T, input string) {
		out := hunter.ReferenceAMMSwap(input)
		if out == "ERR" {
			return
		}
		dy, err := strconv.ParseInt(out, 10, 64)
		if err != nil || dy < 0 {
			t.Fatalf("invalid output %q for input %q", out, input)
		}
		x, y, dx, ok := hunter.ParseSwapInput(input)
		if !ok || x <= 0 || y <= 0 || dx <= 0 {
			t.Fatalf("non-ERR output %q for invalid input %q", out, input)
		}
		if dy > y {
			t.Fatalf("dy (%d) > y (%d) for input %q", dy, y, input)
		}
		// Check exact k-invariant whenever products fit cleanly in int64.
		if x < 1_000_000_000 && y < 1_000_000_000 && dx < 1_000_000_000 && x+dx < math.MaxInt64/y {
			if (x+dx)*(y-dy) < x*y {
				t.Fatalf("k-invariant broken for %q: dy=%d", input, dy)
			}
		}
	})
}
