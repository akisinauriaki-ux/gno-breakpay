package demo_agentvault

import (
	"chain"
	"strings"
	"testing"

	"gno.land/p/breakpay/core"
)

func TestAgentVaultLifecycleAndHealthProbe(cur realm, t *testing.T) {
	vaultAddr := chain.PackageAddress("gno.land/r/breakpay/demo_agentvault")
	owner := chain.PackageAddress("gno.land/r/breakpay/av_owner")
	guard := chain.PackageAddress("gno.land/r/breakpay/av_guard")
	agent := chain.PackageAddress("gno.land/r/breakpay/av_agent")
	sink := chain.PackageAddress("gno.land/r/breakpay/av_sink")

	testing.IssueCoins(vaultAddr, chain.Coins{{Denom: core.DenomUGNOT, Amount: 500_000}})
	testing.SetRealm(testing.NewUserRealm(owner))
	InitAdmin(cross(cur), owner, guard)
	pid := CreatePolicy(cross(cur), agent, 100_000)

	testing.SetRealm(testing.NewUserRealm(agent))
	AgentSpend(cross(cur), pid, sink, 80_000)
	if ok, _ := CheckHealthy(); !ok {
		t.Fatalf("expected healthy vault within cap")
	}
	RefundAllowance(cross(cur), pid, 40_000)
	AgentSpend(cross(cur), pid, sink, 30_000)
	if ok, _ := CheckHealthy(); ok {
		t.Fatalf("expected CheckHealthy() == false after cap breach")
	}

	testing.SetRealm(testing.NewUserRealm(guard))
	EmergencyPause(cross(cur))
	if !IsPaused() || !strings.Contains(Render(""), "EMERGENCY PAUSED BY BREAKPAY") {
		t.Fatalf("expected paused render")
	}
}
