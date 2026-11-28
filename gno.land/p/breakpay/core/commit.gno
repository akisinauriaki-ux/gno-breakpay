package core

import (
	"crypto/sha256"
	"encoding/hex"
	"strconv"
	"strings"
)

const commitDomainPrefix = "breakpay:v1:commit:"

// ComputeCommitHash returns the hex-encoded SHA-256 commitment binding a
// breaker's address, submission ID, secret salt, and counter-example input.
// Binding breakerAddr prevents mempool observers from copying the input and
// front-running the reveal; binding subID prevents cross-submission replay.
func ComputeCommitHash(subID uint64, breaker address, salt string, input string) string {
	var sb strings.Builder
	sb.WriteString(commitDomainPrefix)
	sb.WriteString(strconv.FormatUint(subID, 10))
	sb.WriteString("|")
	sb.WriteString(string(breaker))
	sb.WriteString("|")
	sb.WriteString(strconv.Itoa(len(salt)))
	sb.WriteString(":")
	sb.WriteString(salt)
	sb.WriteString("|")
	sb.WriteString(strconv.Itoa(len(input)))
	sb.WriteString(":")
	sb.WriteString(input)
	sum := sha256.Sum256([]byte(sb.String()))
	return hex.EncodeToString(sum[:])
}

// VerifyCommitHash validates a revealed (salt, input) against expectedHex in
// constant time over normalized lowercase hex bytes.
func VerifyCommitHash(expectedHex string, subID uint64, breaker address, salt string, input string) bool {
	if len(expectedHex) != 64 {
		return false
	}
	actual := ComputeCommitHash(subID, breaker, salt, input)
	return constantTimeEqual(expectedHex, actual)
}

// IsValidHex64 reports whether s is a 64-char lowercase hexadecimal digest.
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

func constantTimeEqual(a, b string) bool {
	if len(a) != len(b) {
		return false
	}
	var diff byte
	for i := 0; i < len(a); i++ {
		diff |= a[i] ^ b[i]
	}
	return diff == 0
}
