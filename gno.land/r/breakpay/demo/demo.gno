// Package demo provides a live Onyx-compatible MsgCall launcher for BreakPay.
//
// Because Onyx testnet (onyx-1) restricts MsgRun (`maketx run`) via the
// vm:p:run_submitters allowlist while keeping MsgCall (`maketx call`) open to
// everyone, this facade lets any developer, judge, or gnoweb visitor seed and
// execute both Engine 2 (atomic 1-tx exploit + payout + EmergencyPause) and
// Engine 1 (Anti-Slop /p/ Glass Cage) with plain `gnokey maketx call` calls.
package demo

import (
	"chain"
	"chain/banker"
	"chain/runtime"
	"chain/runtime/unsafe"
	"strconv"
	"strings"

	"gno.land/p/breakpay/core"
	"gno.land/p/breakpay/demo_solvers"
	"gno.land/r/breakpay/arena"
	"gno.land/r/breakpay/demo_agentvault"
	"gno.land/r/breakpay/demo_escrow"
)

var (
	escrowGuardID  uint64
	escrowPocTabID uint64
	agentGuardID   uint64
	agentPolicyID  uint64
	ammBountyID    uint64
	ammSubPanicID  uint64
	ammSubRoundID  uint64
	ammSubCleanID  uint64
)

func arenaPkgPath() string {
	return "gno.land/r/breakpay/arena"
}

func escrowPkgPath() string {
	return "gno.land/r/breakpay/demo_escrow"
}

func agentVaultPkgPath() string {
	return "gno.land/r/breakpay/demo_agentvault"
}

// SeedEngine2Escrow wires demo_escrow with BreakPay Arena as its emergency
// guardian, deposits two realistic user tabs (victim tab + white-hat PoC tab),
// and funds a standing Engine 2 bug bounty on arena in a single MsgCall tx.
//
// Send at least `bountyAmount + 200_000` ugnot via `-send`.
func SeedEngine2Escrow(cur realm, bountyAmount int64) uint64 {
	if bountyAmount <= 0 {
		panic("bountyAmount must be positive")
	}
	const victimTab int64 = 100_000
	const pocTab int64 = 100_000
	totalNeed := core.SafeAddInt64(bountyAmount, victimTab+pocTab)
	bal := banker.NewReadonlyBanker().GetCoin(cur.Address(), core.DenomUGNOT)
	if bal < totalNeed {
		panic("insufficient ugnot sent for escrow seed + bounty")
	}

	arenaAddr := chain.PackageAddress(arenaPkgPath())
	escrowAddr := chain.PackageAddress(escrowPkgPath())
	caller := cur.Previous().Address()
	bkr := banker.NewBanker(banker.BankerTypeRealmSend, cur)

	demo_escrow.InitAdmin(cross(cur), caller, arenaAddr)
	bkr.SendCoins(cur.Address(), escrowAddr, chain.Coins{{Denom: core.DenomUGNOT, Amount: victimTab + pocTab}})
	_ = demo_escrow.OpenTab(cross(cur), caller, victimTab)
	pocID := demo_escrow.OpenTab(cross(cur), caller, pocTab)

	bkr.SendCoins(cur.Address(), arenaAddr, chain.Coins{{Denom: core.DenomUGNOT, Amount: bountyAmount}})
	gid := arena.RegisterGuard(
		cross(cur),
		"Demo Escrow Vault v1",
		escrowPkgPath(),
		core.DefaultWithdrawDelay,
		demo_escrow.CheckHealthy,
		demo_escrow.EmergencyPause,
	)

	escrowGuardID = gid
	escrowPocTabID = pocID
	return gid
}

// TriggerAtomicEscrowExploit executes the atomic 3-step Engine 2 exploit
// sandwich in ONE MsgCall transaction:
//  1. arena.BeginExploitAttempt (confirms target healthy & pins block)
//  2. demo_escrow.CancelWithTip(..., 1) (proves 1-ugnot insolvency bug)
//  3. arena.FinalizeExploitAttempt (pays GNOT bounty + fires EmergencyPause!)
//
// Any GNOT bounty earned from arena is forwarded immediately to the caller.
func TriggerAtomicEscrowExploit(cur realm, guardID uint64, pocTabID uint64) (bool, string) {
	if guardID == 0 {
		guardID = escrowGuardID
	}
	if pocTabID == 0 {
		pocTabID = escrowPocTabID
	}
	caller := cur.Previous().Address()
	before := banker.NewReadonlyBanker().GetCoin(cur.Address(), core.DenomUGNOT)

	arena.BeginExploitAttempt(cross(cur), guardID)
	demo_escrow.CancelWithTip(cross(cur), pocTabID, 1)
	paid, reason := arena.FinalizeExploitAttempt(cross(cur), guardID)

	after := banker.NewReadonlyBanker().GetCoin(cur.Address(), core.DenomUGNOT)
	if after > before {
		bkr := banker.NewBanker(banker.BankerTypeRealmSend, cur)
		bkr.SendCoins(cur.Address(), caller, chain.Coins{{Denom: core.DenomUGNOT, Amount: after - before}})
	}
	return paid, reason
}

