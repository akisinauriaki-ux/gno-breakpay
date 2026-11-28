package arena

import (
	"chain"
	"chain/banker"
	"strings"
	"testing"

	"gno.land/p/breakpay/core"
	"gno.land/p/breakpay/demo_solvers"
	"gno.land/r/breakpay/demo_agentvault"
	"gno.land/r/breakpay/demo_escrow"
)

func resetArenaForTest() {
	guards = nil
	bounties = nil
	submissions = nil
	challenges = nil
	commits = make(map[string]*CommitRecord)
	totalAccountedUGNOT = 0
	protocolFees = 0
	totalPaidOut = 0
	totalSlashed = 0
	reentryLocked = false
}

func arenaAddr() address {
	return chain.PackageAddress("gno.land/r/breakpay/arena")
}

func assertAborts(t *testing.T, wantSubstr string, fn func()) {
	t.Helper()
	got := revive(fn)
	if got == nil {
		t.Fatalf("expected abort containing %q, but succeeded", wantSubstr)
	}
	msg := ""
	if s, ok := got.(string); ok {
		msg = s
	}
	if wantSubstr != "" && !strings.Contains(msg, wantSubstr) {
		t.Fatalf("expected abort containing %q, got %q", wantSubstr, msg)
	}
}

func assertSolvent(t *testing.T) {
	t.Helper()
	ok, msg := CheckArenaSolvency()
	if !ok {
		t.Fatalf("arena solvency invariant violated: %s", msg)
	}
}

func TestEngine2_EscrowLiveExploitAndAtomicPause(cur realm, t *testing.T) {
	resetArenaForTest()
	escrowAddr := chain.PackageAddress("gno.land/r/breakpay/demo_escrow")
	sponsor := chain.PackageAddress("gno.land/r/breakpay/u_sponsor_e2")
	depositor := chain.PackageAddress("gno.land/r/breakpay/u_depositor_e2")
	payee := chain.PackageAddress("gno.land/r/breakpay/u_payee_e2")
	whitehat := chain.PackageAddress("gno.land/r/breakpay/u_whitehat_e2")

	// Setup demo_escrow with 2 tabs: honest depositor (1,000 GNOT) + whitehat PoC tab (10 GNOT)
	testing.SetRealm(testing.NewUserRealm(sponsor))
	demo_escrow.InitAdmin(cross(cur), sponsor, arenaAddr())

	testing.IssueCoins(escrowAddr, chain.Coins{{Denom: core.DenomUGNOT, Amount: 1_000_000_000}})
	testing.SetRealm(testing.NewUserRealm(depositor))
	demo_escrow.OpenTab(cross(cur), payee, 1_000_000_000)

	testing.IssueCoins(escrowAddr, chain.Coins{{Denom: core.DenomUGNOT, Amount: 10_000_000}})
	testing.SetRealm(testing.NewUserRealm(whitehat))
	pocTabID := demo_escrow.OpenTab(cross(cur), payee, 10_000_000)

	// Sponsor funds BreakPay Engine 2 standing bug bounty (500 GNOT)
	testing.IssueCoins(arenaAddr(), chain.Coins{{Denom: core.DenomUGNOT, Amount: 500_000_000}})
	testing.SetRealm(testing.NewUserRealm(sponsor))
	gid := RegisterGuard(
		cross(cur),
		"TavernEscrowDemo",
		"gno.land/r/breakpay/demo_escrow",
		50,
		demo_escrow.CheckHealthy,
		demo_escrow.EmergencyPause,
	)
	assertSolvent(t)

	// White-hat runs atomic 3-step sandwich: Begin -> 1 ugnot PoC exploit -> Finalize
	testing.SetRealm(testing.NewUserRealm(whitehat))
	BeginExploitAttempt(cross(cur), gid)
	demo_escrow.CancelWithTip(cross(cur), pocTabID, 1) // 1 ugnot tip breaks vault solvency!
	paid, reason := FinalizeExploitAttempt(cross(cur), gid)

	if !paid {
		t.Fatalf("expected atomic bounty payout, got reason=%q", reason)
	}
	if !strings.Contains(reason, "INSOLVENT") {
		t.Fatalf("unexpected break reason: %q", reason)
	}
	if !demo_escrow.IsPaused() {
		t.Fatalf("expected demo_escrow to be automatically emergency-paused!")
	}
	g, ok := GetGuard(gid)
	if !ok || g.Status != GuardTriggered || !g.PausedTriggered || g.Winner != whitehat {
		t.Fatalf("unexpected guard state after trigger: %+v", g)
	}
	// Audit Regression #1: mutating returned value copy MUST NOT alter realm storage!
	g.Bounty = 999_999_999
	g.Status = GuardActive
	gFresh, _ := GetGuard(gid)
	if gFresh.Status != GuardTriggered || gFresh.Bounty != 0 {
		t.Fatalf("mutable pointer escape detected in GetGuard")
	}
	// White-hat received 10,000,001 from PoC tab + 500,000,000 bounty = 510,000,001 ugnot
	gotBal := banker.NewReadonlyBanker().GetCoin(whitehat, core.DenomUGNOT)
	if gotBal != 510_000_001 {
		t.Fatalf("expected whitehat balance 510000001, got %d", gotBal)
	}
	// Subsequent attacker attempts on demo_escrow are BLOCKED by EmergencyPause!
	assertAborts(t, "emergency paused", func() {
		demo_escrow.OpenTab(cross(cur), payee, 100)
	})
	assertSolvent(t)
}

