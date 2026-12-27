package app

import (
	"errors"
	"fmt"
	"reflect"
	"strings"
	"time"

	degconfig "github.com/deb-sig/double-entry-generator/v2/pkg/config"
	degprovider "github.com/deb-sig/double-entry-generator/v2/pkg/provider"
	"github.com/deb-sig/double-entry-generator/v2/pkg/provider/cmb"
	"github.com/deb-sig/double-entry-generator/v2/pkg/provider/hsbchk"
	"github.com/deb-sig/double-entry-generator/v2/pkg/provider/wechat"
	degutil "github.com/deb-sig/double-entry-generator/v2/pkg/util"
)

// DEG's analysers call log.Fatal on a configuration they cannot use. That
// exits the process, which inside the iOS app is the app itself, and recover
// cannot stop it. Everything they would exit on is checked or filled here
// before they run.

// validateDEGRules rejects the rule values the analysers exit on: a time or
// timestamp_range they cannot parse, and minPrice above maxPrice.
func validateDEGRules(config *degconfig.Config) error {
	root := reflect.ValueOf(config).Elem()
	for index := 0; index < root.NumField(); index++ {
		section := root.Field(index)
		if section.Kind() != reflect.Pointer || section.IsNil() || section.Elem().Kind() != reflect.Struct {
			continue
		}
		rules := section.Elem().FieldByName("Rules")
		if rules.Kind() != reflect.Slice {
			continue
		}
		for position := 0; position < rules.Len(); position++ {
			if err := validateDEGRule(rules.Index(position)); err != nil {
				return fmt.Errorf("第 %d 条规则：%w", position+1, err)
			}
		}
	}
	return nil
}

func validateDEGRule(rule reflect.Value) error {
	if value, ok := ruleValue[string](rule, "Time"); ok {
		if _, err := degutil.SplitFindTimeInterval(value, time.Time{}, true); err != nil {
			return fmt.Errorf("time %q 应为 HH:MM-HH:MM", value)
		}
	}
	if value, ok := ruleValue[string](rule, "TimestampRange"); ok {
		if _, err := degutil.SplitFindTimeStampInterval(value, time.Time{}, true); err != nil {
			return fmt.Errorf("timestamp_range %q 应为 起始秒-结束秒", value)
		}
	}
	low, hasLow := ruleValue[float64](rule, "MinPrice")
	high, hasHigh := ruleValue[float64](rule, "MaxPrice")
	if hasLow && hasHigh && low > high {
		return errors.New("minPrice 大于 maxPrice")
	}
	return nil
}

// ruleValue reads an optional field that only some providers' rules have.
func ruleValue[T any](rule reflect.Value, name string) (T, bool) {
	var zero T
	field := rule.FieldByName(name)
	if !field.IsValid() {
		return zero, false
	}
	value, ok := field.Interface().(*T)
	if !ok || value == nil {
		return zero, false
	}
	return *value, true
}

// fillCommissionAccount gives a bill with service fees an account to book
// them to when the configuration names none, and says so.
func fillCommissionAccount(config *degconfig.Config, rows []statementRow) string {
	if config.DefaultCommissionAccount != "" {
		return ""
	}
	count := 0
	for _, row := range rows {
		if row.Fee != 0 {
			count++
		}
	}
	if count == 0 {
		return ""
	}
	account := config.DefaultPlusAccount
	if !strings.HasPrefix(account, "Expenses:") {
		account = "Expenses:Other"
	}
	config.DefaultCommissionAccount = account
	return fmt.Sprintf("有 %d 笔交易带手续费，手续费先记到 %s，请核对。", count, account)
}

// keepUnknownWechatRows lets one transaction type DEG does not know through
// instead of failing the whole bill; unknownWechatRowWarnings names it.
func keepUnknownWechatRows(provider degprovider.Interface) {
	if bill, ok := provider.(*wechat.Wechat); ok {
		bill.IgnoreInvalidTxTypes = true
	}
}

func unknownWechatRowWarnings(provider degprovider.Interface) []string {
	bill, ok := provider.(*wechat.Wechat)
	if !ok {
		return nil
	}
	var warnings []string
	for _, order := range bill.Orders {
		if order.TxType == wechat.TxTypeUnknown {
			warnings = append(warnings, fmt.Sprintf("交易类型“%s”没见过，已按账单的收支方向导入，请核对：%s %s %.2f",
				order.TxTypeOriginal, order.PayTime.Format("2006-01-02"), order.Peer, order.Money))
		}
	}
	return warnings
}

// keepCashAccountWithoutRules adds a rule that matches nothing: without any,
// these two analysers ignore defaultCashAccount and book the card's own side
// to a default category.
func keepCashAccountWithoutRules(config *degconfig.Config) {
	if config.DefaultCashAccount == "" {
		return
	}
	nothing := "\x00"
	if config.Cmb == nil || len(config.Cmb.Rules) == 0 {
		config.Cmb = &cmb.Config{Rules: []cmb.Rule{{Peer: &nothing, FullMatch: true}}}
	}
	if config.HsbcHK == nil || len(config.HsbcHK.Rules) == 0 {
		config.HsbcHK = &hsbchk.Config{Rules: []hsbchk.Rule{{Peer: &nothing, FullMatch: true}}}
	}
}
