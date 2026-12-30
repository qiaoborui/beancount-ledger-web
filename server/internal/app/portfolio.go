package app

import (
	"math"
	"sort"
	"strings"
	"time"
)

// Portfolio is what the ledger holds, valued in one currency the reader picks.
// Money is in hundredths of its currency. Every rate and price comes from the
// ledger's own price directives, on or before the day it is applied to.
//
// Cost is converted at the rate of the day a lot was bought and value at
// today's, so a gain in the chosen currency splits into what the price did and
// what the exchange rate did.
type Portfolio struct {
	Currency string `json:"currency"`
	// Currencies the holdings can be shown in: those they are priced in, plus
	// the chosen one.
	Currencies []string `json:"currencies"`
	// PricedAt is the newest price date among the open holdings.
	PricedAt string           `json:"pricedAt,omitempty"`
	Rates    []PortfolioRate  `json:"rates"`
	Totals   PortfolioTotals  `json:"totals"`
	Holdings []PortfolioAsset `json:"holdings"`
	Closed   []PortfolioAsset `json:"closed"`
	History  []PortfolioPoint `json:"history"`
}

// PortfolioRate is how much of the chosen currency one Currency buys.
type PortfolioRate struct {
	Currency string  `json:"currency"`
	Rate     float64 `json:"rate"`
	Date     string  `json:"date,omitempty"`
}

// PortfolioTotals adds up the holdings that can be valued.
type PortfolioTotals struct {
	Value int `json:"value"`
	// Cost and Gain leave out holdings whose cost is unknown (CostMissing).
	Cost int  `json:"cost"`
	Gain *int `json:"gain,omitempty"`
	// PriceGain and FXGain are absent when any purchase-day rate is unknown.
	PriceGain *int `json:"priceGain,omitempty"`
	FXGain    *int `json:"fxGain,omitempty"`
	Realized  *int `json:"realized,omitempty"`
	// Unvalued counts the holdings left out of Value.
	Unvalued    int `json:"unvalued"`
	CostMissing int `json:"costMissing"`
}

// PortfolioFigures is one holding, account position or lot, in its own price
// currency (Native…) and in the chosen one.
type PortfolioFigures struct {
	Quantity    float64 `json:"quantity"`
	NativeValue *int    `json:"nativeValue,omitempty"`
	NativeCost  *int    `json:"nativeCost,omitempty"`
	Value       *int    `json:"value,omitempty"`
	Cost        *int    `json:"cost,omitempty"`
	Gain        *int    `json:"gain,omitempty"`
	PriceGain   *int    `json:"priceGain,omitempty"`
	FXGain      *int    `json:"fxGain,omitempty"`
}

type PortfolioAsset struct {
	PortfolioFigures
	Commodity string          `json:"commodity"`
	Name      string          `json:"name"`
	Price     *CommodityPrice `json:"price,omitempty"`
	// Missing says why Value is absent: "price" or "rate".
	Missing      string              `json:"missing,omitempty"`
	Realized     *int                `json:"realized,omitempty"`
	ClosedAt     string              `json:"closedAt,omitempty"`
	Positions    []PortfolioPosition `json:"positions"`
	Lots         []PortfolioLot      `json:"lots"`
	PriceHistory []PortfolioPrice    `json:"priceHistory"`
}

type PortfolioPosition struct {
	PortfolioFigures
	Account string `json:"account"`
	Label   string `json:"label"`
}

type PortfolioLot struct {
	PortfolioFigures
	Date         string   `json:"date"`
	Account      string   `json:"account"`
	Label        string   `json:"label"`
	UnitCost     *float64 `json:"unitCost,omitempty"`
	CostCurrency string   `json:"costCurrency,omitempty"`
}

type PortfolioPrice struct {
	Date   string  `json:"date"`
	Amount float64 `json:"amount"`
}

// PortfolioPoint is the portfolio at the end of a day. Value minus Gain is what
// was put in; a lot of unknown cost counts there at its value.
type PortfolioPoint struct {
	Date  string `json:"date"`
	Value int    `json:"value"`
	Gain  int    `json:"gain"`
}