func TestEngine2_AgentVaultDailyCapBreachAndAutoPause(cur realm, t *testing.T) {
	resetArenaForTest()
	vaultAddr := chain.PackageAddress("gno.land/r/breakpay/demo_agentvault")
	owner := chain.PackageAddress("gno.land/r/breakpay/u_av_owner")
	agent := chain.PackageAddress("gno.land/r/breakpay/u_av_agent")
	sink := chain.PackageAddress("gno.land/r/breakpay/u_av_sink")

	testing.IssueCoins(vaultAddr, chain.Coins{{Denom: core.DenomUGNOT, Amount: 500_000_000}})
	testing.SetRealm(testing.NewUserRealm(owner))
	demo_agentvault.InitAdmin(cross(cur), owner, arenaAddr())
	pid := demo_agentvault.CreatePolicy(cross(cur), agent, 100_000_000) // 100 GNOT daily cap

	// Register standing 250 GNOT bug bounty in BreakPay Engine 2
	testing.IssueCoins(arenaAddr(), chain.Coins{{Denom: core.DenomUGNOT, Amount: 250_000_000}})
	gid := RegisterGuard(
		cross(cur),
		"AgentVaultDemo",
		"gno.land/r/breakpay/demo_agentvault",
		25,
		demo_agentvault.CheckHealthy,
		demo_agentvault.EmergencyPause,
	)

	// Atomic 3-step sandwich exploits RefundAllowance cap bypass
	testing.SetRealm(testing.NewUserRealm(agent))
	BeginExploitAttempt(cross(cur), gid)
	demo_agentvault.AgentSpend(cross(cur), pid, sink, 80_000_000)
	demo_agentvault.RefundAllowance(cross(cur), pid, 50_000_000)  // buggy counter reset!
	demo_agentvault.AgentSpend(cross(cur), pid, sink, 21_000_000) // true spend = 101 GNOT > 100 GNOT cap!
	paid, reason := FinalizeExploitAttempt(cross(cur), gid)

	if !paid || !strings.Contains(reason, "CAP_BREACH") {
		t.Fatalf("expected CAP_BREACH payout, got paid=%v reason=%q", paid, reason)
	}
	if !demo_agentvault.IsPaused() {
		t.Fatalf("expected demo_agentvault emergency-paused")
	}
	if got := banker.NewReadonlyBanker().GetCoin(agent, core.DenomUGNOT); got != 250_000_000 {
		t.Fatalf("expected agent whitehat reward 250000000, got %d", got)
	}
	assertSolvent(t)
}

