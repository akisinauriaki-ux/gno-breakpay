// Package demo_escrow is a realistic TavernTab-style GNOT escrow realm
// protected by BreakPay Engine 2 (Live Invariant Bug Bounty + Auto Pause).
//
// It intentionally contains ONE realistic accounting flaw in CancelWithTip
// so judges can watch a white-hat prove the exploit atomically via maketx run,
// collect the standing GNOT bounty, and automatically trigger EmergencyPause
// before remaining user tabs can be drained.
package demo_escrow

import (
	"chain"
	"chain/banker"
	"chain/runtime/unsafe"
	"strconv"
	"strings"

	"gno.land/p/breakpay/core"
)

type Tab struct {
	ID      uint64
	Payer   address
	Payee   address
	Amount  int64
	Settled bool
}

var (
	selfAddr             = chain.PackageAddress(unsafe.CurrentRealm().PkgPath())
	owner                address
	guardian             address // authorized BreakPay Arena address
	paused               bool
	tabs                 []*Tab
	totalOpenLiabilities int64
)

func InitAdmin(cur realm, admin address, breakpayGuardian address) {
	if owner != "" && cur.Previous().Address() != owner {
		panic("only owner")
	}
	owner = admin
	guardian = breakpayGuardian
}

func OpenTab(cur realm, payee address, amount int64) uint64 {
	if paused {
		panic("escrow is emergency paused")
	}
	if amount <= 0 {
		panic("amount must be positive")
	}
	bal := banker.NewReadonlyBanker().GetCoin(cur.Address(), core.DenomUGNOT)
	if bal < core.SafeAddInt64(totalOpenLiabilities, amount) {
		panic("insufficient ugnot deposited for tab")
	}

	id := uint64(len(tabs) + 1)
	tabs = append(tabs, &Tab{
		ID:     id,
		Payer:  cur.Previous().Address(),
		Payee:  payee,
		Amount: amount,
	})
	totalOpenLiabilities = core.SafeAddInt64(totalOpenLiabilities, amount)
	return id
}

func SettleTab(cur realm, tabID uint64) {
	if paused {
		panic("escrow is emergency paused")
	}
	t := mustTab(tabID)
	if t.Settled {
		panic("tab already settled")
	}
	if cur.Previous().Address() != t.Payer {
		panic("only payer may settle")
	}
	t.Settled = true
	totalOpenLiabilities -= t.Amount
	bkr := banker.NewBanker(banker.BankerTypeRealmSend, cur)
	bkr.SendCoins(cur.Address(), t.Payee, chain.Coins{{Denom: core.DenomUGNOT, Amount: t.Amount}})
}

// CancelWithTip contains a realistic fee/tip accounting bug: it refunds
// tab.Amount + tip from the shared escrow vault while only reducing
// totalOpenLiabilities by tab.Amount — violating vault solvency!
func CancelWithTip(cur realm, tabID uint64, tip int64) {
	if paused {
		panic("escrow is emergency paused")
	}
	t := mustTab(tabID)
	if t.Settled {
		panic("tab already settled")
	}
	if cur.Previous().Address() != t.Payer {
		panic("only payer may cancel")
	}
	if tip < 0 {
		panic("negative tip")
	}
	t.Settled = true
	totalOpenLiabilities -= t.Amount
	// VULNERABILITY: sends t.Amount + tip out of shared pool!
	out := core.SafeAddInt64(t.Amount, tip)
	bkr := banker.NewBanker(banker.BankerTypeRealmSend, cur)
	bkr.SendCoins(cur.Address(), t.Payer, chain.Coins{{Denom: core.DenomUGNOT, Amount: out}})
}

// CheckHealthy is the read-only invariant probe registered with BreakPay Engine 2:
// the vault's actual ugnot balance must ALWAYS cover 100% of open tabs.
func CheckHealthy() (bool, string) {
	bal := banker.NewReadonlyBanker().GetCoin(selfAddr, core.DenomUGNOT)
	if bal < totalOpenLiabilities {
		return false, "INSOLVENT: vault " + strconv.FormatInt(bal, 10) + " < open tabs " + strconv.FormatInt(totalOpenLiabilities, 10)
	}
	return true, "ok"
}

// EmergencyPause is invoked atomically by BreakPay the millisecond a white-hat
// proves CheckHealthy() == false, protecting all remaining depositors.
func EmergencyPause(cur realm) {
	if guardian == "" || cur.Previous().Address() != guardian {
		panic("unauthorized emergency pause caller")
	}
	paused = true
}

func IsPaused() bool           { return paused }
func OpenLiabilities() int64   { return totalOpenLiabilities }
func TabCount() int            { return len(tabs) }
func GuardianAddress() address { return guardian }

func mustTab(id uint64) *Tab {
	if id == 0 || id > uint64(len(tabs)) {
		panic("tab not found")
	}
	return tabs[id-1]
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
	bal := banker.NewReadonlyBanker().GetCoin(selfAddr, core.DenomUGNOT)

	sb.WriteString("# Demo EscrowTab (Protected by BreakPay Engine 2)\n\n")
	sb.WriteString("- **Operational State:** **" + status + "**\n")
	sb.WriteString("- **Health Invariant:** `" + health + "`\n")
	sb.WriteString("- **Vault Balance:** " + core.FormatUGNOT(bal) + " | **Open Liabilities:** " + core.FormatUGNOT(totalOpenLiabilities) + "\n")
	sb.WriteString("- **Open/Total Tabs:** " + strconv.Itoa(len(tabs)) + "\n")
	return sb.String()
}
