package arena

import (
	"chain/runtime"
	"chain/runtime/unsafe"
	"strconv"
	"strings"

	"gno.land/p/breakpay/core"
)

const maxRenderRows = 25

// Render serves BreakPay's zero-server interactive gnoweb interface.
// Routes:
//   - ""              -> Full Overview (Engine 2 Live Guards + Engine 1 Glass Cage)
//   - "guard/<id>"    -> Detailed Live Guard audit view & atomic sandwich guide
//   - "bounty/<id>"   -> Detailed Glass Cage bounty with 1-click BreakFast txlinks
func Render(path string) string {
	relPath := currentRelRealmPath()
	if strings.HasPrefix(path, "guard/") {
		id, err := strconv.ParseUint(strings.TrimPrefix(path, "guard/"), 10, 64)
		if err != nil {
			return "# BreakPay\n\nInvalid guard ID."
		}
		return renderGuardDetail(relPath, id)
	}
	if strings.HasPrefix(path, "bounty/") {
		id, err := strconv.ParseUint(strings.TrimPrefix(path, "bounty/"), 10, 64)
		if err != nil {
			return "# BreakPay\n\nInvalid bounty ID."
		}
		return renderBountyDetail(relPath, id)
	}
	return renderOverview(relPath)
}

func currentRelRealmPath() string {
	curPath := unsafe.CurrentRealm().PkgPath()
	dom := runtime.ChainDomain()
	return strings.TrimPrefix(curPath, dom)
}

func renderOverview(relPath string) string {
	var sb strings.Builder
	solvOK, solvMsg := CheckArenaSolvency()
	solvBadge := "SOLVENT"
	if !solvOK {
		solvBadge = "ALERT: " + solvMsg
	}

	sb.WriteString("# BreakPay — Zero-Committee Bug Bounties & Anti-Slop Arena\n\n")
	sb.WriteString("> **Live on Gno.land** | Block `#" + strconv.FormatInt(runtime.ChainHeight(), 10) + "` | ")
	sb.WriteString("Arena Vault: **" + solvBadge + "** | ")
	sb.WriteString("Total Paid Out: **" + core.FormatUGNOT(totalPaidOut) + "** | ")
	sb.WriteString("Slop Slashed: **" + core.FormatUGNOT(totalSlashed) + "** | ")
	sb.WriteString("5% Burn Reserve (No Admin Key): **" + core.FormatUGNOT(protocolFees) + "**\n\n")

	// Engine 2 — Lead Product
	sb.WriteString("## Engine 2: Live Realm Bug Bounties & Auto Circuit Breakers\n\n")
	sb.WriteString("Standing 24/7 trustless bug bounties protecting live Gno realms. Proven exploits pay white-hats **and** trigger `EmergencyPause` atomically in one `maketx run` transaction.\n\n")
	if len(guards) == 0 {
		sb.WriteString("_No live realm guards registered yet._\n\n")
	} else {
		sb.WriteString("| ID | Protected Realm | Standing Bounty | Status | Live Health | Details |\n")
		sb.WriteString("| :-: | :--- | ---: | :-: | :--- | :--- |\n")
		limit := len(guards)
		if limit > maxRenderRows {
			limit = maxRenderRows
		}
		for i := 0; i < limit; i++ {
			g := guards[i]
			idStr := strconv.FormatUint(g.ID, 10)
			healthStr := "N/A"
			if g.Probe != nil {
				ok, msg := g.Probe()
				if ok {
					healthStr = "HEALTHY"
				} else {
					healthStr = "BROKEN: " + core.EscapeMDCell(msg)
				}
			}
			bountyStr := core.FormatUGNOT(g.Bounty)
			if g.Status == GuardTriggered {
				bountyStr = "Paid " + core.FormatUGNOT(g.PayoutSent)
			}
			sb.WriteString("| #" + idStr + " | `" + core.EscapeMDCell(g.Name) + "` (`" + core.EscapeMDCell(g.RealmPkgPath) + "`) | ")
			sb.WriteString(bountyStr + " | **" + g.Status.String() + "** | " + healthStr + " | ")
			sb.WriteString("[Inspect](" + relPath + ":guard/" + idStr + ") |\n")
		}
		sb.WriteString("\n")
	}

	// Engine 1 — Anti-Slop Glass Cage
	sb.WriteString("## Engine 1: Anti-Slop `/p/` Glass Cage Bounties\n\n")
	sb.WriteString("Builders post a refundable security deposit; buggy AI slop gets caught live on-chain via `recover()` (or Path-2 liveness countdown) and pays `95%` of the bond straight to the hunter. Honest clean losers get `100%` refunded.\n\n")
	if len(bounties) == 0 {
		sb.WriteString("_No Glass Cage bounties posted yet._\n\n")
	} else {
		sb.WriteString("| ID | Bounty | Mode | Prize | Min Deposit | Submissions | Status | Arena |\n")
		sb.WriteString("| :-: | :--- | :-: | ---: | ---: | :-: | :-: | :--- |\n")
		limit := len(bounties)
		if limit > maxRenderRows {
			limit = maxRenderRows
		}
		for i := 0; i < limit; i++ {
			b := bounties[i]
			idStr := strconv.FormatUint(b.ID, 10)
			sb.WriteString("| #" + idStr + " | **" + core.EscapeMDCell(b.Title) + "** | " + b.Mode.String() + " | ")
			sb.WriteString(core.FormatUGNOT(b.Prize) + " | " + core.FormatUGNOT(b.MinBond) + " | ")
			sb.WriteString(strconv.Itoa(len(b.SubIDs)) + " | **" + b.Status.String() + "** | ")
			sb.WriteString("[Open Cage](" + relPath + ":bounty/" + idStr + ") |\n")
		}
		sb.WriteString("\n")
	}

	return sb.String()
}