func TestEngine2_WithdrawalTimelockAndAntiGriefingStaleExpiry(cur realm, t *testing.T) {
	resetArenaForTest()
	sponsor := chain.PackageAddress("gno.land/r/breakpay/u_tl_sponsor")
	troll := chain.PackageAddress("gno.land/r/breakpay/u_tl_troll")
	whitehat := chain.PackageAddress("gno.land/r/breakpay/u_tl_whitehat")

	healthy := true
	probe := func() (bool, string) {
		if !healthy {
			return false, "invariant broken"
		}
		return true, "ok"
	}

	// Phantom payment without actual ugnot transfer must fail!
	testing.SetRealm(testing.NewUserRealm(sponsor))
	assertAborts(t, "insufficient ugnot", func() {
		RegisterGuard(cross(cur), "Phantom", "gno.land/r/x/y", 20, probe, nil)
	})

	testing.IssueCoins(arenaAddr(), chain.Coins{{Denom: core.DenomUGNOT, Amount: 100_000}})
	gid := RegisterGuard(cross(cur), "TimelockGuard", "gno.land/r/x/tl", 20, probe, nil)

	// Anti-griefing: troll opens BeginExploitAttempt in block H and abandons it
	testing.SetRealm(testing.NewUserRealm(troll))
	BeginExploitAttempt(cross(cur), gid)

	// Different caller cannot hijack Finalize in block H
	testing.SetRealm(testing.NewUserRealm(whitehat))
	assertAborts(t, "caller mismatch", func() {
		FinalizeExploitAttempt(cross(cur), gid)
	})
	// Troll cannot finalize in a DIFFERENT block (block H+1)
	testing.SkipHeights(1)
	testing.SetRealm(testing.NewUserRealm(troll))
	assertAborts(t, "same block", func() {
		FinalizeExploitAttempt(cross(cur), gid)
	})
	// Honest whitehat CAN start fresh in block H+1 (abandoned attempt expired cleanly!)
	testing.SetRealm(testing.NewUserRealm(whitehat))
	BeginExploitAttempt(cross(cur), gid)
	paid, msg := FinalizeExploitAttempt(cross(cur), gid)
	if paid || msg != "still healthy" {
		t.Fatalf("expected still healthy, got paid=%v msg=%q", paid, msg)
	}

	// Sponsor withdrawal timelock prevents instant rug-pull
	testing.SetRealm(testing.NewUserRealm(sponsor))
	RequestWithdrawGuard(cross(cur), gid)
	assertAborts(t, "timelock not yet expired", func() {
		ExecuteWithdrawGuard(cross(cur), gid)
	})
	testing.SkipHeights(19)
	assertAborts(t, "timelock not yet expired", func() {
		ExecuteWithdrawGuard(cross(cur), gid)
	})
	testing.SkipHeights(1)
	amt := ExecuteWithdrawGuard(cross(cur), gid)
	if amt != 100_000 {
		t.Fatalf("expected 100000 withdrawn, got %d", amt)
	}
	if banker.NewReadonlyBanker().GetCoin(sponsor, core.DenomUGNOT) != 100_000 {
		t.Fatalf("sponsor did not receive withdrawn funds")
	}
	assertSolvent(t)
}

