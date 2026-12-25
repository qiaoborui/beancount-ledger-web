package app

import (
	"strings"
	"testing"
)

func portfolioFixture(t *testing.T, currency, today, text string) Portfolio {
	t.Helper()
	lines := []BeanLine{}
	for index, line := range strings.Split(text, "\n") {
		lines = append(lines, BeanLine{File: "main.bean", Line: index + 1, Text: line})
	}
	entries := ParseBeanLines(lines).Entries
	return BuildPortfolio(&LedgerSnapshot{BeanEntries: entries, Accounts: AccountsFromBeanEntries(entries),
		Prices: PricesFromBeanEntries(entries)}, currency, today)
}

const portfolioLedger = `2026-01-01 commodity FUND
  name: "World Fund"
2026-01-01 commodity LOCAL
2026-01-01 open Assets:Broker:FUND FUND
2026-01-01 open Assets:Other:FUND FUND
2026-01-01 open Assets:Broker:LOCAL LOCAL
2026-01-01 open Assets:Cash
2026-01-01 price USD 7.20 CNY
2026-01-01 price FUND 100 USD
2026-01-05 * "buy"
  Assets:Broker:FUND 10 FUND {100 USD}
  Assets:Cash -1000 USD
2026-01-06 * "buy"
  Assets:Broker:LOCAL 100 LOCAL {2 CNY}
  Assets:Cash -200 CNY
2026-03-01 price USD 7.00 CNY
2026-03-01 price FUND 110 USD
2026-03-01 price LOCAL 3 CNY
2026-03-02 * "buy"
  Assets:Other:FUND 5 FUND {110 USD}
  Assets:Cash -550 USD
2026-06-01 price USD 6.90 CNY
2026-06-01 price FUND 120 USD`

func wantCents(t *testing.T, name string, got *int, want int) {
	t.Helper()
	if got == nil || *got != want {
		if got == nil {
			t.Fatalf("%s = nil, want %d", name, want)
		}
		t.Fatalf("%s = %d, want %d", name, *got, want)
	}
}

func TestPortfolioSplitsPriceAndExchangeRateGains(t *testing.T) {
	p := portfolioFixture(t, "CNY", "2026-06-10", portfolioLedger)
	if len(p.Holdings) != 2 || p.Holdings[0].Commodity != "FUND" || p.Holdings[0].Name != "World Fund" {
		t.Fatalf("holdings = %#v", p.Holdings)
	}
	fund := p.Holdings[0]
	// 15 at 120 USD; bought for 1000 USD at 7.20 and 550 USD at 7.00.
	wantCents(t, "native value", fund.NativeValue, 180000)
	wantCents(t, "native cost", fund.NativeCost, 155000)
	wantCents(t, "value", fund.Value, 1242000)
	wantCents(t, "cost", fund.Cost, 1105000)
	wantCents(t, "gain", fund.Gain, 137000)
	wantCents(t, "price gain", fund.PriceGain, 172500)
	wantCents(t, "fx gain", fund.FXGain, -35500)
	if len(fund.Positions) != 2 || len(fund.Lots) != 2 || fund.Lots[0].Date != "2026-03-02" {
		t.Fatalf("positions/lots = %#v %#v", fund.Positions, fund.Lots)
	}
	if p.Totals.Value != 1272000 || p.Totals.Cost != 1125000 || p.PricedAt != "2026-06-01" {
		t.Fatalf("totals = %#v pricedAt=%s", p.Totals, p.PricedAt)
	}
	wantCents(t, "total gain", p.Totals.Gain, 147000)
	wantCents(t, "total fx", p.Totals.FXGain, -35500)
	if strings.Join(p.Currencies, ",") != "CNY,USD" || len(p.Rates) != 1 || p.Rates[0].Rate != 6.9 || p.Rates[0].Date != "2026-06-01" {
		t.Fatalf("currencies = %v rates = %#v", p.Currencies, p.Rates)
	}
}

func TestPortfolioInTheHoldingsOwnCurrencyHasNoExchangeRateGain(t *testing.T) {
	p := portfolioFixture(t, "USD", "2026-06-10", portfolioLedger)
	fund := p.Holdings[0]
	wantCents(t, "value", fund.Value, 180000)
	wantCents(t, "gain", fund.Gain, 25000)
	wantCents(t, "fx gain", fund.FXGain, 0)
	// 300 CNY at 6.90, bought for 200 CNY at 7.20.
	wantCents(t, "local value", p.Holdings[1].Value, 4348)
	wantCents(t, "local cost", p.Holdings[1].Cost, 2778)
}

func TestPortfolioHistoryEndsOnTheTotals(t *testing.T) {
	p := portfolioFixture(t, "CNY", "2026-06-10", portfolioLedger)
	last := p.History[len(p.History)-1]
	if last.Date != "2026-06-10" || last.Value != p.Totals.Value || last.Gain != *p.Totals.Gain {
		t.Fatalf("last point = %#v totals = %#v", last, p.Totals)
	}
	// Before LOCAL has a price it stands at its cost, not at nothing.
	first := p.History[0]
	if first.Date < "2026-01-05" || first.Date > "2026-01-14" {
		t.Fatalf("first point = %#v", first)
	}
	for _, point := range p.History {
		if point.Date > "2026-01-06" && point.Date < "2026-03-01" && (point.Value != 740000 || point.Gain != 0) {
			t.Fatalf("early point = %#v, want 7400 with no gain", point)
		}
	}
}

