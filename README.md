# BreakPay — Zero-Committee Bug Bounties & Anti-Slop Verification Arena for Gno.land

> **24/7 Trustless Bug Bounties + Automatic Emergency Circuit Breakers for Live Gno Realms — plus an On-Chain Anti-Slop `/p/` Glass Cage where buggy AI spam pays bug hunters automatically.**

Built natively for **Gno.land Onyx Testnet (`onyx-1`, `chain/onyx`)** and the **DoraHacks Gnome Tavern Hackathon**.

---

## Why BreakPay Only Works on Gno.land

Traditional chains (Solidity/EVM, Solana) cannot run BreakPay cleanly because they lack readable on-chain source packages, first-class stateless `/p/` pure functions, zero-server `gnoweb` rendering, and ephemeral `maketx run` atomic scripts.

BreakPay combines **two complementary security engines** inside one sovereign, admin-keyless realm (`gno.land/r/breakpay/arena`):

### Engine 2 (Core 24/7 Product): Zero-Committee Immunefi for Live Gno Realms
Every live Gno.land realm holding real GNOT (escrows, DEXs, lending vaults, DAO treasuries, AI agent guards) registers a standing bug bounty, a read-only `CheckHealthy() (bool, string)` invariant probe, and an `EmergencyPause(cur realm)` circuit-breaker hook.

When a white-hat researcher (or autonomous `gnomcp` security agent) discovers a live exploit, there are **no PDFs, no 90-day committee arguments, and no stolen user funds**. In **one atomic `maketx run` transaction**:
1. `arena.BeginExploitAttempt(cross(cur), guardID)` — confirms `CheckHealthy() == true` *before* the exploit and pins `(caller, blockHeight)` (stale abandoned attempts auto-expire next block so trolls cannot grief).
2. The white-hat executes the minimal real exploit against the target realm.
3. `arena.FinalizeExploitAttempt(cross(cur), guardID)` — verifies `CheckHealthy() == false` -> **atomically pays 100% of the GNOT bug bounty to the white-hat AND invokes `target.EmergencyPause(cross(cur))`** before black-hats can drain remaining users.
- **Anti-Rug Timelock:** Sponsors cannot pull a standing bounty instantly (`RequestWithdrawGuard` -> wait `WithdrawDelayBlocks` -> `ExecuteWithdrawGuard`).

### Engine 1 (Anti-Slop Wing): On-Chain `/p/` Glass Cage Bounties
Gno.land previously paused its open Bounty Program because zero-cost AI spam flooded human reviewers. Engine 1 fixes the economics for deterministic `/p/` libraries across **three mathematically exact verification modes** (`Invariant`, `Differential`, `Witness`):
- **Proportional Refundable Deposit (1%–5%):** Honest builders whose code stays unbroken **always get 100% refunded** even if another builder finishes first (`RefundCleanSubmission`).
- **Live Onyx-Safe Panic Recovery:** Instead of relying on `revive()` (which is `ReviveEnabled=false` on live Onyx nodes), BreakPay requires **pure `/p/` function values** (`func(string) string`). Because pure `/p/` calls do not cross a realm boundary (`isRealmBoundary == false`), standard Go `recover()` catches crashes live on Onyx and wires **95%** of the spammer's deposit straight to the hunter (**5%** permanently burned to make self-breaking strictly negative EV).
- **Dual-Call Determinism Check:** Executes `fn(input)` twice per probe to detect and slash sneaky stateful closures that lie across calls.
- **Path-2 Trustless Liveness Countdown (Kills `for {}` Gas-Bombs Without Humans):** If a malicious solver hides an infinite loop (Out-Of-Gas) or cross-realm abort, `ChallengeLiveness` stores the killer input cheaply (~20k gas) with a 10% anti-griefing bond; `ProveTermination` is consensus-impossible for `for {}`, so `ClaimLivenessDefault` auto-slashes after `K` blocks.
- **Adaptive Anti-Front-Run:** 1-click `BreakFast` via native `gnoweb` `$help&func=...` links for demos/small bonds, plus 2-step length-prefixed SHA-256 `CommitBreak` -> `RevealBreak` for high-stakes mainnet bounties.

---

## Architecture & Package Layout

