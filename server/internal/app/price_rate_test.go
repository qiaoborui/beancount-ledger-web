package app

import "testing"

func TestValuationUsesExactPriceDecimal(t *testing.T) {
	price := func(currency, number, quote string) Price {
		value := BeanAmount{Number: number, Currency: quote}
		return Price{Date: "2026-12-01", Currency: currency, Amount: value.Cents(), AmountValue: value, QuoteCurrency: quote}
	}
	index := NewPriceIndex([]Price{
		price("JPY", "0.0478", "CNY"), price("HKD", "0.9049", "CNY"),
		price("IDR", "0.00045", "CNY"), price("USD", "7.0449", "CNY"),
		// Rows from the Postgres read model carry cents only.
		{Date: "2026-12-01", Currency: "EUR", Amount: 821, QuoteCurrency: "CNY"},
	})
	for _, test := range []struct {
		amount   int
		from, to string
		want     int
	}{
		{1_000_000, "JPY", "CNY", 47_800},
		{1_000_000, "HKD", "CNY", 904_900},
		{1_000_000, "IDR", "CNY", 450},
		{-1_000_000, "USD", "CNY", -7_044_900},
		{47_800, "CNY", "JPY", 1_000_000},
		{450, "CNY", "IDR", 1_000_000},
		{1_000_000, "HKD", "USD", 128_447},
		{10_000, "EUR", "CNY", 82_100},
		{9_000_000_000_000_000, "HKD", "CNY", 8_144_100_000_000_000},
	} {
		got, ok := index.Valuation(test.amount, test.from, test.to, "")
		if !ok || got != test.want {
			t.Errorf("%d %s in %s = %d, %v; want %d", test.amount, test.from, test.to, got, ok, test.want)
		}
	}
}

func TestParsePriceRate(t *testing.T) {
	for number, want := range map[string]priceRate{
		"7.0500": {705, 100}, "-0.0478": {-478, 10_000}, "12": {12, 1}, ".5": {5, 10}, "0.000": {0, 1},
		"0.1234567890123456789": {123_456_789_012_345_678, 1_000_000_000_000_000_000},
	} {
		if got, ok := parsePriceRate(number); !ok || got != want {
			t.Errorf("parsePriceRate(%q) = %v, %v; want %v", number, got, ok, want)
		}
	}
	for _, number := range []string{"", ".", "1234567890123456789"} {
		if got, ok := parsePriceRate(number); ok {
			t.Errorf("parsePriceRate(%q) = %v, want refused", number, got)
		}
	}
}

func TestLaterPriceOfTheSameDayWins(t *testing.T) {
	var prices []Price
	for amount := 1; amount <= 40; amount++ {
		prices = append(prices, Price{Date: "2026-12-01", Currency: "USD", Amount: amount * 100, QuoteCurrency: "CNY"})
	}
	if got, _ := NewPriceIndex(prices).Valuation(100, "USD", "CNY", ""); got != 4000 {
		t.Fatalf("valuation = %d, want the last price, 4000", got)
	}
}
