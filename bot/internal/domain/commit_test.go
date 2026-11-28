package domain_test

import (
	"errors"
	"math"
	"strings"
	"testing"

	"github.com/breakpay/breakpay-bot/internal/domain"
)

func TestSplitSlashBond(t *testing.T) {
	t.Parallel()

	cases := []struct {
		name       string
		bond       int64
		wantReward int64
		wantFee    int64
	}{
		{"negative", -100, 0, 0},
		{"zero", 0, 0, 0},
		{"one_ugnot", 1, 0, 1},
		{"hundred_ugnot", 100, 95, 5},
		{"twenty_gnot", 20_000_000, 19_000_000, 1_000_000},
		{"odd_amount", 1234567, 1172838, 61729},
		{"max_int64", math.MaxInt64, (math.MaxInt64/10000)*9500 + ((math.MaxInt64%10000)*9500)/10000, math.MaxInt64 - ((math.MaxInt64/10000)*9500 + ((math.MaxInt64%10000)*9500)/10000)},
	}
	for _, tc := range cases {
		t.Run(tc.name, func(t *testing.T) {
			t.Parallel()
			rew, fee := domain.SplitSlashBond(tc.bond)
			if rew != tc.wantReward || fee != tc.wantFee {
				t.Fatalf("SplitSlashBond(%d) = (%d, %d), want (%d, %d)", tc.bond, rew, fee, tc.wantReward, tc.wantFee)
			}
			if tc.bond >= 0 && rew+fee != tc.bond {
				t.Fatalf("conservation violated: %d + %d != %d", rew, fee, tc.bond)
			}
		})
	}
}

func TestLivenessChallengerBond(t *testing.T) {
	t.Parallel()

	cases := []struct {
		bond int64
		want int64
	}{
		{-5, 1},
		{0, 1},
		{1, 1},
		{9, 1},
		{10, 1},
		{19, 1},
		{20, 2},
		{100, 10},
		{20_000_000, 2_000_000},
		{math.MaxInt64, (math.MaxInt64/10000)*1000 + ((math.MaxInt64%10000)*1000)/10000},
	}
	for _, tc := range cases {
		got := domain.LivenessChallengerBond(tc.bond)
		if got != tc.want {
			t.Fatalf("LivenessChallengerBond(%d) = %d, want %d", tc.bond, got, tc.want)
		}
	}
}

func TestComputeAndVerifyCommitHash(t *testing.T) {
	t.Parallel()

	alice := "g1alice000000000000000000000000000000000"
	bob := "g1bob00000000000000000000000000000000000"

	hash, err := domain.ComputeCommitHash(7, alice, "s3cr3t", "evil_input")
	if err != nil {
		t.Fatalf("unexpected error: %v", err)
	}
	if !domain.IsValidHex64(hash) {
		t.Fatalf("expected 64-char lowercase hex, got %q", hash)
	}
	if !domain.VerifyCommitHash(hash, 7, alice, "s3cr3t", "evil_input") {
		t.Fatalf("expected valid reveal for alice")
	}
	if domain.VerifyCommitHash(hash, 7, bob, "s3cr3t", "evil_input") {
		t.Fatalf("front-runner bob must be rejected")
	}
	if domain.VerifyCommitHash(hash, 8, alice, "s3cr3t", "evil_input") {
		t.Fatalf("cross-submission replay must be rejected")
	}
	if domain.VerifyCommitHash(strings.ToUpper(hash), 7, alice, "s3cr3t", "evil_input") {
		t.Fatalf("uppercase hex must be rejected")
	}
	if domain.VerifyCommitHash("short", 7, alice, "s3cr3t", "evil_input") {
		t.Fatalf("short hex must be rejected")
	}
	if domain.VerifyCommitHash(hash, 7, "", "s3cr3t", "evil_input") {
		t.Fatalf("empty breaker must fail verify")
	}
	// Length-prefixing prevents delimiter concatenation ambiguity ("ab"+"c" != "a"+"bc")
	h1, err1 := domain.ComputeCommitHash(1, alice, "ab", "c")
	h2, err2 := domain.ComputeCommitHash(1, alice, "a", "bc")
	if err1 != nil || err2 != nil || h1 == h2 {
		t.Fatalf("length-prefixed domain separation failed: h1=%q h2=%q", h1, h2)
	}
}