| Package | Role | Key Security Invariants |
| :--- | :--- | :--- |
| `gno.land/p/breakpay/core` | Stateless types, overflow-safe `SplitSlashBond`, domain-separated SHA-256 commit-reveal, native `$help&func=...` link builder | `reward + fee == bond` even near `math.MaxInt64`; zero external deps |
| `gno.land/r/breakpay/arena` | Flagship Dual-Engine realm (`guards.gno`, `bounties.gno`, `types.gno`, `render.gno`) | `banker.GetCoin(selfAddr, "ugnot") >= totalAccountedUGNOT` (immune to `OriginSend` phantom payments in `maketx run`); strict CEI + reentrancy lock; zero admin keys |
| `gno.land/p/breakpay/demo_solvers` | Live Engine 1 solvers (`AmmSlopPanic`, `AmmSlopRounding`, `AmmClean`) | Demonstrates both crash-slashing and subtle k-invariant rounding-drain slashing |
| `gno.land/r/breakpay/demo_escrow` | Live Engine 2 demo #1 (TavernTab-style escrow with subtle `CancelWithTip` solvency bug) | `CheckHealthy()` verifies `vault >= openLiabilities`; auto-paused on exploit |
| `gno.land/r/breakpay/demo_agentvault` | Live Engine 2 demo #2 (GALcredentials-style agent vault with `RefundAllowance` cap bypass) | `CheckHealthy()` verifies `actualSpent <= dailyCap`; auto-paused on exploit |
| `bot/` (`github.com/breakpay/breakpay-bot`) | Pure-stdlib Go 1.26.11 hexagonal Breaker Bot CLI & JSON-RPC 2.0 stdio MCP Server | Zero third-party deps, `100.0%` (`20/20`) AST mutation kill score, `3/3` native Go fuzz targets, `0` CVEs (`govulncheck`), `0` `gosec`/`staticcheck`/race findings |

---

## Companion Go 1.26 Breaker Bot & MCP Server (`bot/`)

A pure-stdlib Go 1.26.11 binary that talks directly to live Gno.land Onyx ABCI RPC (`/status`, `vm/qrender`, `vm/qeval`) and exposes a **JSON-RPC 2.0 MCP server** so Claude Code, Cursor, or Gemini CLI can patrol BreakPay autonomously right alongside `gnomcp`:

```powershell
cd bot
go run ./cmd/breakpay-bot status                                 # Live Onyx (onyx-1) height & status
go run ./cmd/breakpay-bot inspect -realm gno.land/r/<ns>/arena   # Live ABCI vm/qrender inspection
go run ./cmd/breakpay-bot hunt -profile slop_rounding -sub 2     # Find counter-example + print gnokey cmd
go run ./cmd/breakpay-bot commit -sub 1 -breaker g1... -salt s -input "0,1000,0"
go run ./cmd/breakpay-bot mcp                                    # Stdio MCP server (4 BreakPay tools)
```

---

## Quick Verification (Exact `chain/onyx` Compiler)

```powershell
# Run lint + full adversarial unit tests + external maketx filetest + gas metrics across all 5 packages:
.\scripts\test_all.ps1
```

## Deploy to Onyx Testnet (`onyx-1`)

```powershell
# 1. Switch namespace to your Onyx g1... address or registered username:
.\scripts\set_namespace.ps1 -FromNamespace breakpay -ToNamespace <YOUR_NAMESPACE>

# 2. Deploy all 5 packages in clean dependency order:
.\scripts\deploy_onyx.ps1 -KeyName <YOUR_GNOKEY> -Namespace <YOUR_NAMESPACE>
```

---

## 6-Month Builder Retention Roadmap
- **Month 1–2:** Mainnet/Onyx onboarding SDK (`p/breakpay/guard` 10-line template) + live integration PRs for Gnome Tavern & Gno.land DeFi/DAO realms.
- **Month 3–4:** Open-source `gnomcp` Breaker Agent skill that continuously monitors `Render()` on BreakPay, runs local fuzzing against active Glass Cage solvers & Engine 2 realms, and submits verifiable proofs.
- **Month 5–6:** Multi-coin GRC20 bug-bounty support + formal invariant templates for AMMs, escrows, and GovDAO treasuries.
