package demo

import (
	"chain"
	"chain/banker"
	"testing"

	"gno.land/p/breakpay/core"
	"gno.land/r/breakpay/arena"
	"gno.land/r/breakpay/demo_agentvault"
	"gno.land/r/breakpay/demo_escrow"
)

func TestDemoLauncher_EndToEndEngine2AndEngine1(cur realm, t *testing.T) {
	sponsor := chain.PackageAddress("gno.land/r/breakpay/demo_u_sponsor")
	whitehat := chain.PackageAddress("gno.land/r/breakpay/demo_u_whitehat")
	demoAddr := chain.PackageAddress("gno.land/r/breakpay/demo")

	testing.IssueCoins(sponsor, chain.Coins{{Denom: core.DenomUGNOT, Amount: 50_000_000}})
	testing.IssueCoins(whitehat, chain.Coins{{Denom: core.DenomUGNOT, Amount: 1_000_000}})

	// 1. Seed & trigger Engine 2 Escrow via pure MsgCall facade
	testing.SetRealm(testing.NewUserRealm(sponsor))
	testing.IssueCoins(demoAddr, chain.Coins{{Denom: core.DenomUGNOT, Amount: 2_200_000}})
	gid := SeedEngine2Escrow(cross(cur), 2_000_000)
	if gid == 0 {
		t.Fatal("expected guard ID > 0")
	}

	whBefore := banker.NewReadonlyBanker().GetCoin(whitehat, core.DenomUGNOT)
	testing.SetRealm(testing.NewUserRealm(whitehat))
	paid, reason := TriggerAtomicEscrowExploit(cross(cur), gid, 0)
	if !paid {
		t.Fatalf("expected escrow exploit payout, got paid=%v reason=%s", paid, reason)
	}
	if !demo_escrow.IsPaused() {
		t.Fatal("expected demo_escrow to be EmergencyPaused atomically")
	}
	whAfter := banker.NewReadonlyBanker().GetCoin(whitehat, core.DenomUGNOT)
	// White-hat receives 2_000_000 bounty + 100_001 PoC tab/tip refund returned to demo.
	if whAfter-whBefore != 2_100_001 {
		t.Fatalf("expected whitehat delta 2_100_001 ugnot, got delta=%d", whAfter-whBefore)
	}

	// 2. Seed & trigger Engine 2 AgentVault via pure MsgCall facade
	testing.SetRealm(testing.NewUserRealm(sponsor))
	testing.IssueCoins(demoAddr, chain.Coins{{Denom: core.DenomUGNOT, Amount: 2_200_000}})
	agid := SeedEngine2AgentVault(cross(cur), 2_000_000)
	if agid == 0 {
		t.Fatal("expected agentvault guard ID > 0")
	}

	testing.SetRealm(testing.NewUserRealm(whitehat))
	apaid, areason := TriggerAtomicAgentVaultExploit(cross(cur), agid, 0)
	if !apaid {
		t.Fatalf("expected agentvault exploit payout, got paid=%v reason=%s", apaid, areason)
	}
	if !demo_agentvault.IsPaused() {
		t.Fatal("expected demo_agentvault to be EmergencyPaused atomically")
	}

	// 3. Seed Engine 1 Glass Cage & kill both AI slop solvers directly via arena.BreakFast
	testing.SetRealm(testing.NewUserRealm(sponsor))
	testing.IssueCoins(demoAddr, chain.Coins{{Denom: core.DenomUGNOT, Amount: 4_000_000}})
	bid := SeedEngine1GlassCage(cross(cur), 1_000_000, 1_000_000, 50)
	if bid == 0 {
		t.Fatal("expected bounty ID > 0")
	}

	testing.SetRealm(testing.NewUserRealm(whitehat))
	killed1, r1 := arena.BreakFast(cross(cur), ammSubPanicID, "0,1000,0")
	if !killed1 {
		t.Fatalf("expected AmmSlopPanic kill, got %s", r1)
	}
	killed2, r2 := arena.BreakFast(cross(cur), ammSubRoundID, "1000,1000,100")
	if !killed2 {
		t.Fatalf("expected AmmSlopRounding kill, got %s", r2)
	}
	killed3, _ := arena.BreakFast(cross(cur), ammSubCleanID, "1000000000000,1000000000000,1000000000")
	if killed3 {
		t.Fatal("AmmClean must survive 128-bit adversarial input")
	}

	if rendered := Render(""); len(rendered) < 50 {
		t.Fatalf("unexpected empty Render output: %s", rendered)
	}
}
