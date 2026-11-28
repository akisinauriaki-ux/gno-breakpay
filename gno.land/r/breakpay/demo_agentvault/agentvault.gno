// Package demo_agentvault is a realistic GALcredentials-style AI Agent
// Spending Guard realm protected by BreakPay Engine 2.
//
// It intentionally contains ONE realistic accounting flaw in RefundAllowance
// where an agent can decrement DailySpent without actually returning ugnot to
// the vault — allowing real outflows to exceed DailyCap. BreakPay Engine 2's
// health probe catches `ActualSpent > DailyCap`, pays the white-hat bounty,
// and fires EmergencyPause atomically.
package demo_agentvault

import (
	"chain"
	"chain/banker"
	"strconv"
	"strings"

	"gno.land/p/breakpay/core"
)

type AgentPolicy struct {
	ID          uint64
	Owner       address
	Agent       address
	DailyCap    int64
	DailySpent  int64 // buggy counter decremented by RefundAllowance
	ActualSpent int64 // true cumulative outflow tracked against vault
}

var (
	admin    address
	guardian address
	paused   bool
	policies []*AgentPolicy
)

func InitAdmin(cur realm, ownerAddr address, breakpayGuardian address) {
	if admin != "" && cur.Previous().Address() != admin {
		panic("only admin")
	}
	admin = ownerAddr
	guardian = breakpayGuardian
}

func CreatePolicy(cur realm, agent address, dailyCap int64) uint64 {
	if paused {
		panic("agentvault is emergency paused")
	}
	if len(policies) >= 64 {
		panic("max policies cap reached")
	}
	if dailyCap <= 0 {
		panic("dailyCap must be positive")
	}
	id := uint64(len(policies) + 1)
	policies = append(policies, &AgentPolicy{
		ID:       id,
		Owner:    cur.Previous().Address(),
		Agent:    agent,
		DailyCap: dailyCap,
	})
	return id
}

func AgentSpend(cur realm, policyID uint64, recipient address, amount int64) {
	if paused {
		panic("agentvault is emergency paused")
	}
	p := mustPolicy(policyID)
	if cur.Previous().Address() != p.Agent {
		panic("only assigned agent may spend")
	}
	if amount <= 0 {
		panic("amount must be positive")
	}
	if core.SafeAddInt64(p.DailySpent, amount) > p.DailyCap {
		panic("exceeds daily agent spending cap")
	}
	p.DailySpent = core.SafeAddInt64(p.DailySpent, amount)
	p.ActualSpent = core.SafeAddInt64(p.ActualSpent, amount)

	bkr := banker.NewBanker(banker.BankerTypeRealmSend, cur)
	bkr.SendCoins(cur.Address(), recipient, chain.Coins{{Denom: core.DenomUGNOT, Amount: amount}})
}

// RefundAllowance contains a realistic bug: resets DailySpent without checking
// that coins were actually returned to the vault, enabling daily cap bypass!
func RefundAllowance(cur realm, policyID uint64, credit int64) {
	if paused {
		panic("agentvault is emergency paused")
	}
	p := mustPolicy(policyID)
	if cur.Previous().Address() != p.Agent {
		panic("only assigned agent")
	}
	if credit <= 0 || credit > p.DailySpent {
		panic("invalid credit")
	}
	// VULNERABILITY: reduces DailySpent without requiring actual coin return!
	p.DailySpent -= credit
}

// CheckHealthy verifies that NO agent policy's true cumulative outflow has
// ever exceeded its DailyCap.
func CheckHealthy() (bool, string) {
	for _, p := range policies {
		if p.ActualSpent > p.DailyCap {
			return false, "CAP_BREACH: policy #" + strconv.FormatUint(p.ID, 10) +
				" actualSpent=" + strconv.FormatInt(p.ActualSpent, 10) +
				" > dailyCap=" + strconv.FormatInt(p.DailyCap, 10)
		}
	}
	return true, "ok"
}

func EmergencyPause(cur realm) {
	if guardian == "" || cur.Previous().Address() != guardian {
		panic("unauthorized emergency pause caller")
	}
	paused = true
}

func IsPaused() bool { return paused }

func mustPolicy(id uint64) *AgentPolicy {
	if id == 0 || id > uint64(len(policies)) {
		panic("policy not found")
	}
	return policies[id-1]
}

func Render(path string) string {
	var sb strings.Builder
	status := "ACTIVE"
	if paused {
		status = "EMERGENCY PAUSED BY BREAKPAY"
	}
	ok, msg := CheckHealthy()
	health := "HEALTHY"
	if !ok {
		health = "BROKEN: " + msg
	}
	sb.WriteString("# Demo AgentVault (Protected by BreakPay Engine 2)\n\n")
	sb.WriteString("- **Operational State:** **" + status + "**\n")
	sb.WriteString("- **Health Invariant:** `" + health + "`\n")
	sb.WriteString("- **Active Policies:** " + strconv.Itoa(len(policies)) + "\n")
	return sb.String()
}
