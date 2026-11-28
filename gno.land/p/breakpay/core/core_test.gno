package core

import (
	"strings"
	"testing"
)

func TestSplitSlashBond_ConservationAndOverflowSafety(t *testing.T) {
	const maxInt64 int64 = 9223372036854775807
	cases := []struct {
		name        string
		bond        int64
		wantReward  int64
		wantFee     int64
	}{
		{"zero", 0, 0, 0},
		{"negative", -500, 0, 0},
		{"one_ugnot", 1, 0, 1},
		{"hundred_ugnot", 100, 95, 5},
		{"twenty_gnot", 20_000_000, 19_000_000, 1_000_000},
		{"odd_amount", 1234567, 1172838, 61729},
		{"max_int64_no_overflow", maxInt64, (maxInt64/BpsDenominator)*SlashRewardBps + ((maxInt64%BpsDenominator)*SlashRewardBps)/BpsDenominator, maxInt64 - ((maxInt64/BpsDenominator)*SlashRewardBps + ((maxInt64%BpsDenominator)*SlashRewardBps)/BpsDenominator)},
	}
	for _, tc := range cases {
		rew, fee := SplitSlashBond(tc.bond)
		if rew != tc.wantReward || fee != tc.wantFee {
			t.Fatalf("%s: SplitSlashBond(%d) = (%d, %d), want (%d, %d)", tc.name, tc.bond, rew, fee, tc.wantReward, tc.wantFee)
		}
		if tc.bond >= 0 && rew+fee != tc.bond {
			t.Fatalf("%s: conservation broken: %d + %d != %d", tc.name, rew, fee, tc.bond)
		}
	}
}

func TestLivenessChallengerBond(t *testing.T) {
	if got := LivenessChallengerBond(0); got != 1 {
		t.Fatalf("want min 1, got %d", got)
	}
	if got := LivenessChallengerBond(5); got != 1 {
		t.Fatalf("want min 1 for tiny bond, got %d", got)
	}
	if got := LivenessChallengerBond(20_000_000); got != 2_000_000 {
		t.Fatalf("want 2_000_000 (10%%), got %d", got)
	}
}

func TestCommitHash_DomainSeparationAndAntiFrontRun(t *testing.T) {
	alice := address("g1alice000000000000000000000000000000000")
	bob := address("g1bob00000000000000000000000000000000000")

	h := ComputeCommitHash(7, alice, "s3cr3t", "evil_input")
	if !IsValidHex64(h) {
		t.Fatalf("expected valid 64-char hex, got %q", h)
	}
	if !VerifyCommitHash(h, 7, alice, "s3cr3t", "evil_input") {
		t.Fatalf("expected valid reveal for alice")
	}
	// Front-runner Bob cannot reuse Alice's commitment!
	if VerifyCommitHash(h, 7, bob, "s3cr3t", "evil_input") {
		t.Fatalf("front-runner bob must not pass alice's commitment")
	}
	// Cross-submission replay must fail!
	if VerifyCommitHash(h, 8, alice, "s3cr3t", "evil_input") {
		t.Fatalf("cross-submission replay must fail")
	}
	// Length-prefixing prevents delimiter concatenation ambiguity ("ab"+"c" != "a"+"bc")!
	h1 := ComputeCommitHash(1, alice, "ab", "c")
	h2 := ComputeCommitHash(1, alice, "a", "bc")
	if h1 == h2 {
		t.Fatalf("length-prefixed commit hash collision between (ab,c) and (a,bc)")
	}
}

func TestFormatUGNOTAndTxCallURL(t *testing.T) {
	if got := FormatUGNOT(20_000_000); got != "20 GNOT" {
		t.Fatalf("got %q", got)
	}
	if got := FormatUGNOT(1_500_000); got != "1.5 GNOT" {
		t.Fatalf("got %q", got)
	}
	if got := FormatUGNOT(500); got != "0.0005 GNOT" {
		t.Fatalf("got %q", got)
	}
	u := TxCallURL("/r/breakpay/arena", "BreakFast", "subID", "3", "input", "0")
	if !strings.HasPrefix(u, "/r/breakpay/arena$help&func=BreakFast&") {
		t.Fatalf("unexpected url prefix: %q", u)
	}
	if !strings.Contains(u, "subID=3") || !strings.Contains(u, "input=0") {
		t.Fatalf("missing args in url: %q", u)
	}
	if esc := EscapeMDCell("bad|cell\nline"); strings.Contains(esc, "\n") || !strings.Contains(esc, "\\|") {
		t.Fatalf("escape failed: %q", esc)
	}
}
