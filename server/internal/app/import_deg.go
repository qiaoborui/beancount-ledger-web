package app

import (
	"context"
	"fmt"
	"math"
	"sort"

	deganalyser "github.com/deb-sig/double-entry-generator/v2/pkg/analyser"
	"github.com/deb-sig/double-entry-generator/v2/pkg/consts"
	"github.com/deb-sig/double-entry-generator/v2/pkg/ir"
	degprovider "github.com/deb-sig/double-entry-generator/v2/pkg/provider"
)

// double-entry-generator reads the bills it knows and matches the ledger's
// YAML rules. Its compiler is not used: entries are written like every other
// importer's.

func degImportEngine() importEngine {
	return statementImportEngine{id: "deg-module", parse: parseDEGStatement, book: bookDEGStatement}
}

func (input importEngineInput) degProviderID() string {
	return valueOr(input.Config.DEGProviderID, input.ProviderID)
}

func parseDEGStatement(input importEngineInput) (importStatement, error) {
	provider, err := degprovider.New(input.degProviderID())
	if err != nil {
		return importStatement{}, err
	}
	keepUnknownWechatRows(provider)
	bill, err := provider.Translate(input.InputFile)
	if err != nil {
		return importStatement{}, err
	}
	orders := bill.Orders
	if input.ProviderID == "cmb-checking" {
		if err := readCmbCheckingCurrencies(input.InputFile, orders); err != nil {
			return importStatement{}, err
		}
	}
	sort.SliceStable(orders, func(i, j int) bool { return orders[i].PayTime.Before(orders[j].PayTime) })
	statement := importStatement{Rows: make([]statementRow, 0, len(orders)), Warnings: unknownWechatRowWarnings(provider)}
	for index := range orders {
		order := &orders[index]
		if order.OrderType != "" && order.OrderType != ir.OrderTypeNormal {
			return importStatement{}, fmt.Errorf("暂不支持导入证券或加密货币交易（第 %d 笔）", index+1)
		}
		row := degStatementRow(index+1, order)
		classifyDEGRow(input.ProviderID, order, &row)
		statement.Rows = append(statement.Rows, row)
	}
	if input.ProviderID == "cmb-checking" {
		markExchangeRows(statement.Rows)
	}
	return statement, nil
}

func degStatementRow(line int, order *ir.Order) statementRow {
	row := statementRow{
		Line:         line,
		Date:         order.PayTime.Format("2006-01-02"),
		Amount:       degCents(order.Money),
		Currency:     order.Currency,
		Counterparty: order.Peer,
		Description:  order.Item,
		Instrument:   order.Method,
		Kind:         statementRowUnknown,
		Fee:          degCents(order.Commission),
		CategoryHint: order.Category,
		source:       order,
	}
	if order.OrderID != nil {
		row.OrderID = *order.OrderID
	}
	keys := make([]string, 0, len(order.Metadata))
	for key := range order.Metadata {
		keys = append(keys, key)
	}
	sort.Strings(keys)
	for _, key := range keys {
		row.Metadata = append(row.Metadata, bookedMetadata{Key: key, Value: order.Metadata[key]})
	}
	switch order.Type {
	case ir.TypeRecv:
		row.Kind = statementRowIncome
	case ir.TypeSend:
		row.Kind = statementRowExpense
	}
	if row.Kind != statementRowIncome {
		row.Amount = -row.Amount
	}
	return row
}

// degCents converts the float DEG keeps an amount in.
func degCents(amount float64) int {
	return int(math.Round(amount * 100))
}

// bookDEGStatement lets DEG's own analyser match the YAML rules, so a
// configuration written for it keeps its meaning.
func bookDEGStatement(ctx context.Context, s *Server, input importEngineInput, statement importStatement) (importBooking, error) {
	config, err := loadDEGModuleConfig(ctx, s, input.Config)
	if err != nil {
		return importBooking{}, err
	}
	if err := validateDEGRules(config); err != nil {
		return importBooking{}, fmt.Errorf("%s 里的规则有误：%w", input.Config.Config, err)
	}
	keepCashAccountWithoutRules(config)
	var booking importBooking
	if warning := fillCommissionAccount(config, statement.Rows); warning != "" {
		booking.Warnings = append(booking.Warnings, warning)
	}
	providerID := input.degProviderID()
	analyser, err := deganalyser.New(providerID)
	if err != nil {
		return importBooking{}, err
	}
	for _, row := range statement.Rows {
		order, ok := row.source.(*ir.Order)
		if !ok {
			return importBooking{}, fmt.Errorf("第 %d 笔交易不是由 DEG 读出的", row.Line)
		}
		ignore, minus, plus, extra, tags := analyser.GetAccountsAndTags(order, config, providerID, consts.CompilerBeanCount)
		if ignore {
			booking.skip(row, fmt.Sprintf("配置忽略：%s %s %.2f %s（%s）", row.Date, row.Counterparty, order.Money, row.Currency, row.Description))
			continue
		}
		entry := bookedEntry{Lines: []int{row.Line}, Date: row.Date, Payee: row.Counterparty, Narration: row.Description, Tags: tags, Metadata: row.Metadata}
		currency := valueOr(row.Currency, config.DefaultCurrency)
		amount := degCents(order.Money)
		entry.post(plus, amount, currency)
		entry.post(minus, -amount, currency)
		// A configured fee account is written even for a zero fee, as in the
		// entries already in ledgers.
		if fee := extra[ir.CommissionAccount]; fee != "" {
			entry.post(fee, row.Fee, currency)
			entry.post(minus, -row.Fee, currency)
		}
		booking.Entries = append(booking.Entries, entry)
	}
	return booking, nil
}