// SeedEngine2AgentVault wires demo_agentvault with BreakPay Arena as its
// emergency guardian, creates a daily-cap agent policy, funds the vault, and
// registers a standing Engine 2 bug bounty on arena in a single MsgCall tx.
//
// Send at least `bountyAmount + 200_000` ugnot via `-send`.
func SeedEngine2AgentVault(cur realm, bountyAmount int64) uint64 {
	if bountyAmount <= 0 {
		panic("bountyAmount must be positive")
	}
	const vaultSeed int64 = 200_000
	const dailyCap int64 = 100_000
	totalNeed := core.SafeAddInt64(bountyAmount, vaultSeed)
	bal := banker.NewReadonlyBanker().GetCoin(cur.Address(), core.DenomUGNOT)
	if bal < totalNeed {
		panic("insufficient ugnot sent for agentvault seed + bounty")
	}

	arenaAddr := chain.PackageAddress(arenaPkgPath())
	vaultAddr := chain.PackageAddress(agentVaultPkgPath())
	caller := cur.Previous().Address()
	bkr := banker.NewBanker(banker.BankerTypeRealmSend, cur)

	demo_agentvault.InitAdmin(cross(cur), caller, arenaAddr)
	bkr.SendCoins(cur.Address(), vaultAddr, chain.Coins{{Denom: core.DenomUGNOT, Amount: vaultSeed}})
	pid := demo_agentvault.CreatePolicy(cross(cur), cur.Address(), dailyCap)

	bkr.SendCoins(cur.Address(), arenaAddr, chain.Coins{{Denom: core.DenomUGNOT, Amount: bountyAmount}})
	gid := arena.RegisterGuard(
		cross(cur),
		"Demo AI AgentVault v1",
		agentVaultPkgPath(),
		core.DefaultWithdrawDelay,
		demo_agentvault.CheckHealthy,
		demo_agentvault.EmergencyPause,
	)

	agentGuardID = gid
	agentPolicyID = pid
	return gid
}

// TriggerAtomicAgentVaultExploit proves the RefundAllowance daily-cap bypass
// in ONE atomic MsgCall transaction, firing EmergencyPause and forwarding the
// earned GNOT bug bounty directly to the caller.
func TriggerAtomicAgentVaultExploit(cur realm, guardID uint64, policyID uint64) (bool, string) {
	if guardID == 0 {
		guardID = agentGuardID
	}
	if policyID == 0 {
		policyID = agentPolicyID
	}
	caller := cur.Previous().Address()
	before := banker.NewReadonlyBanker().GetCoin(cur.Address(), core.DenomUGNOT)

	arena.BeginExploitAttempt(cross(cur), guardID)
	demo_agentvault.AgentSpend(cross(cur), policyID, caller, 60_000)
	demo_agentvault.RefundAllowance(cross(cur), policyID, 60_000)
	demo_agentvault.AgentSpend(cross(cur), policyID, caller, 60_000)
	paid, reason := arena.FinalizeExploitAttempt(cross(cur), guardID)

	after := banker.NewReadonlyBanker().GetCoin(cur.Address(), core.DenomUGNOT)
	if after > before {
		bkr := banker.NewBanker(banker.BankerTypeRealmSend, cur)
		bkr.SendCoins(cur.Address(), caller, chain.Coins{{Denom: core.DenomUGNOT, Amount: after - before}})
	}
	return paid, reason
}