func TestPortfolioIgnoresWhatHappensAfterToday(t *testing.T) {
	p := portfolioFixture(t, "CNY", "2026-02-01", portfolioLedger)
	wantCents(t, "value", p.Holdings[0].Value, 720000)
	if len(p.Holdings[0].Lots) != 1 || len(p.Rates) != 1 || p.Rates[0].Rate != 7.2 {
		t.Fatalf("holding = %#v rates = %#v", p.Holdings[0], p.Rates)
	}
	if p.Holdings[1].Missing != "price" || p.Totals.Unvalued != 1 {
		t.Fatalf("LOCAL has no price yet: %#v %#v", p.Holdings[1], p.Totals)
	}
}

func TestPortfolioNamesWhatItCannotValue(t *testing.T) {
	p := portfolioFixture(t, "CNY", "2026-06-10", portfolioLedger+`
2026-01-01 commodity NIKKEI
2026-01-01 open Assets:Broker:NIKKEI NIKKEI
2026-02-01 * "buy"
  Assets:Broker:NIKKEI 10 NIKKEI {2500 JPY}
  Assets:Cash -25000 JPY
2026-05-01 price NIKKEI 3000 JPY`)
	nikkei := p.Holdings[len(p.Holdings)-1]
	if nikkei.Commodity != "NIKKEI" || nikkei.Missing != "rate" || nikkei.Value != nil || nikkei.Gain != nil {
		t.Fatalf("nikkei = %#v", nikkei)
	}
	wantCents(t, "native value", nikkei.NativeValue, 3000000)
	wantCents(t, "native cost", nikkei.NativeCost, 2500000)
	if p.Totals.Value != 1272000 || p.Totals.Unvalued != 1 || p.History[len(p.History)-1].Value != p.Totals.Value {
		t.Fatalf("totals = %#v", p.Totals)
	}
	if strings.Join(p.Currencies, ",") != "CNY,JPY,USD" || len(p.Rates) != 1 {
		t.Fatalf("currencies = %v rates = %#v", p.Currencies, p.Rates)
	}
}

func TestPortfolioWithoutAPurchaseDayRateDoesNotSplitTheGain(t *testing.T) {
	p := portfolioFixture(t, "CNY", "2026-06-10", `2026-01-01 commodity FUND
2026-01-01 open Assets:Broker:FUND FUND
2026-01-01 open Assets:Cash
2026-01-05 * "buy"
  Assets:Broker:FUND 10 FUND {100 USD}
  Assets:Cash -1000 USD
2026-06-01 price USD 7 CNY
2026-06-01 price FUND 120 USD`)
	wantCents(t, "gain", p.Holdings[0].Gain, 140000)
	if p.Holdings[0].FXGain != nil || p.Totals.PriceGain != nil {
		t.Fatalf("split without a purchase-day rate: %#v", p.Holdings[0])
	}
	if first := p.History[0]; first.Date < "2026-06-01" {
		t.Fatalf("history starts before the rate is known: %#v", first)
	}
}

func TestPortfolioClosedHoldingsKeepTheirRealizedGain(t *testing.T) {
	p := portfolioFixture(t, "CNY", "2026-06-10", portfolioLedger+`
2026-06-02 * "sell"
  Assets:Broker:LOCAL -100 LOCAL {2 CNY} @ 3.5 CNY
  Assets:Cash 350 CNY
  Income:Gains`)
	if len(p.Holdings) != 1 || len(p.Closed) != 1 {
		t.Fatalf("holdings = %#v closed = %#v", p.Holdings, p.Closed)
	}
	closed := p.Closed[0]
	wantCents(t, "realized", closed.Realized, 15000)
	wantCents(t, "total realized", p.Totals.Realized, 15000)
	if closed.ClosedAt != "2026-06-02" || p.Totals.Value != 1242000 {
		t.Fatalf("closed = %#v totals = %#v", closed, p.Totals)
	}
}

func TestPortfolioDatesAreMonthlyThenWeekly(t *testing.T) {
	dates := portfolioDates("2024-03-10", "2026-06-10")
	if dates[0] != "2024-03-10" || dates[1] != "2024-03-31" || dates[2] != "2024-04-30" || dates[len(dates)-1] != "2026-06-10" {
		t.Fatalf("dates = %v", dates)
	}
	for i := 1; i < len(dates); i++ {
		if dates[i] <= dates[i-1] {
			t.Fatalf("dates not increasing at %d: %v", i, dates[i-1:i+1])
		}
	}
	if len(portfolioDates("2026-07-01", "2026-06-10")) != 0 {
		t.Fatal("a start after today has no dates")
	}
}
