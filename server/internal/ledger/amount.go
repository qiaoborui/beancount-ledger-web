package ledger

import (
	"math"
	"math/big"
	"strconv"
	"strings"
)

type BeanAmount struct {
	Number   string
	Currency string
}

func (amount BeanAmount) String() string {
	if amount.Currency == "" {
		return amount.Number
	}
	return strings.TrimSpace(amount.Number + " " + amount.Currency)
}

func (amount BeanAmount) Cents() int {
	if amount.Number == "" {
		return 0
	}
	if cents, ok := plainCents(amount.Number); ok {
		return cents
	}
	rat, ok := new(big.Rat).SetString(amount.Number)
	if !ok {
		return parseCents(amount.Number)
	}
	rat.Mul(rat, big.NewRat(100, 1))
	value, _ := rat.Float64()
	return int(math.Round(value))
}

// plainCents reads a plain decimal such as "-12.345" without big numbers; a
// ledger model converts hundreds of thousands of them. It leaves anything else,
// and more digits than fit exactly, to big.Rat.
func plainCents(number string) (int, bool) {
	digits := number
	if digits[0] == '-' || digits[0] == '+' {
		digits = digits[1:]
	}
	if len(digits) == 0 || len(digits) > 16 {
		return 0, false
	}
	var value int64
	seen, decimals := 0, -1
	for i := 0; i < len(digits); i++ {
		switch char := digits[i]; {
		case char >= '0' && char <= '9':
			value = value*10 + int64(char-'0')
			seen++
			if decimals >= 0 {
				decimals++
			}
		case char == '.' && decimals < 0:
			decimals = 0
		default:
			return 0, false
		}
	}
	if seen == 0 || seen > 15 {
		return 0, false
	}
	scale := int64(1)
	for ; decimals > 2; decimals-- {
		scale *= 10
	}
	for decimals = max(decimals, 0); decimals < 2; decimals++ {
		value *= 10
	}
	// Halves round away from zero, as math.Round does.
	value = (value + scale/2) / scale
	if value > 1<<53 {
		return 0, false
	}
	if number[0] == '-' {
		value = -value
	}
	return int(value), true
}

func parseCents(value string) int {
	number, _ := strconv.ParseFloat(strings.TrimSpace(strings.TrimPrefix(strings.ReplaceAll(value, ",", ""), "¥")), 64)
	return int(math.Round(number * 100))
}