// SeedEngine1GlassCage creates the live AMM Invariant Glass Cage bounty on
// arena and enters all 3 demo solvers (2 AI-slop solvers + 1 overflow-safe
// AmmClean solver) in a single MsgCall transaction.
//
// Send at least `prize + 3*minBond` ugnot via `-send`.
func SeedEngine1GlassCage(cur realm, prize int64, minBond int64, challengeBlocks int64) uint64 {
	if prize <= 0 || minBond <= 0 {
		panic("prize and minBond must be positive")
	}
	if challengeBlocks < core.MinChallengeBlocks {
		challengeBlocks = 50
	}
	bondsTotal := core.SafeAddInt64(minBond, core.SafeAddInt64(minBond, minBond))
	totalNeed := core.SafeAddInt64(prize, bondsTotal)
	bal := banker.NewReadonlyBanker().GetCoin(cur.Address(), core.DenomUGNOT)
	if bal < totalNeed {
		panic("insufficient ugnot sent for bounty prize + 3 solver bonds")
	}

	arenaAddr := chain.PackageAddress(arenaPkgPath())
	bkr := banker.NewBanker(banker.BankerTypeRealmSend, cur)

	bkr.SendCoins(cur.Address(), arenaAddr, chain.Coins{{Denom: core.DenomUGNOT, Amount: prize}})
	bid := arena.CreateBounty(
		cross(cur),
		"Overflow-Safe Constant-Product AMM Swap",
		"Must preserve (x+dx)*(y-dy) >= x*y and return ERR on invalid/zero inputs without panicking.",
		core.ModeInvariant,
		[]string{"1000,1000,1000"},
		minBond,
		challengeBlocks,
		core.MinLivenessBlocks,
		0, // 1-click BreakFast enabled for live testnet demo
		demo_solvers.AmmInvariantSpec,
	)

	bkr.SendCoins(cur.Address(), arenaAddr, chain.Coins{{Denom: core.DenomUGNOT, Amount: minBond}})
	s1 := arena.SubmitSolver(cross(cur), bid, "gno.land/p/breakpay/demo_solvers.AmmSlopPanic", demo_solvers.AmmSlopPanic)

	bkr.SendCoins(cur.Address(), arenaAddr, chain.Coins{{Denom: core.DenomUGNOT, Amount: minBond}})
	s2 := arena.SubmitSolver(cross(cur), bid, "gno.land/p/breakpay/demo_solvers.AmmSlopRounding", demo_solvers.AmmSlopRounding)

	bkr.SendCoins(cur.Address(), arenaAddr, chain.Coins{{Denom: core.DenomUGNOT, Amount: minBond}})
	s3 := arena.SubmitSolver(cross(cur), bid, "gno.land/p/breakpay/demo_solvers.AmmClean", demo_solvers.AmmClean)

	ammBountyID = bid
	ammSubPanicID = s1
	ammSubRoundID = s2
	ammSubCleanID = s3
	return bid
}

func Render(path string) string {
	dom := runtime.ChainDomain()
	relDemo := strings.TrimPrefix(unsafe.CurrentRealm().PkgPath(), dom)
	relArena := strings.TrimPrefix(arenaPkgPath(), dom)
	relEscrow := strings.TrimPrefix(escrowPkgPath(), dom)
	relVault := strings.TrimPrefix(agentVaultPkgPath(), dom)

	var sb strings.Builder
	sb.WriteString("# BreakPay — Live Onyx Interactive Demo Launcher\n\n")
	sb.WriteString("Every action below runs via plain `MsgCall` (`gnokey maketx call` or gnoweb links) — 100% compatible with Onyx `run_submitters` policy.\n\n")
	sb.WriteString("- **Main Arena:** [" + relArena + "](" + relArena + ")\n")
	sb.WriteString("- **Demo Escrow Realm:** [" + relEscrow + "](" + relEscrow + ")\n")
	sb.WriteString("- **Demo AgentVault Realm:** [" + relVault + "](" + relVault + ")\n\n")

	sb.WriteString("## Seeded Live IDs\n\n")
	sb.WriteString("| Scenario | Arena ID | Live Action |\n")
	sb.WriteString("| :--- | :-: | :--- |\n")
	sb.WriteString("| Engine 2 — Escrow Guard | #" + strconv.FormatUint(escrowGuardID, 10) + " (PoC Tab #" + strconv.FormatUint(escrowPocTabID, 10) + ") | [Run Atomic Escrow Exploit](" + relDemo + "$help&func=TriggerAtomicEscrowExploit&guardID=" + strconv.FormatUint(escrowGuardID, 10) + "&pocTabID=" + strconv.FormatUint(escrowPocTabID, 10) + ") |\n")
	sb.WriteString("| Engine 2 — AgentVault Guard | #" + strconv.FormatUint(agentGuardID, 10) + " (Policy #" + strconv.FormatUint(agentPolicyID, 10) + ") | [Run Atomic AgentVault Exploit](" + relDemo + "$help&func=TriggerAtomicAgentVaultExploit&guardID=" + strconv.FormatUint(agentGuardID, 10) + "&policyID=" + strconv.FormatUint(agentPolicyID, 10) + ") |\n")
	sb.WriteString("| Engine 1 — AMM Glass Cage | Bounty #" + strconv.FormatUint(ammBountyID, 10) + " (Subs #" + strconv.FormatUint(ammSubPanicID, 10) + ", #" + strconv.FormatUint(ammSubRoundID, 10) + ", #" + strconv.FormatUint(ammSubCleanID, 10) + ") | [Open Glass Cage](" + relArena + ":bounty/" + strconv.FormatUint(ammBountyID, 10) + ") |\n")
	return sb.String()
}
