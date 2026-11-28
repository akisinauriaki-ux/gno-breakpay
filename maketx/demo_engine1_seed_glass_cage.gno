// Ready-to-run `gnokey maketx run` Engine 1 seed script:
// Funds & registers the live Onyx Glass Cage bounty + 3 solvers
// (2 realistic AI-slop solvers + 1 overflow-safe AmmClean solver).
package main

import (
	"chain"
	"chain/banker"

	"gno.land/p/breakpay/core"
	"gno.land/p/breakpay/demo_solvers"
	"gno.land/r/breakpay/arena"
)

func main(cur realm) {
	arenaAddr := chain.PackageAddress("gno.land/r/breakpay/arena")
	bkr := banker.NewBanker(banker.BankerTypeOriginSend, cur)
	from := cur.Address()

	// 1. Fund and create the 100 GNOT Glass Cage bounty (2 GNOT refundable min bond)
	bkr.SendCoins(from, arenaAddr, chain.Coins{{Denom: core.DenomUGNOT, Amount: 100_000_000}})
	bid := arena.CreateBounty(
		cross(cur),
		"Overflow-Safe Constant-Product AMM Swap",
		"Must preserve (x+dx)*(y-dy) >= x*y and return ERR on invalid/zero inputs without panicking.",
		core.ModeInvariant,
		[]string{"1000,1000,1000"},
		2_000_000, // 2 GNOT refundable deposit (2%)
		50,        // challenge window
		20,        // gas-bomb liveness countdown
		0,         // 1-click BreakFast enabled for live demo
		demo_solvers.AmmInvariantSpec,
	)

	// 2. Submit AI Slop #1 (passes smoke test, panics on "0,1000,0")
	bkr.SendCoins(from, arenaAddr, chain.Coins{{Denom: core.DenomUGNOT, Amount: 2_000_000}})
	s1 := arena.SubmitSolver(cross(cur), bid, "gno.land/p/breakpay/demo_solvers.AmmSlopPanic", demo_solvers.AmmSlopPanic)

	// 3. Submit AI Slop #2 (never panics, subtly rounds UP and breaks k-invariant on "1000,1000,100")
	bkr.SendCoins(from, arenaAddr, chain.Coins{{Denom: core.DenomUGNOT, Amount: 2_000_000}})
	s2 := arena.SubmitSolver(cross(cur), bid, "gno.land/p/breakpay/demo_solvers.AmmSlopRounding", demo_solvers.AmmSlopRounding)

	// 4. Submit Clean Overflow-Safe Solver (survives every attack!)
	bkr.SendCoins(from, arenaAddr, chain.Coins{{Denom: core.DenomUGNOT, Amount: 2_000_000}})
	s3 := arena.SubmitSolver(cross(cur), bid, "gno.land/p/breakpay/demo_solvers.AmmClean", demo_solvers.AmmClean)

	println("Seeded Glass Cage Bounty #", bid, "Solvers:", s1, s2, s3)
}
