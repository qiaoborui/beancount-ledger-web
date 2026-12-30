package app

import (
	"context"
	"strings"
)

// hiddenAccountKey on an account's `open` leaves the account out of the app's
// pages and statistics:
//
//	2024-01-01 open Assets:Old:Fund CNY
//	  hidden: TRUE
//
// A transaction whose money moves only through hidden accounts is left out
// whole, with its spending and income. One that also moves a visible account
// stays, since that account's balance needs it; only its hidden side is no
// longer counted.
const hiddenAccountKey = "hidden"

func (account Account) hidden() bool {
	if !moneyAccount(account.Account) {
		return false
	}
	switch value := account.Metadata[hiddenAccountKey].(type) {
	case bool:
		return value
	case string:
		return strings.EqualFold(strings.TrimSpace(value), "true")
	}
	return false
}

func moneyAccount(account string) bool {
	return strings.HasPrefix(account, "Assets:") || strings.HasPrefix(account, "Liabilities:")
}

// visibleSnapshot is the ledger without its hidden accounts: what the pages,
// widgets and Pilot count. It is the snapshot itself when nothing is hidden.
// Writes, imports, reconciliation and the BQL page use the whole snapshot.
func visibleSnapshot(snapshot *LedgerSnapshot) *LedgerSnapshot {
	if snapshot == nil || snapshot.hiddenAccounts != nil {
		return snapshot
	}
	hidden := map[string]bool{}
	for _, account := range snapshot.Accounts {
		if account.hidden() {
			hidden[account.Account] = true
		}
	}
	if len(hidden) == 0 {
		return snapshot
	}
	derived := snapshot.derived
	if derived == nil {
		return withoutHiddenAccounts(snapshot, hidden)
	}
	derived.mu.Lock()
	defer derived.mu.Unlock()
	if derived.visible == nil {
		derived.visible = withoutHiddenAccounts(snapshot, hidden)
	}
	return derived.visible
}

func withoutHiddenAccounts(snapshot *LedgerSnapshot, hidden map[string]bool) *LedgerSnapshot {
	visible := *snapshot
	visible.hiddenAccounts, visible.allAccounts = hidden, snapshot.Accounts
	visible.derived, visible.RawBalances, visible.Balances, visible.AccountBalances = nil, nil, nil, nil
	if source := snapshot.localSource; source != nil {
		// The editable view is kept with the drafts, so it cannot be shared.
		visible.localSource = &localSourceDrafts{controls: source.controls,
			controlIndices: source.controlIndices, deferred: source.deferred}
	}

	visible.Accounts = make([]Account, 0, len(snapshot.Accounts))
	for _, account := range snapshot.Accounts {
		if !hidden[account.Account] {
			visible.Accounts = append(visible.Accounts, account)
		}
	}
	visible.BalanceAssertions = make([]BalanceAssertion, 0, len(snapshot.BalanceAssertions))
	for _, assertion := range snapshot.BalanceAssertions {
		if !hidden[assertion.Account] {
			visible.BalanceAssertions = append(visible.BalanceAssertions, assertion)
		}
	}

	visible.wholePostings = map[int][]Posting{}
	visible.Transactions = make([]Transaction, 0, len(snapshot.Transactions))
	position := make([]int, len(snapshot.Transactions))
	for index, txn := range snapshot.Transactions {
		postings, keep := visiblePostings(txn.Postings, hidden, func(p *Posting) string { return p.Account })
		if !keep {
			position[index] = -1
			continue
		}
		at := len(visible.Transactions)
		position[index] = at
		if len(postings) != len(txn.Postings) {
			visible.wholePostings[at] = txn.Postings
			txn.Postings = postings
		}
		visible.Transactions = append(visible.Transactions, txn)
	}
	moved := func(order []int) []int {
		if order == nil {
			return nil
		}
		out := make([]int, 0, len(visible.Transactions))
		for _, index := range order {
			if at := position[index]; at >= 0 {
				out = append(out, at)
			}
		}
		return out
	}
	visible.transactionsAsc, visible.transactionsDesc = moved(snapshot.transactionsAsc), moved(snapshot.transactionsDesc)
	prepareLedgerSnapshot(&visible)
	return &visible
}

