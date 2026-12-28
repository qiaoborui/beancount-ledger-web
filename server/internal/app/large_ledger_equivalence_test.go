package app

import (
	"encoding/json"
	"fmt"
	"math/rand"
	"reflect"
	"strings"
	"testing"
)

// The history used to be valued after every transaction, keeping the last row
// of each day. Valuing once per day must give the same rows.
func TestNetWorthHistoryMatchesValuingAfterEveryTransaction(t *testing.T) {
	random := rand.New(rand.NewSource(1))
	accounts := []string{"Assets:Bank", "Assets:Broker", "Liabilities:Card", "Expenses:Food", "Income:Salary", "Equity:Opening"}
	currencies := []string{"CNY", "USD", "HOOL", "UNPRICED", ""}
	prices := []Price{}
	for day := 1; day <= 28; day += 3 {
		date := fmt.Sprintf("2026-02-%02d", day)
		prices = append(prices,
			Price{Date: date, Currency: "USD", QuoteCurrency: "CNY", Amount: 700 + random.Intn(20)},
			Price{Date: date, Currency: "HOOL", QuoteCurrency: "USD", Amount: 10_000 + random.Intn(900)})
	}
	txns := make([]Transaction, 400)
	for i := range txns {
		txns[i] = Transaction{Date: fmt.Sprintf("2026-%02d-%02d", 1+i/140, 1+i%140/5)}
		for range 1 + random.Intn(3) {
			txns[i].Postings = append(txns[i].Postings, Posting{Account: accounts[random.Intn(len(accounts))],
				Amount: random.Intn(200_000) - 100_000, Currency: currencies[random.Intn(len(currencies))]})
		}
	}
	for _, target := range []string{"CNY", "USD"} {
		index := NewPriceIndex(prices)
		var want []NetWorthPoint
		for i, txn := range txns {
			var point NetWorthPoint
			point.Date = txn.Date
			for account, balance := range CurrentBalances(txns[:i+1]) {
				value := 0
				for currency, amount := range balance {
					if converted, ok := index.Valuation(amount, currency, target, txn.Date); ok {
						value += converted
					}
				}
				if strings.HasPrefix(account, "Assets:") {
					point.Assets += value
				} else if strings.HasPrefix(account, "Liabilities:") {
					point.Liabilities -= value
				}
			}
			point.NetWorth = point.Assets - point.Liabilities
			if len(want) > 0 && want[len(want)-1].Date == txn.Date {
				want = want[:len(want)-1]
			}
			want = append(want, point)
		}
		if got := netWorthHistoryInCurrencyAsc(txns, prices, target); !reflect.DeepEqual(got, want) {
			t.Fatalf("%s: got %d rows, want %d", target, len(got), len(want))
		}
	}
	if rows := netWorthHistoryInCurrencyAsc(nil, prices, "CNY"); rows != nil {
		t.Fatalf("empty ledger has rows: %v", rows)
	}
}

func TestSnapshotNetWorthHistoryIsKeptPerCurrency(t *testing.T) {
	snapshot := &LedgerSnapshot{Transactions: []Transaction{{Date: "2026-01-02", Postings: []Posting{{Account: "Assets:Bank", Amount: 700, Currency: "CNY"}}}},
		Prices: []Price{{Date: "2026-01-01", Currency: "USD", QuoteCurrency: "CNY", Amount: 700}}}
	prepareLedgerSnapshot(snapshot)
	for range 2 {
		for currency, want := range map[string]int{"CNY": 700, "USD": 100} {
			if rows := snapshotNetWorthHistory(snapshot, currency); len(rows) != 1 || rows[0].Assets != want {
				t.Fatalf("%s: %+v", currency, rows)
			}
		}
	}
}

func TestCanonicalInvestmentLotsUpdateInPlace(t *testing.T) {
	unit := 2.0
	lot := func(key string, quantity float64) InvestmentLot {
		value := unit * quantity
		return InvestmentLot{canonicalCostKey: key, Quantity: quantity, UnitCost: &unit, CostValue: &value}
	}
	var lots []InvestmentLot
	for _, step := range []struct {
		key      string
		quantity float64
		want     string
	}{
		{"a", 3, "a3"}, {"b", 4, "a3 b4"}, {"c", 5, "a3 b4 c5"},
		{"b", -1, "a3 b3 c5"}, {"a", -3, "b3 c5"}, {"d", -2, "b3 c5 d-2"},
		{"d", 2, "b3 c5"}, {"c", 1, "b3 c6"}, {"b", -3, "c6"}, {"c", -6, ""},
	} {
		lots = applyCanonicalInvestmentLot(lots, lot(step.key, step.quantity))
		got := []string{}
		for _, row := range lots {
			got = append(got, fmt.Sprintf("%s%g", row.canonicalCostKey, row.Quantity))
			if *row.CostValue != row.Quantity*unit {
				t.Fatalf("cost of %s is %g for %g", row.canonicalCostKey, *row.CostValue, row.Quantity)
			}
		}
		if strings.Join(got, " ") != step.want {
			t.Fatalf("after %s%+g: %v, want %s", step.key, step.quantity, got, step.want)
		}
	}
}

func TestEncodedTransactionPageMatchesPlainEncoding(t *testing.T) {
	for _, rows := range [][]Transaction{{}, {{Payee: `"transactions":[] <&>`}}, {{Payee: "a"}, {Payee: "b"}}} {
		page := localTransactionPage{Revision: "r:1", Transactions: rows, AvailableTags: []string{"trip"}, NextCursor: "n", SensitiveUnlocked: true}
		want, _ := json.Marshal(page)
		list, _ := json.Marshal(rows)
		page.Transactions = []Transaction{}
		got, err := encodeLocalTransactionPage(page, list[1:len(list)-1])
		if err != nil || string(got) != string(want) {
			t.Fatalf("got %s (%v), want %s", got, err, want)
		}
	}
}