func TestEngine1_FastKillPanicRoundingClosureAndCleanRefund(cur realm, t *testing.T) {
	resetArenaForTest()
	sponsor := chain.PackageAddress("gno.land/r/breakpay/u_e1_sponsor")
	slop1 := chain.PackageAddress("gno.land/r/breakpay/u_e1_slop1")
	slop2 := chain.PackageAddress("gno.land/r/breakpay/u_e1_slop2")
	cheater := chain.PackageAddress("gno.land/r/breakpay/u_e1_cheater")
	clean1 := chain.PackageAddress("gno.land/r/breakpay/u_e1_clean1")
	clean2 := chain.PackageAddress("gno.land/r/breakpay/u_e1_clean2")
	hunter := chain.PackageAddress("gno.land/r/breakpay/u_e1_hunter")

	// Create 1,000 GNOT AMM bounty with 20 GNOT refundable min bond (2%), commitThreshold=50 GNOT
	testing.IssueCoins(arenaAddr(), chain.Coins{{Denom: core.DenomUGNOT, Amount: 1_000_000_000}})
	testing.SetRealm(testing.NewUserRealm(sponsor))
	bid := CreateBounty(
		cross(cur),
		"Overflow-Safe AMM Swap",
		"Constant-product floor swap with zero panics",
		core.ModeInvariant,
		[]string{"1000,1000,1000"}, // divisible smoke input passes both slop1 & slop2!
		20_000_000,                 // 20 GNOT refundable deposit (2%)
		10,                         // 10-block challenge window
		5,                          // 5-block liveness countdown
		50_000_000,                 // commit-reveal required only for bonds >= 50 GNOT
		demo_solvers.AmmInvariantSpec,
	)

	// Gate 0: blatantly broken solver rejected at door BEFORE entering Glass Cage
	testing.SetRealm(testing.NewUserRealm(slop1))
	assertAborts(t, "failed smoke test", func() {
		SubmitSolver(cross(cur), bid, "gno.land/p/junk/broken", func(string) string { return "99999" })
	})

	// 1. AmmSlopPanic enters Glass Cage -> 1-click BreakFast catches external /p/ panic via recover()!
	testing.IssueCoins(arenaAddr(), chain.Coins{{Denom: core.DenomUGNOT, Amount: 20_000_000}})
	testing.SetRealm(testing.NewUserRealm(slop1))
	sPanicID := SubmitSolver(cross(cur), bid, "gno.land/p/breakpay/demo_solvers.AmmSlopPanic", demo_solvers.AmmSlopPanic)

	testing.SetRealm(testing.NewUserRealm(hunter))
	killed, reason := BreakFast(cross(cur), sPanicID, "0,1000,0")
	if !killed || !strings.Contains(reason, "panic:") {
		t.Fatalf("expected panic kill on AmmSlopPanic, got killed=%v reason=%q", killed, reason)
	}

	// 2. AmmSlopRounding enters Glass Cage -> 1-click BreakFast catches subtle k-invariant violation!
	testing.IssueCoins(arenaAddr(), chain.Coins{{Denom: core.DenomUGNOT, Amount: 20_000_000}})
	testing.SetRealm(testing.NewUserRealm(slop2))
	sRoundID := SubmitSolver(cross(cur), bid, "gno.land/p/breakpay/demo_solvers.AmmSlopRounding", demo_solvers.AmmSlopRounding)

	testing.SetRealm(testing.NewUserRealm(hunter))
	killed, reason = BreakFast(cross(cur), sRoundID, "1000,1000,100")
	if !killed || !strings.Contains(reason, "spec violation") {
		t.Fatalf("expected spec violation kill on AmmSlopRounding, got killed=%v reason=%q", killed, reason)
	}

	// 3. Stateful closure cheater passes smoke tests (2 calls) then flips on adversarial input!
	calls := 0
	sneaky := func(in string) string {
		calls++
		if in == "1000,1000,1000" {
			return "500"
		}
		if calls%2 == 1 {
			return demo_solvers.AmmClean(in)
		}
		return "999"
	}
	testing.IssueCoins(arenaAddr(), chain.Coins{{Denom: core.DenomUGNOT, Amount: 20_000_000}})
	testing.SetRealm(testing.NewUserRealm(cheater))
	sCheatID := SubmitSolver(cross(cur), bid, "gno.land/p/evil/closure", sneaky)

	testing.SetRealm(testing.NewUserRealm(hunter))
	killed, reason = BreakFast(cross(cur), sCheatID, "1000,1000,100")
	if !killed || !strings.Contains(reason, "non-deterministic") {
		t.Fatalf("expected non-deterministic closure kill, got killed=%v reason=%q", killed, reason)
	}

	// Hunter earned 3 * 19 GNOT = 57 GNOT; protocolFees retained 3 * 1 GNOT = 3 GNOT!
	if got := banker.NewReadonlyBanker().GetCoin(hunter, core.DenomUGNOT); got != 57_000_000 {
		t.Fatalf("expected hunter earnings 57000000, got %d", got)
	}
	if ProtocolFees() != 3_000_000 {
		t.Fatalf("expected protocolFees 3000000, got %d", ProtocolFees())
	}

	// 4. Two HONEST clean builders submit AmmClean -> Builder #1 wins prize + deposit,
	//    Builder #2 loses the race and gets 100% of their deposit REFUNDED!
	testing.IssueCoins(arenaAddr(), chain.Coins{{Denom: core.DenomUGNOT, Amount: 20_000_000}})
	testing.SetRealm(testing.NewUserRealm(clean1))
	sClean1 := SubmitSolver(cross(cur), bid, "gno.land/p/breakpay/demo_solvers.AmmClean#1", demo_solvers.AmmClean)

	testing.IssueCoins(arenaAddr(), chain.Coins{{Denom: core.DenomUGNOT, Amount: 20_000_000}})
	testing.SetRealm(testing.NewUserRealm(clean2))
	sClean2 := SubmitSolver(cross(cur), bid, "gno.land/p/breakpay/demo_solvers.AmmClean#2", demo_solvers.AmmClean)

	// Hunter tries breaking clean1 -> survives!
	testing.SetRealm(testing.NewUserRealm(hunter))
	killed, _ = BreakFast(cross(cur), sClean1, "0,1000,0")
	if killed {
		t.Fatalf("AmmClean must survive 0,1000,0")
	}

	// Advance past challenge window and settle
	testing.SkipHeights(10)
	winSub, winAddr := SettleBounty(cross(cur), bid)
	if winSub != sClean1 || winAddr != clean1 {
		t.Fatalf("expected clean1 (%d) to win, got (%d, %s)", sClean1, winSub, winAddr)
	}
	// Builder #1 got 1,000 GNOT prize + 20 GNOT deposit = 1,020 GNOT
	if got := banker.NewReadonlyBanker().GetCoin(clean1, core.DenomUGNOT); got != 1_020_000_000 {
		t.Fatalf("expected clean1 payout 1020000000, got %d", got)
	}
	// Audit Regression #2: post-settlement slashing or challenging an honest waiting loser MUST abort!
	testing.SetRealm(testing.NewUserRealm(hunter))
	assertAborts(t, "bounty is not open", func() {
		BreakFast(cross(cur), sClean2, "0,1000,0")
	})
	testing.IssueCoins(arenaAddr(), chain.Coins{{Denom: core.DenomUGNOT, Amount: 2_000_000}})
	assertAborts(t, "bounty is not open", func() {
		ChallengeLiveness(cross(cur), sClean2, "0,1000,0")
	})
	// Builder #2 calls RefundCleanSubmission -> gets 100% of 20 GNOT deposit back!
	testing.SetRealm(testing.NewUserRealm(clean2))
	ref := RefundCleanSubmission(cross(cur), sClean2)
	if ref != 20_000_000 || banker.NewReadonlyBanker().GetCoin(clean2, core.DenomUGNOT) != 20_000_000 {
		t.Fatalf("expected clean2 full 20 GNOT refund, got %d", ref)
	}
	assertSolvent(t)
}

