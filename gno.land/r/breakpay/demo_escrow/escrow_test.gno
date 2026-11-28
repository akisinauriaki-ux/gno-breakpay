package demo_escrow

import (
	"chain"
	"strings"
	"testing"

	"gno.land/p/breakpay/core"
)

func TestEscrowLifecycleAndHealthProbe(cur realm, t *testing.T) {
	escrowAddr := chain.PackageAddress("gno.land/r/breakpay/demo_escrow")
	admin := chain.PackageAddress("gno.land/r/breakpay/esc_admin")
	guard := chain.PackageAddress("gno.land/r/breakpay/esc_guard")
	alice := chain.PackageAddress("gno.land/r/breakpay/esc_alice")
	bob := chain.PackageAddress("gno.land/r/breakpay/esc_bob")

	testing.SetRealm(testing.NewUserRealm(admin))
	InitAdmin(cross(cur), admin, guard)

	testing.IssueCoins(escrowAddr, chain.Coins{{Denom: core.DenomUGNOT, Amount: 300_000}})
	testing.SetRealm(testing.NewUserRealm(alice))
	t1 := OpenTab(cross(cur), bob, 100_000)
	t2 := OpenTab(cross(cur), bob, 100_000)
	t3 := OpenTab(cross(cur), bob, 100_000)

	if ok, _ := CheckHealthy(); !ok {
		t.Fatalf("expected healthy escrow before exploit")
	}
	SettleTab(cross(cur), t1)
	if ok, _ := CheckHealthy(); !ok {
		t.Fatalf("expected healthy escrow after normal settle")
	}
	CancelWithTip(cross(cur), t2, 1) // leaves 99,999 < 100,000 open tab t3!
	if ok, _ := CheckHealthy(); ok {
		t.Fatalf("expected CheckHealthy() == false after CancelWithTip drain")
	}
	_ = t3
	testing.SetRealm(testing.NewUserRealm(guard))
	EmergencyPause(cross(cur))
	if !IsPaused() || !strings.Contains(Render(""), "EMERGENCY PAUSED BY BREAKPAY") {
		t.Fatalf("expected paused render")
	}
}