const (
	portfolioPriceHistoryLimit = 160
	portfolioWeeklyDays        = 371
)

type portfolioRateKey struct{ currency, date string }

type portfolioRateValue struct {
	rate float64
	ok   bool
}

type portfolioBuilder struct {
	currency    string
	today       string
	index       investmentPriceIndex
	prices      map[string][]CommodityPrice
	rates       map[portfolioRateKey]portfolioRateValue
	securities  map[string]bool
	accounts    map[string]Account
	commodities map[string]Commodity
}

// BuildPortfolio values the snapshot's holdings in currency (the ledger's
// operating currency when empty) as of today, a YYYY-MM-DD date.
func BuildPortfolio(snapshot *LedgerSnapshot, currency, today string) Portfolio {
	if snapshot == nil {
		return Portfolio{Currency: normalizeValuationCurrency(currency)}
	}
	if strings.TrimSpace(currency) == "" {
		currency = snapshot.OptionsMap["operating_currency"]
	}
	b := newPortfolioBuilder(snapshot, normalizeValuationCurrency(currency), today)
	entries := b.securityEntries(snapshot)

	activity := investmentActivity{Lots: map[string][]InvestmentLot{}, Realized: map[string][]InvestmentRealizedTrade{}}
	history := []PortfolioPoint{}
	next := 0
	advance := func(date string) {
		for next < len(entries) && entries[next].Date <= date {
			activity.apply(entries[next], b.securities, b.accounts, b.commodities, b.index)
			next++
		}
	}
	unvalued := b.unvaluedCommodities(entries)
	if len(entries) > 0 {
		for _, date := range portfolioDates(entries[0].Date, today) {
			advance(date)
			if point, ok := b.point(activity, date, unvalued); ok {
				history = append(history, point)
			}
		}
	}
	advance(today)

	portfolio := Portfolio{Currency: b.currency, History: history}
	portfolio.Holdings, portfolio.Closed = b.assets(activity)
	b.summarize(&portfolio)
	return portfolio
}

func newPortfolioBuilder(snapshot *LedgerSnapshot, currency, today string) *portfolioBuilder {
	b := &portfolioBuilder{currency: currency, today: today, index: newInvestmentPriceIndex(snapshot.Prices),
		prices: map[string][]CommodityPrice{}, rates: map[portfolioRateKey]portfolioRateValue{},
		securities: map[string]bool{}, accounts: map[string]Account{}, commodities: map[string]Commodity{}}
	security := func(symbol string) {
		if symbol != "" && !fiatCommodities[symbol] {
			b.securities[symbol] = true
		}
	}
	for _, commodity := range parseCommodityDetails(snapshot.BeanEntries) {
		b.commodities[commodity.Symbol] = commodity
		security(commodity.Symbol)
	}
	for _, commodity := range snapshot.Commodities {
		security(commodity)
	}
	for _, account := range snapshot.Accounts {
		b.accounts[account.Account] = account
		security(account.Currency)
	}
	for _, price := range snapshot.Prices {
		security(price.Currency)
		if price.Date <= today {
			b.prices[price.Currency] = append(b.prices[price.Currency],
				CommodityPrice{Date: price.Date, Commodity: price.Currency, Amount: investmentPriceAmount(price), Currency: price.QuoteCurrency})
		}
	}
	for _, rows := range b.prices {
		sort.SliceStable(rows, func(i, j int) bool { return rows[i].Date < rows[j].Date })
	}
	return b
}