func TestEngine1_CommitRevealAndPath2LivenessCountdown(cur realm, t *testing.T) {
	resetArenaForTest()
	sponsor := chain.PackageAddress("gno.land/r/breakpay/u_cr_sponsor")
	slop := chain.PackageAddress("gno.land/r/breakpay/u_cr_slop")
	clean := chain.PackageAddress("gno.land/r/breakpay/u_cr_clean")
	alice := chain.PackageAddress("gno.land/r/breakpay/u_cr_alice")
	bob := chain.PackageAddress("gno.land/r/breakpay/u_cr_bob")
	troll := chain.PackageAddress("gno.land/r/breakpay/u_cr_troll")

	// High-stakes bounty where CommitThreshold = 10 GNOT (requires 2-step Commit-Reveal!)
	testing.IssueCoins(arenaAddr(), chain.Coins{{Denom: core.DenomUGNOT, Amount: 500_000_000}})
	testing.SetRealm(testing.NewUserRealm(sponsor))
	bid := CreateBounty(
		cross(cur),
		"High-Stakes AMM",
		"Commit-reveal + liveness countdown test",
		core.ModeDifferential,
		[]string{"1000,1000,1000"},
		50_000_000, // 50 GNOT bond
		10,
		5,          // 5-block liveness countdown
		10_000_000, // bonds >= 10 GNOT require commit-reveal!
		demo_solvers.AmmInvariantSpec,
	)

	// Submit AmmSlopPanic with 50 GNOT bond
	testing.IssueCoins(arenaAddr(), chain.Coins{{Denom: core.DenomUGNOT, Amount: 50_000_000}})
	testing.SetRealm(testing.NewUserRealm(slop))
	subID := SubmitSolver(cross(cur), bid, "gno.land/p/slop/highbond", demo_solvers.AmmSlopPanic)

	// 1-click BreakFast blocked because bond >= CommitThreshold!
	testing.SetRealm(testing.NewUserRealm(alice))
	assertAborts(t, "commit-reveal", func() {
		BreakFast(cross(cur), subID, "0,1000,0")
	})

	// Alice commits hash(subID, alice, salt, input)
	commitHash := core.ComputeCommitHash(subID, alice, "alice_salt", "0,1000,0")
	CommitBreak(cross(cur), subID, commitHash)

	// Same-block reveal blocked!
	assertAborts(t, "at least 1 block after commit", func() {
		RevealBreak(cross(cur), subID, "alice_salt", "0,1000,0")
	})

	testing.SkipHeights(1)
	// Front-runner Bob tries stealing Alice's commit -> blocked!
	testing.SetRealm(testing.NewUserRealm(bob))
	assertAborts(t, "no commit found", func() {
		RevealBreak(cross(cur), subID, "alice_salt", "0,1000,0")
	})

	// Alice reveals cleanly and collects 95% of 50 GNOT = 47.5 GNOT!
	testing.SetRealm(testing.NewUserRealm(alice))
	killed, _ := RevealBreak(cross(cur), subID, "alice_salt", "0,1000,0")
	if !killed {
		t.Fatalf("expected commit-reveal slash to succeed")
	}
	if got := banker.NewReadonlyBanker().GetCoin(alice, core.DenomUGNOT); got != 47_500_000 {
		t.Fatalf("expected alice reward 47500000, got %d", got)
	}

	// Path 2 Liveness Countdown — Subcase A: anti-griefing false challenge against AmmClean
	testing.IssueCoins(arenaAddr(), chain.Coins{{Denom: core.DenomUGNOT, Amount: 50_000_000}})
	testing.SetRealm(testing.NewUserRealm(clean))
	cleanID := SubmitSolver(cross(cur), bid, "gno.land/p/clean/amm", demo_solvers.AmmClean)

	// Troll challenges liveness with 10% bond (5 GNOT)
	testing.IssueCoins(arenaAddr(), chain.Coins{{Denom: core.DenomUGNOT, Amount: 5_000_000}})
	testing.SetRealm(testing.NewUserRealm(troll))
	cidA := ChallengeLiveness(cross(cur), cleanID, "1000,1000,100")

	// Clean solver proves termination -> survives AND wins troll's 5 GNOT anti-griefing bond!
	testing.SetRealm(testing.NewUserRealm(clean))
	survived, _ := ProveTermination(cross(cur), cidA)
	if !survived {
		t.Fatalf("expected AmmClean to survive false liveness challenge")
	}
	if got := banker.NewReadonlyBanker().GetCoin(clean, core.DenomUGNOT); got != 5_000_000 {
		t.Fatalf("expected clean solver to collect 5000000 anti-griefing bond, got %d", got)
	}

	// Path 2 Liveness Countdown — Subcase B: Gas-bomb solver ignores ProveTermination -> auto-slashed!
	testing.IssueCoins(arenaAddr(), chain.Coins{{Denom: core.DenomUGNOT, Amount: 50_000_000}})
	testing.SetRealm(testing.NewUserRealm(slop))
	bombID := SubmitSolver(cross(cur), bid, "gno.land/p/evil/gasbomb", demo_solvers.AmmClean)

	testing.IssueCoins(arenaAddr(), chain.Coins{{Denom: core.DenomUGNOT, Amount: 5_000_000}})
	testing.SetRealm(testing.NewUserRealm(bob))
	cidB := ChallengeLiveness(cross(cur), bombID, "gas_bomb_trigger")

	// Cannot claim before deadline
	assertAborts(t, "deadline not yet reached", func() {
		ClaimLivenessDefault(cross(cur), cidB)
	})

	// After 5 blocks without termination proof:
	// Audit Regression #3: late ProveTermination after deadline MUST abort!
	testing.SkipHeights(5)
	testing.SetRealm(testing.NewUserRealm(slop))
	assertAborts(t, "liveness deadline already passed", func() {
		ProveTermination(cross(cur), cidB)
	})
	testing.SetRealm(testing.NewUserRealm(bob))
	ClaimLivenessDefault(cross(cur), cidB)
	subView, ok := GetSubmission(bombID)
	if !ok || subView.Status != SubSlashed {
		t.Fatalf("expected gas-bomb submission auto-slashed on liveness default")
	}
	if got := banker.NewReadonlyBanker().GetCoin(bob, core.DenomUGNOT); got != 52_500_000 {
		t.Fatalf("expected bob total payout 52500000, got %d", got)
	}

	// Verify Render routes cleanly render both engines and txlinks
	outHome := Render("")
	outBounty := Render("bounty/1")
	if !strings.Contains(outHome, "Engine 2: Live Realm Bug Bounties") || !strings.Contains(outBounty, "Glass Cage Bounty #1") {
		t.Fatalf("Render output missing expected sections")
	}
	assertSolvent(t)
}