func renderGuardDetail(relPath string, guardID uint64) string {
	if guardID == 0 || guardID > uint64(len(guards)) {
		return "# BreakPay\n\nGuard #" + strconv.FormatUint(guardID, 10) + " not found.\n\n[Back](" + relPath + ")"
	}
	g := guards[guardID-1]
	idStr := strconv.FormatUint(g.ID, 10)
	ok, healthMsg := g.Probe()
	healthStr := "HEALTHY"
	if !ok {
		healthStr = "BROKEN (" + core.EscapeMDCell(healthMsg) + ")"
	}

	var sb strings.Builder
	sb.WriteString("# Live Guard #" + idStr + ": " + core.EscapeMDCell(g.Name) + "\n\n")
	sb.WriteString("[<- Back to Arena](" + relPath + ")\n\n")
	sb.WriteString("- **Target Realm:** `" + core.EscapeMDCell(g.RealmPkgPath) + "`\n")
	sb.WriteString("- **Sponsor:** `" + core.ShortAddr(g.Sponsor) + "`\n")
	sb.WriteString("- **Status:** **" + g.Status.String() + "**\n")
	sb.WriteString("- **Standing Bounty:** **" + core.FormatUGNOT(g.Bounty) + "**\n")
	sb.WriteString("- **Live Health Probe:** `" + healthStr + "`\n")
	sb.WriteString("- **Sponsor Withdrawal Timelock:** `" + strconv.FormatInt(g.WithdrawDelayBlocks, 10) + "` blocks\n")

	if g.Status == GuardTriggered {
		sb.WriteString("\n## Exploit Proof & Emergency Circuit Breaker Receipt\n\n")
		sb.WriteString("- **White-Hat Winner:** `" + string(g.Winner) + "`\n")
		sb.WriteString("- **Payout Sent:** **" + core.FormatUGNOT(g.PayoutSent) + "**\n")
		sb.WriteString("- **Triggered Block:** `#" + strconv.FormatInt(g.TriggeredAtHeight, 10) + "`\n")
		sb.WriteString("- **EmergencyPause Fired:** `" + strconv.FormatBool(g.PausedTriggered) + "`\n")
		sb.WriteString("- **Invariant Failure:** `" + core.EscapeMDCell(g.BreakReason) + "`\n")
	} else if g.Status == GuardActive {
		sb.WriteString("\n## How to Prove a Live Exploit Atomically (`maketx run`)\n\n")
		sb.WriteString("```go\n")
		sb.WriteString("arena.BeginExploitAttempt(cross, " + idStr + ")      // 1. Confirm healthy\n")
		sb.WriteString("// 2. Execute exploit calls against " + core.EscapeMDCell(g.RealmPkgPath) + "\n")
		sb.WriteString("arena.FinalizeExploitAttempt(cross, " + idStr + ")   // 3. Pay bounty + auto-pause!\n")
		sb.WriteString("```\n\n")
		sb.WriteString("[Request Sponsor Withdraw](" + core.TxCallURL(relPath, "RequestWithdrawGuard", "guardID", idStr) + ")\n")
	}
	return sb.String()
}