// visiblePostings drops the postings to hidden accounts, or reports false when
// the money of the whole transaction moves through hidden accounts only.
func visiblePostings[P any](postings []P, hidden map[string]bool, account func(*P) string) ([]P, bool) {
	dropped, shown := 0, false
	for i := range postings {
		name := account(&postings[i])
		if hidden[name] {
			dropped++
		} else if moneyAccount(name) {
			shown = true
		}
	}
	if dropped == 0 {
		return postings, true
	}
	if !shown {
		return nil, false
	}
	out := make([]P, 0, len(postings)-dropped)
	for i := range postings {
		if !hidden[account(&postings[i])] {
			out = append(out, postings[i])
		}
	}
	return out, true
}

// visibleEntry is a directive of BeanEntries as the snapshot counts it. The
// slice itself always holds the whole ledger.
func (snapshot *LedgerSnapshot) visibleEntry(entry BeanEntry) (BeanEntry, bool) {
	if len(snapshot.hiddenAccounts) == 0 || entry.Kind != "transaction" {
		return entry, true
	}
	postings, keep := visiblePostings(entry.Postings, snapshot.hiddenAccounts, func(p *parsedPosting) string { return p.Account })
	entry.Postings = postings
	return entry, keep
}

func (snapshot *LedgerSnapshot) visibleEntries() []BeanEntry {
	if len(snapshot.hiddenAccounts) == 0 {
		return snapshot.BeanEntries
	}
	out := make([]BeanEntry, 0, len(snapshot.BeanEntries))
	for _, entry := range snapshot.BeanEntries {
		if entry, keep := snapshot.visibleEntry(entry); keep {
			out = append(out, entry)
		}
	}
	return out
}

// everyAccount includes the hidden accounts, which the app lists to bring back.
func (snapshot *LedgerSnapshot) everyAccount() []Account {
	if snapshot.allAccounts != nil {
		return snapshot.allAccounts
	}
	return snapshot.Accounts
}

// listed gives rows their hidden postings back: a transfer still names both of
// its accounts, and an edit starts from the whole transaction.
func (o transactionOrder) listed(snapshot *LedgerSnapshot) transactionOrder {
	o.whole = snapshot.wholePostings
	return o
}

// accountSnapshot is what the page of one account reads: the whole ledger for
// a hidden account, which can still be opened from the list of hidden ones.
func accountSnapshot(snapshot *LedgerSnapshot, account string) *LedgerSnapshot {
	visible := visibleSnapshot(snapshot)
	if visible != nil && visible.hiddenAccounts[account] {
		return snapshot
	}
	return visible
}

// counted is the snapshot this server's reports read. Only the app hides
// accounts; the web client has no way to show them again.
func (s *Server) counted(snapshot *LedgerSnapshot) *LedgerSnapshot {
	if s.cfg.localTransport {
		return visibleSnapshot(snapshot)
	}
	return snapshot
}

func (s *LedgerReadService) counted(snapshot *LedgerSnapshot) *LedgerSnapshot {
	if s.cache != nil && s.cache.cfg.localTransport {
		return visibleSnapshot(snapshot)
	}
	return snapshot
}

// countedSnapshots serves the visible ledger to readers that only report.
type countedSnapshots struct{ *LedgerReadService }

func (s countedSnapshots) Snapshot(ctx context.Context) (*LedgerSnapshot, error) {
	return s.count(s.LedgerReadService.Snapshot(ctx))
}

func (s countedSnapshots) SnapshotLite(ctx context.Context) (*LedgerSnapshot, error) {
	return s.count(s.LedgerReadService.SnapshotLite(ctx))
}

func (s countedSnapshots) count(snapshot *LedgerSnapshot, err error) (*LedgerSnapshot, error) {
	if err != nil {
		return nil, err
	}
	return s.counted(snapshot), nil
}