// securityEntries are the transactions up to today that move a holding, in
// date order. A snapshot without parsed entries (the Postgres read model) has
// quantities but no cost.
func (b *portfolioBuilder) securityEntries(snapshot *LedgerSnapshot) []BeanEntry {
	entries := []BeanEntry{}
	keep := func(entry BeanEntry) {
		if entry.Kind != "transaction" || entry.Date > b.today {
			return
		}
		for _, posting := range entry.Postings {
			if strings.HasPrefix(posting.Account, "Assets:") && b.securities[posting.Currency] {
				entries = append(entries, entry)
				return
			}
		}
	}
	if len(snapshot.BeanEntries) > 0 {
		for _, entry := range snapshot.BeanEntries {
			if entry, ok := snapshot.visibleEntry(entry); ok {
				keep(entry)
			}
		}
	} else {
		for _, txn := range snapshot.Transactions {
			entry := BeanEntry{Kind: "transaction", Date: txn.Date}
			for _, posting := range txn.Postings {
				entry.Postings = append(entry.Postings, parsedPosting{Posting: posting})
			}
			keep(entry)
		}
	}
	sort.SliceStable(entries, func(i, j int) bool { return entries[i].Date < entries[j].Date })
	return entries
}

// rate is how much of the chosen currency one unit of currency was worth on
// date, from the latest prices up to then.
func (b *portfolioBuilder) rate(currency, date string) (float64, bool) {
	return b.rateBetween(currency, b.currency, date)
}

func (b *portfolioBuilder) rateBetween(currency, target, date string) (float64, bool) {
	if currency == target {
		return 1, true
	}
	key := portfolioRateKey{currency + "\x00" + target, date}
	if cached, ok := b.rates[key]; ok {
		return cached.rate, cached.ok
	}
	rate, ok := b.index.Valuation(1, currency, target, date)
	b.rates[key] = portfolioRateValue{rate, ok}
	return rate, ok
}

func (b *portfolioBuilder) price(commodity, date string) *CommodityPrice {
	rows := b.prices[commodity]
	i := sort.Search(len(rows), func(i int) bool { return rows[i].Date > date })
	if i == 0 {
		return nil
	}
	return &rows[i-1]
}

// unvaluedCommodities cannot be valued today. The chart leaves them out from
// the start, as the total does, instead of dropping by their value later on.
func (b *portfolioBuilder) unvaluedCommodities(entries []BeanEntry) map[string]bool {
	out := map[string]bool{}
	for _, entry := range entries {
		for _, posting := range entry.Postings {
			if commodity := posting.Currency; b.securities[commodity] && !out[commodity] {
				price := b.price(commodity, b.today)
				if price == nil {
					out[commodity] = true
				} else if _, ok := b.rate(price.Currency, b.today); !ok {
					out[commodity] = true
				}
			}
		}
	}
	return out
}

// amounts is a lot's money before rounding.
type portfolioAmounts struct {
	quantity              float64
	nativeValue, value    float64
	nativeCost, cost      float64
	priceGain             float64
	valued, costed, split bool
}

func portfolioLotDate(lot InvestmentLot) string {
	if lot.acquired != "" {
		return lot.acquired
	}
	return lot.Date
}

// lotAmounts values one lot at price on date. Without a purchase-day rate the
// cost is converted at that date's rate and the gain is not split.
func (b *portfolioBuilder) lotAmounts(lot InvestmentLot, price *CommodityPrice, date string) portfolioAmounts {
	out := portfolioAmounts{quantity: lot.Quantity}
	if price == nil {
		return out
	}
	out.nativeValue = lot.Quantity * price.Amount
	now, ok := b.rate(price.Currency, date)
	if ok {
		out.value, out.valued = out.nativeValue*now, true
	}
	if lot.CostValue == nil || lot.CostCurrency == "" {
		return out
	}
	bought := portfolioLotDate(lot)
	then, dated := b.rate(lot.CostCurrency, bought)
	toNative, nativeDated := b.rateBetween(lot.CostCurrency, price.Currency, bought)
	if !nativeDated {
		if toNative, ok = b.rateBetween(lot.CostCurrency, price.Currency, date); !ok {
			return out
		}
	}
	out.nativeCost = *lot.CostValue * toNative
	if !dated {
		if then, ok = b.rate(lot.CostCurrency, date); !ok {
			return out
		}
	}
	out.cost, out.costed = *lot.CostValue*then, out.valued
	out.priceGain = (out.nativeValue - out.nativeCost) * now
	out.split = out.costed && dated && nativeDated
	return out
}