func renderBountyDetail(relPath string, bountyID uint64) string {
	if bountyID == 0 || bountyID > uint64(len(bounties)) {
		return "# BreakPay\n\nBounty #" + strconv.FormatUint(bountyID, 10) + " not found.\n\n[Back](" + relPath + ")"
	}
	b := bounties[bountyID-1]
	idStr := strconv.FormatUint(b.ID, 10)
	var sb strings.Builder
	sb.WriteString("# Glass Cage Bounty #" + idStr + ": " + core.EscapeMDCell(b.Title) + "\n\n")
	sb.WriteString("[<- Back to Arena](" + relPath + ")\n\n")
	sb.WriteString("> " + core.EscapeMDCell(b.Description) + "\n\n")
	sb.WriteString("- **Verification Mode:** **" + b.Mode.String() + "**\n")
	sb.WriteString("- **Prize:** **" + core.FormatUGNOT(b.Prize) + "** | **Refundable Min Deposit:** **" + core.FormatUGNOT(b.MinBond) + "**\n")
	sb.WriteString("- **Challenge Window:** `" + strconv.FormatInt(b.ChallengeBlocks, 10) + "` blocks | **Liveness Countdown:** `" + strconv.FormatInt(b.LivenessBlocks, 10) + "` blocks\n")
	sb.WriteString("- **Status:** **" + b.Status.String() + "**\n\n")

	if len(b.SubIDs) == 0 {
		sb.WriteString("_No solver submissions yet._\n")
		return sb.String()
	}

	sb.WriteString("## Candidate `/p/` Solvers Inside the Glass Cage\n\n")
	sb.WriteString("| Sub ID | Package Path | Deposit | Status | Details / 1-Click Action |\n")
	sb.WriteString("| :-: | :--- | ---: | :-: | :--- |\n")
	limit := len(b.SubIDs)
	if limit > maxRenderRows {
		limit = maxRenderRows
	}
	for i := 0; i < limit; i++ {
		s := submissions[b.SubIDs[i]-1]
		sid := strconv.FormatUint(s.ID, 10)
		action := ""
		switch s.Status {
		case SubActive:
			if b.CommitThreshold > 0 && s.Bond >= b.CommitThreshold {
				action = "[CommitBreak](" + core.TxCallURL(relPath, "CommitBreak", "subID", sid) + ") · [ChallengeLiveness](" + core.TxCallURL(relPath, "ChallengeLiveness", "subID", sid) + ")"
			} else {
				action = "[1-Click BreakFast](" + core.TxCallURL(relPath, "BreakFast", "subID", sid) + ") · [ChallengeLiveness](" + core.TxCallURL(relPath, "ChallengeLiveness", "subID", sid) + ")"
			}
		case SubSlashed:
			action = "KILLED by `" + core.ShortAddr(s.Breaker) + "` (" + core.FormatUGNOT(s.BreakerReward) + ") — `" + core.EscapeMDCell(s.BreakReason) + "`"
		case SubWon:
			action = "WINNER (`" + core.ShortAddr(s.Owner) + "`)"
		case SubRefunded:
			action = "Clean 100% Deposit Refunded"
		}
		sb.WriteString("| #" + sid + " | `" + core.EscapeMDCell(s.PkgPath) + "` | " + core.FormatUGNOT(s.Bond) + " | **" + s.Status.String() + "** | " + action + " |\n")
	}

	if b.Status == BountyOpen {
		sb.WriteString("\n[Settle Bounty](" + core.TxCallURL(relPath, "SettleBounty", "bountyID", idStr) + ")\n")
	}
	return sb.String()
}
