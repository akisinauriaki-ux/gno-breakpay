// PKGPATH: gno.land/r/breakpay/main
package main

import (
	"chain"
	"chain/banker"
	"testing"

	"gno.land/p/breakpay/core"
	"gno.land/p/breakpay/demo_solvers"
	"gno.land/r/breakpay/arena"
	"gno.land/r/breakpay/demo_escrow"
)

func main(cur realm) {
	arenaAddr := chain.PackageAddress("gno.land/r/breakpay/arena")
	escrowAddr := chain.PackageAddress("gno.land/r/breakpay/demo_escrow")
	sponsor := chain.PackageAddress("gno.land/r/breakpay/e2e_sponsor")
	depositor := chain.PackageAddress("gno.land/r/breakpay/e2e_depositor")
	payee := chain.PackageAddress("gno.land/r/breakpay/e2e_payee")
	whitehat := chain.PackageAddress("gno.land/r/breakpay/e2e_whitehat")

	// === ENGINE 2: LIVE ESCROW REALM + ATOMIC EXPLOIT + EMERGENCY PAUSE ===
	testing.SetRealm(testing.NewUserRealm(sponsor))
	demo_escrow.InitAdmin(cross(cur), sponsor, arenaAddr)

	testing.IssueCoins(escrowAddr, chain.Coins{{Denom: core.DenomUGNOT, Amount: 1_000_000_000}})
	testing.SetRealm(testing.NewUserRealm(depositor))
	demo_escrow.OpenTab(cross(cur), payee, 1_000_000_000)

	testing.IssueCoins(escrowAddr, chain.Coins{{Denom: core.DenomUGNOT, Amount: 5_000_000}})
	testing.SetRealm(testing.NewUserRealm(whitehat))
	pocTab := demo_escrow.OpenTab(cross(cur), payee, 5_000_000)

	testing.IssueCoins(arenaAddr, chain.Coins{{Denom: core.DenomUGNOT, Amount: 500_000_000}})
	testing.SetRealm(testing.NewUserRealm(sponsor))
	gid := arena.RegisterGuard(
		cross(cur),
		"TavernEscrow",
		"gno.land/r/breakpay/demo_escrow",
		50,
		demo_escrow.CheckHealthy,
		demo_escrow.EmergencyPause,
	)

	// Atomic 3-step maketx run sandwich
	testing.SetRealm(testing.NewUserRealm(whitehat))
	arena.BeginExploitAttempt(cross(cur), gid)
	demo_escrow.CancelWithTip(cross(cur), pocTab, 1)
	paid, _ := arena.FinalizeExploitAttempt(cross(cur), gid)
	println("ENGINE2_PAID:", paid, "ESCROW_PAUSED:", demo_escrow.IsPaused())

	// === ENGINE 1: ANTI-SLOP /p/ GLASS CAGE ===
	testing.IssueCoins(arenaAddr, chain.Coins{{Denom: core.DenomUGNOT, Amount: 100_000_000}})
	testing.SetRealm(testing.NewUserRealm(sponsor))
	bid := arena.CreateBounty(
		cross(cur),
		"Safe AMM",
		"Floor constant product",
		core.ModeInvariant,
		[]string{"1000,1000,1000"},
		20_000_000,
		5,
		5,
		0,
		demo_solvers.AmmInvariantSpec,
	)

	testing.IssueCoins(arenaAddr, chain.Coins{{Denom: core.DenomUGNOT, Amount: 20_000_000}})
	testing.SetRealm(testing.NewUserRealm(depositor))
	sid := arena.SubmitSolver(cross(cur), bid, "gno.land/p/breakpay/demo_solvers.AmmSlopPanic", demo_solvers.AmmSlopPanic)

	testing.SetRealm(testing.NewUserRealm(whitehat))
	killed, _ := arena.BreakFast(cross(cur), sid, "0,1000,0")
	solvOK, _ := arena.CheckArenaSolvency()
	println("ENGINE1_KILLED:", killed, "WHITEHAT_BAL:", banker.NewReadonlyBanker().GetCoin(whitehat, core.DenomUGNOT), "SOLVENT:", solvOK)
}

// Output:
// ENGINE2_PAID: true ESCROW_PAUSED: true
// ENGINE1_KILLED: true WHITEHAT_BAL: 524000001 SOLVENT: true