// point is the portfolio at the end of date; false when a holding had neither
// a price nor a cost by then, or no exchange rate yet.
func (b *portfolioBuilder) point(activity investmentActivity, date string, skip map[string]bool) (PortfolioPoint, bool) {
	value, gain := 0.0, 0.0
	for key, lots := range activity.Lots {
		commodity := key[strings.IndexByte(key, 0)+1:]
		if skip[commodity] {
			continue
		}
		price := b.price(commodity, date)
		for _, lot := range lots {
			lotPrice := price
			if lotPrice == nil && lot.UnitCost != nil {
				lotPrice = &CommodityPrice{Amount: *lot.UnitCost, Currency: lot.CostCurrency}
			}
			amounts := b.lotAmounts(lot, lotPrice, date)
			if !amounts.valued {
				return PortfolioPoint{}, false
			}
			value += amounts.value
			if amounts.costed {
				gain += amounts.value - amounts.cost
			}
		}
	}
	return PortfolioPoint{Date: date, Value: portfolioCents(value), Gain: portfolioCents(gain)}, true
}

// portfolioDates are the days the chart samples: monthly up to a year ago,
// weekly since, and today.
func portfolioDates(first, today string) []string {
	start, err := time.Parse("2006-01-02", first)
	end, endErr := time.Parse("2006-01-02", today)
	if err != nil || endErr != nil || start.After(end) {
		return nil
	}
	weekly := end.AddDate(0, 0, -portfolioWeeklyDays)
	dates := []string{}
	if start.Before(weekly) {
		dates = append(dates, first)
		month := time.Date(start.Year(), start.Month(), 1, 0, 0, 0, 0, time.UTC)
		for {
			month = month.AddDate(0, 1, 0)
			last := month.AddDate(0, 0, -1)
			if !last.Before(weekly) {
				break
			}
			if last.After(start) {
				dates = append(dates, last.Format("2006-01-02"))
			}
		}
	}
	for day := weekly; day.Before(end); day = day.AddDate(0, 0, 7) {
		if !day.Before(start) {
			dates = append(dates, day.Format("2006-01-02"))
		}
	}
	return append(dates, today)
}

type portfolioSum struct {
	portfolioAmounts
	count, valuedCount, costedCount, splitCount int
}

func (sum *portfolioSum) add(a portfolioAmounts) {
	sum.count++
	sum.quantity += a.quantity
	sum.nativeValue += a.nativeValue
	sum.nativeCost += a.nativeCost
	if a.valued {
		sum.valuedCount++
		sum.value += a.value
	}
	if a.costed {
		sum.costedCount++
		sum.cost += a.cost
		sum.priceGain += a.priceGain
	}
	if a.split {
		sum.splitCount++
	}
}

// figures leaves out whatever some lot does not know, rather than print a cost
// or a gain that covers part of the holding.
func (sum portfolioSum) figures(priced, nativeCosted bool) PortfolioFigures {
	out := PortfolioFigures{Quantity: sum.quantity}
	if priced {
		out.NativeValue = portfolioCentsPointer(sum.nativeValue)
	}
	if nativeCosted {
		out.NativeCost = portfolioCentsPointer(sum.nativeCost)
	}
	if sum.count == 0 || sum.valuedCount != sum.count {
		return out
	}
	out.Value = portfolioCentsPointer(sum.value)
	if sum.costedCount != sum.count {
		return out
	}
	out.Cost = portfolioCentsPointer(sum.cost)
	gain := *out.Value - *out.Cost
	out.Gain = &gain
	if sum.splitCount == sum.count {
		// The parts add up to the printed gain to the cent.
		price := portfolioCents(sum.priceGain)
		fx := gain - price
		out.PriceGain, out.FXGain = &price, &fx
	}
	return out
}