func TestComputeCommitHashErrors(t *testing.T) {
	t.Parallel()

	if _, err := domain.ComputeCommitHash(1, "   ", "salt", "in"); !errors.Is(err, domain.ErrInvalidAddress) {
		t.Fatalf("expected ErrInvalidAddress, got %v", err)
	}
	big := strings.Repeat("x", domain.MaxInputBytes+1)
	if _, err := domain.ComputeCommitHash(1, "g1alice", "salt", big); !errors.Is(err, domain.ErrInputTooLarge) {
		t.Fatalf("expected ErrInputTooLarge, got %v", err)
	}
	exact := strings.Repeat("x", domain.MaxInputBytes)
	if _, err := domain.ComputeCommitHash(1, "g1alice", "salt", exact); err != nil {
		t.Fatalf("exact MaxInputBytes should succeed, got %v", err)
	}
}

func TestIsValidHex64(t *testing.T) {
	t.Parallel()

	if !domain.IsValidHex64(strings.Repeat("0123456789abcdef", 4)) {
		t.Fatal("expected valid 64-char hex")
	}
	// Exact ASCII boundary neighbors around '0'-'9' and 'a'-'f' to kill comparison mutants.
	for _, badChar := range []string{"/", ":", "`", "g", "A", "F", " "} {
		s := badChar + strings.Repeat("0", 63)
		if domain.IsValidHex64(s) {
			t.Fatalf("char %q must be rejected", badChar)
		}
	}
	if domain.IsValidHex64(strings.Repeat("a", 63)) {
		t.Fatal("63 chars must be invalid")
	}
	if domain.IsValidHex64(strings.Repeat("a", 65)) {
		t.Fatal("65 chars must be invalid")
	}
}

func TestFormatUGNOT(t *testing.T) {
	t.Parallel()

	cases := []struct {
		in   int64
		want string
	}{
		{0, "0 GNOT"},
		{1, "0.000001 GNOT"},
		{10, "0.00001 GNOT"},
		{500, "0.0005 GNOT"},
		{100_000, "0.1 GNOT"},
		{1_000_000, "1 GNOT"},
		{1_500_000, "1.5 GNOT"},
		{1_000_001, "1.000001 GNOT"},
		{20_000_000, "20 GNOT"},
		{-1, "-0.000001 GNOT"},
		{-1_250_000, "-1.25 GNOT"},
		{math.MinInt64, "-9223372036854.775808 GNOT"},
	}
	for _, tc := range cases {
		if got := domain.FormatUGNOT(tc.in); got != tc.want {
			t.Fatalf("FormatUGNOT(%d) = %q, want %q", tc.in, got, tc.want)
		}
	}
}

func FuzzSplitSlashBond(f *testing.F) {
	f.Add(int64(0))
	f.Add(int64(1))
	f.Add(int64(20_000_000))
	f.Add(int64(math.MaxInt64))
	f.Add(int64(-100))

	f.Fuzz(func(t *testing.T, bond int64) {
		rew, fee := domain.SplitSlashBond(bond)
		if bond <= 0 {
			if rew != 0 || fee != 0 {
				t.Fatalf("expected (0,0) for bond=%d, got (%d,%d)", bond, rew, fee)
			}
			return
		}
		if rew < 0 || fee < 0 || rew+fee != bond {
			t.Fatalf("conservation violated for bond=%d: (%d, %d)", bond, rew, fee)
		}
	})
}

func FuzzCommitHash(f *testing.F) {
	f.Add(uint64(1), "g1alice", "salt", "0,1000,0")
	f.Add(uint64(42), "g1bob", "", "")

	f.Fuzz(func(t *testing.T, subID uint64, breaker, salt, input string) {
		h, err := domain.ComputeCommitHash(subID, breaker, salt, input)
		if err != nil {
			return
		}
		if !domain.VerifyCommitHash(h, subID, breaker, salt, input) {
			t.Fatalf("round-trip verify failed for subID=%d", subID)
		}
	})
}