func TestEngine1_CancelBountyGuardsAgainstRugPull(cur realm, t *testing.T) {
	resetArenaForTest()
	sponsor := chain.PackageAddress("gno.land/r/breakpay/u_cb_sponsor")
	builder := chain.PackageAddress("gno.land/r/breakpay/u_cb_builder")
	hunter := chain.PackageAddress("gno.land/r/breakpay/u_cb_hunter")

	testing.IssueCoins(arenaAddr(), chain.Coins{{Denom: core.DenomUGNOT, Amount: 100_000_000}})
	testing.SetRealm(testing.NewUserRealm(sponsor))
	bid := CreateBounty(
		cross(cur),
		"Cancel Guard Test",
		"Sponsor cannot rug active honest submission",
		core.ModeWitness,
		[]string{"1000,1000,1000"},
		10_000_000,
		10,
		5,
		0,
		demo_solvers.AmmInvariantSpec,
	)

	// Submit slop solver -> sponsor CANNOT cancel while active!
	testing.IssueCoins(arenaAddr(), chain.Coins{{Denom: core.DenomUGNOT, Amount: 10_000_000}})
	testing.SetRealm(testing.NewUserRealm(builder))
	sid := SubmitSolver(cross(cur), bid, "gno.land/p/slop/canceltest", demo_solvers.AmmSlopPanic)

	testing.SetRealm(testing.NewUserRealm(sponsor))
	assertAborts(t, "active submissions", func() {
		CancelBounty(cross(cur), bid)
	})

	// Once hunter kills the slop submission, ZERO active submissions remain -> sponsor CAN reclaim prize cleanly!
	testing.SetRealm(testing.NewUserRealm(hunter))
	killed, _ := BreakFast(cross(cur), sid, "0,1000,0")
	if !killed {
		t.Fatalf("expected kill")
	}
	testing.SetRealm(testing.NewUserRealm(sponsor))
	ref := CancelBounty(cross(cur), bid)
	if ref != 100_000_000 || banker.NewReadonlyBanker().GetCoin(sponsor, core.DenomUGNOT) != 100_000_000 {
		t.Fatalf("expected 100 GNOT sponsor refund, got %d", ref)
	}
	assertSolvent(t)
}