func (b *portfolioBuilder) assets(activity investmentActivity) (held, closed []PortfolioAsset) {
	keys := map[string][]string{}
	seen := map[string]bool{}
	collect := func(key string) {
		if !seen[key] {
			seen[key] = true
			commodity := key[strings.IndexByte(key, 0)+1:]
			keys[commodity] = append(keys[commodity], key)
		}
	}
	for key := range activity.Lots {
		collect(key)
	}
	for key := range activity.Realized {
		collect(key)
	}
	held, closed = []PortfolioAsset{}, []PortfolioAsset{}
	for commodity, accounts := range keys {
		sort.Strings(accounts)
		asset := b.asset(commodity, accounts, activity)
		if len(asset.Lots) > 0 {
			held = append(held, asset)
		} else if asset.ClosedAt != "" {
			closed = append(closed, asset)
		}
	}
	sort.Slice(held, func(i, j int) bool {
		left, right := held[i].Value, held[j].Value
		if (left == nil) != (right == nil) {
			return left != nil
		}
		if left != nil && *left != *right {
			return *left > *right
		}
		return held[i].Commodity < held[j].Commodity
	})
	sort.Slice(closed, func(i, j int) bool {
		if closed[i].ClosedAt != closed[j].ClosedAt {
			return closed[i].ClosedAt > closed[j].ClosedAt
		}
		return closed[i].Commodity < closed[j].Commodity
	})
	return held, closed
}

func (b *portfolioBuilder) asset(commodity string, keys []string, activity investmentActivity) PortfolioAsset {
	price := b.price(commodity, b.today)
	asset := PortfolioAsset{Commodity: commodity, Name: commodityName(b.commodities, commodity), Price: price,
		Positions: []PortfolioPosition{}, Lots: []PortfolioLot{}, PriceHistory: b.priceHistory(commodity, price)}
	total := portfolioSum{}
	totalCosted := true
	realized, realizedCount := 0.0, 0
	for _, key := range keys {
		account := key[:strings.IndexByte(key, 0)]
		label := account
		if known := b.accounts[account]; known.Label != "" {
			label = known.Label
		}
		position := portfolioSum{}
		positionCosted := true
		for _, lot := range activity.Lots[key] {
			if roundedZero(lot.Quantity) {
				continue
			}
			amounts := b.lotAmounts(lot, price, b.today)
			costed := price != nil && lot.CostValue != nil && lot.CostCurrency != "" && b.convertible(lot, price)
			single := portfolioSum{}
			single.add(amounts)
			position.add(amounts)
			total.add(amounts)
			positionCosted = positionCosted && costed
			asset.Lots = append(asset.Lots, PortfolioLot{PortfolioFigures: single.figures(price != nil, costed),
				Date: portfolioLotDate(lot), Account: account, Label: label, UnitCost: lot.UnitCost, CostCurrency: lot.CostCurrency})
		}
		totalCosted = totalCosted && positionCosted
		if position.count > 0 && !roundedZero(position.quantity) {
			asset.Positions = append(asset.Positions, PortfolioPosition{PortfolioFigures: position.figures(price != nil, positionCosted), Account: account, Label: label})
		}
		for _, trade := range activity.Realized[key] {
			asset.ClosedAt = max(asset.ClosedAt, trade.Date)
			if trade.RealizedPnL == nil {
				continue
			}
			rate, ok := b.rate(trade.RealizedCurrency, trade.Date)
			if !ok {
				rate, ok = b.rate(trade.RealizedCurrency, b.today)
			}
			if ok {
				realized += *trade.RealizedPnL * rate
				realizedCount++
			}
		}
	}
	if roundedZero(total.quantity) {
		asset.Lots, asset.Positions = []PortfolioLot{}, []PortfolioPosition{}
	} else {
		asset.ClosedAt = ""
		asset.PortfolioFigures = total.figures(price != nil, totalCosted)
		if price == nil {
			asset.Missing = "price"
		} else if asset.Value == nil {
			asset.Missing = "rate"
		}
	}
	if realizedCount > 0 {
		asset.Realized = portfolioCentsPointer(realized)
	}
	sort.SliceStable(asset.Lots, func(i, j int) bool { return asset.Lots[i].Date > asset.Lots[j].Date })
	sort.SliceStable(asset.Positions, func(i, j int) bool { return asset.Positions[i].Quantity > asset.Positions[j].Quantity })
	return asset
}

