// Package domain implements BreakPay's pure stateless cryptographic,
// accounting, and validation rules with bit-for-bit parity against the
// on-chain Gno package gno.land/p/breakpay/core.
package domain

import (
	"crypto/sha256"
	"crypto/subtle"
	"encoding/hex"
	"errors"
	"fmt"
	"strconv"
	"strings"
)

const (
	// MaxInputBytes matches gno.land/p/breakpay/core.MaxInputBytes.
	MaxInputBytes = 4096
	// SlashRewardBps is the 95.00% reward paid to the hunter who breaks a buggy solver.
	SlashRewardBps int64 = 9500
	// LivenessBondBps is the 10.00% anti-griefing bond for Path-2 liveness challenges.
	LivenessBondBps int64 = 1000
	// BpsDenominator is 100.00% in basis points.
	BpsDenominator int64 = 10000

	commitDomainPrefix = "breakpay:v1:commit:"
)

// Sentinel errors returned by domain operations.
var (
	ErrInvalidInput   = errors.New("invalid input")
	ErrInvalidAddress = errors.New("invalid breaker address")
	ErrInputTooLarge  = errors.New("input exceeds max length")
)

// SplitSlashBond divides a slashed bond into (breakerReward, protocolFee)
// using overflow-safe integer math that holds up to math.MaxInt64.
// Conservation invariant: breakerReward + protocolFee == bond for all bond >= 0.
func SplitSlashBond(bond int64) (breakerReward, protocolFee int64) {
	if bond < 1 {
		return 0, 0
	}
	q := bond / BpsDenominator
	r := bond % BpsDenominator
	breakerReward = q*SlashRewardBps + (r*SlashRewardBps)/BpsDenominator
	protocolFee = bond - breakerReward
	return breakerReward, protocolFee
}

// LivenessChallengerBond computes the 10% anti-griefing bond (minimum 1 ugnot)
// required to open a Path-2 gas-bomb liveness countdown.
func LivenessChallengerBond(solverBond int64) int64 {
	if solverBond < 20 {
		return 1
	}
	q := solverBond / BpsDenominator
	r := solverBond % BpsDenominator
	return q*LivenessBondBps + (r*LivenessBondBps)/BpsDenominator
}

// ComputeCommitHash returns the 64-character lowercase hex SHA-256 commitment
// matching gno.land/p/breakpay/core.ComputeCommitHash bit-for-bit.
func ComputeCommitHash(subID uint64, breaker string, salt, input string) (string, error) {
	if strings.TrimSpace(breaker) == "" {
		return "", fmt.Errorf("%w: breaker address must not be empty", ErrInvalidAddress)
	}
	if len(input) > MaxInputBytes {
		return "", fmt.Errorf("%w: %d > %d", ErrInputTooLarge, len(input), MaxInputBytes)
	}
	var sb strings.Builder
	sb.Grow(len(commitDomainPrefix) + len(breaker) + len(salt) + len(input) + 32)
	sb.WriteString(commitDomainPrefix)
	sb.WriteString(strconv.FormatUint(subID, 10))
	sb.WriteByte('|')
	sb.WriteString(breaker)
	sb.WriteByte('|')
	sb.WriteString(strconv.Itoa(len(salt)))
	sb.WriteByte(':')
	sb.WriteString(salt)
	sb.WriteByte('|')
	sb.WriteString(strconv.Itoa(len(input)))
	sb.WriteByte(':')
	sb.WriteString(input)
	sum := sha256.Sum256([]byte(sb.String()))
	return hex.EncodeToString(sum[:]), nil
}

// VerifyCommitHash validates expectedHex against (subID, breaker, salt, input)
// in constant time.
func VerifyCommitHash(expectedHex string, subID uint64, breaker string, salt, input string) bool {
	if !IsValidHex64(expectedHex) {
		return false
	}
	actual, err := ComputeCommitHash(subID, breaker, salt, input)
	if err != nil {
		return false
	}
	return subtle.ConstantTimeCompare([]byte(expectedHex), []byte(actual)) == 1
}

// IsValidHex64 reports whether s is a 64-character lowercase hexadecimal digest.
func IsValidHex64(s string) bool {
	if len(s) != 64 {
		return false
	}
	for i := 0; i < len(s); i++ {
		c := s[i]
		isDigit := c >= '0' && c <= '9'
		isHex := c >= 'a' && c <= 'f'
		if !isDigit && !isHex {
			return false
		}
	}
	return true
}

// FormatUGNOT renders integer ugnot cleanly without floating-point rounding.
func FormatUGNOT(ugnot int64) string {
	if ugnot < 0 {
		// Handle math.MinInt64 safely without negation overflow.
		if ugnot == -1<<63 {
			return "-9223372036854.775808 GNOT"
		}
		return "-" + FormatUGNOT(-ugnot)
	}
	whole := ugnot / 1_000_000
	frac := ugnot % 1_000_000
	if frac == 0 {
		return strconv.FormatInt(whole, 10) + " GNOT"
	}
	fracStr := strconv.FormatInt(frac, 10)
	if pad := 6 - len(fracStr); pad > 0 {
		fracStr = strings.Repeat("0", pad) + fracStr
	}
	end := len(fracStr)
	for end > 1 && fracStr[end-1] == '0' {
		end--
	}
	return strconv.FormatInt(whole, 10) + "." + fracStr[:end] + " GNOT"
}