func TestSearchPrefilterFindsEveryFieldAndKeepsWhatItCannotFold(t *testing.T) {
	cfg, snapshot := pageFixture(4)
	rows := snapshot.Transactions
	rows[0].Payee, rows[0].Tags = "瑞幸咖啡（Luckin）", []string{"trip-1"}
	rows[0].Postings = []Posting{{Account: "Expenses:Food", Amount: -1205, Currency: "CNY"}, {Account: "Assets:Cash", Amount: 5}}
	rows[0].Metadata = map[string]MetadataValue{"receipt": "Order-9", "count": 12.5, "paid": true, "none": nil}
	rows[1].Payee, rows[1].Tags = "Café", []string{"office"}
	rows[2].Metadata = map[string]MetadataValue{"nested": []any{"x"}}
	rows[3].Date = "2026-09-05"
	snapshot.transactionsAsc, snapshot.transactionsDesc = sortedTransactionIndices(rows)
	search := func(filter string) (string, localTransactionPage) {
		page := readCandidatePage(t, cfg, snapshot, map[string]string{"dialect": localNativeSearchCandidatesDialect, "prefilter": filter})
		lines := []string{}
		for _, row := range page.Transactions {
			lines = append(lines, fmt.Sprint(row.Source.Line))
		}
		return strings.Join(lines, " "), page
	}
	word := func(text string, accounts ...string) string {
		raw, _ := json.Marshal(map[string]any{"words": []any{map[string]any{"text": text, "accounts": accounts}}})
		return string(raw)
	}
	// Rows 2 and 3 hold text and metadata that Go cannot judge, so they always pass.
	for _, test := range []struct{ filter, want string }{
		{word("咖啡"), "1 2 3"}, {word("(LUCKIN)"), "1 2 3"}, {word("ｌｕｃｋｉｎ"), "1 2 3"},
		{word("#trip"), "1 2 3"}, {word("-12.05"), "1 2 3"}, {word("0.05"), "1 2 3"}, {word("cny"), "1 2 3"},
		{word("ORDER-9"), "1 2 3"}, {word("receipt"), "1 2 3"}, {word("true"), "1 2 3"}, {word("12.5"), "1 2 3"},
		{word("expenses:food"), "1 2 3"}, {word("absent"), "2 3"}, {word("absent", "Assets:Cash"), "1 2 3"},
		{word("row-000003"), "4 2 3"}, {word("main.bean"), "4 1 2 3"}, {word("fixture"), "2 3"},
		{word("é"), "4 1 2 3"}, {`{}`, "4 1 2 3"}, {`{"noRows":true}`, ""},
		{`{"start":"2026-09-02"}`, "4"}, {`{"end":"2026-09-01"}`, "1 2 3"},
		{`{"tag":"trip-1"}`, "1"}, {`{"account":"Assets:Cash"}`, "1"},
	} {
		got, page := search(test.filter)
		if got != test.want {
			t.Errorf("%s: rows %q, want %q", test.filter, got, test.want)
		}
		if strings.Join(page.AvailableTags, " ") != "office trip-1" {
			t.Errorf("%s: tags %v", test.filter, page.AvailableTags)
		}
	}
}

func TestSearchPrefilterPagesAndRejectsMisuse(t *testing.T) {
	cfg, snapshot := pageFixture(1200)
	for i := range snapshot.Transactions {
		if i%2 == 0 {
			snapshot.Transactions[i].Narration = "Needle"
		}
	}
	query := map[string]string{"dialect": localNativeSearchCandidatesDialect, "prefilter": `{"words":[{"text":"needle"}]}`, "limit": "250"}
	total := 0
	for pages := 0; ; pages++ {
		page := readCandidatePage(t, cfg, snapshot, query)
		for _, row := range page.Transactions {
			if row.Narration != "Needle" {
				t.Fatal("row outside the prefilter")
			}
		}
		total += len(page.Transactions)
		if page.NextCursor == "" {
			if pages != 2 {
				t.Fatalf("%d pages", pages+1)
			}
			break
		}
		query["cursor"] = page.NextCursor
	}
	if total != 600 {
		t.Fatalf("%d rows", total)
	}
	query["prefilter"] = `{}`
	if status, _, err := localTransactionPageResponse(cfg, snapshot, query); status != 409 || err == nil {
		t.Fatal("cursor accepted for another prefilter", status)
	}
	delete(query, "cursor")
	query["prefilter"] = `[`
	if status, _, err := localTransactionPageResponse(cfg, snapshot, query); status != 400 || err == nil {
		t.Fatal("malformed prefilter accepted", status)
	}
	query["prefilter"] = `{}`
	query["dialect"] = localNativePendingCandidatesDialect
	if status, _, err := localTransactionPageResponse(cfg, snapshot, query); status != 400 || err == nil || !strings.Contains(err.Error(), "prefilter") {
		t.Fatal("prefilter accepted on another dialect", status, err)
	}
	query["dialect"], query["prefilter"] = localNativeCandidatesDialect, `{"words":[{"text":"needle"}]}`
	if page := readCandidatePage(t, cfg, snapshot, query); len(page.Transactions) != 250 || page.Transactions[0].Narration != "Needle" {
		t.Fatal("the list page ignored its prefilter")
	}
}