// convertible reports whether the lot's cost can be stated in the price's
// currency.
func (b *portfolioBuilder) convertible(lot InvestmentLot, price *CommodityPrice) bool {
	if _, ok := b.rateBetween(lot.CostCurrency, price.Currency, portfolioLotDate(lot)); ok {
		return true
	}
	_, ok := b.rateBetween(lot.CostCurrency, price.Currency, b.today)
	return ok
}

// priceHistory is the commodity's prices in the currency it is priced in now,
// thinned evenly when there are many; the last one always stays.
func (b *portfolioBuilder) priceHistory(commodity string, price *CommodityPrice) []PortfolioPrice {
	out := []PortfolioPrice{}
	if price == nil {
		return out
	}
	for _, row := range b.prices[commodity] {
		if row.Currency != price.Currency {
			continue
		}
		if n := len(out); n > 0 && out[n-1].Date == row.Date {
			out[n-1].Amount = row.Amount
			continue
		}
		out = append(out, PortfolioPrice{Date: row.Date, Amount: row.Amount})
	}
	if len(out) <= portfolioPriceHistoryLimit {
		return out
	}
	thinned := make([]PortfolioPrice, portfolioPriceHistoryLimit)
	for i := range thinned {
		thinned[i] = out[i*(len(out)-1)/(portfolioPriceHistoryLimit-1)]
	}
	return thinned
}

func (b *portfolioBuilder) summarize(portfolio *Portfolio) {
	totals := &portfolio.Totals
	currencies := map[string]bool{b.currency: true}
	gain, priceGain, costed, split := 0, 0, 0, true
	for _, asset := range portfolio.Holdings {
		if asset.Price != nil {
			currencies[asset.Price.Currency] = true
			portfolio.PricedAt = max(portfolio.PricedAt, asset.Price.Date)
		}
		if asset.Value == nil {
			totals.Unvalued++
			continue
		}
		totals.Value += *asset.Value
		if asset.Gain == nil {
			totals.CostMissing++
			continue
		}
		costed++
		totals.Cost += *asset.Cost
		gain += *asset.Gain
		if asset.PriceGain == nil {
			split = false
		} else {
			priceGain += *asset.PriceGain
		}
	}
	if costed > 0 {
		totals.Gain = &gain
		if split {
			fx := gain - priceGain
			totals.PriceGain, totals.FXGain = &priceGain, &fx
		}
	}
	for _, assets := range [][]PortfolioAsset{portfolio.Holdings, portfolio.Closed} {
		for _, asset := range assets {
			if asset.Realized != nil {
				if totals.Realized == nil {
					totals.Realized = new(int)
				}
				*totals.Realized += *asset.Realized
			}
		}
	}
	portfolio.Currencies, portfolio.Rates = []string{}, []PortfolioRate{}
	for currency := range currencies {
		portfolio.Currencies = append(portfolio.Currencies, currency)
	}
	sort.Slice(portfolio.Currencies, func(i, j int) bool {
		left, right := portfolio.Currencies[i], portfolio.Currencies[j]
		if (left == b.currency) != (right == b.currency) {
			return left == b.currency
		}
		return left < right
	})
	for _, currency := range portfolio.Currencies[1:] {
		if rate, ok := b.rate(currency, b.today); ok {
			portfolio.Rates = append(portfolio.Rates, PortfolioRate{Currency: currency, Rate: rate, Date: b.rateDate(currency)})
		}
	}
}

// rateDate is the day of a direct quote either way; a rate worked out through a
// third currency has no single day.
func (b *portfolioBuilder) rateDate(currency string) string {
	if price, ok := b.index.latestPrice(currency, b.currency, b.today); ok {
		return price.Date
	}
	if price, ok := b.index.latestPrice(b.currency, currency, b.today); ok {
		return price.Date
	}
	return ""
}

func portfolioCents(value float64) int { return int(math.Round(value * 100)) }

func portfolioCentsPointer(value float64) *int {
	cents := portfolioCents(value)
	return &cents
}
