package app

import (
	"math"
	"math/bits"
	"strconv"
	"strings"
)

// priceRate is a price as the exact fraction units/scale of the quote currency
// for one unit of the base. Whole cents lose a rate such as `price JPY 0.0478
// CNY`. LedgerPriceRate in the iOS app is a port; keep the two in step.
type priceRate struct {
	units int
	scale int
}

// maxRateDigits keeps units and scale inside an int64.
const maxRateDigits = 18

// newPriceRate reads the directive's decimal, or falls back to the whole-cent
// amount when it is unknown (rows rebuilt from the Postgres read model).
func newPriceRate(price Price) priceRate {
	if rate, ok := parsePriceRate(priceDecimalString(price.AmountValue.Number)); ok {
		return rate
	}
	return priceRate{units: price.Amount, scale: 100}
}

// parsePriceRate reads a plain decimal. Fraction digits past maxRateDigits are
// cut; a whole part longer than that is refused.
func parsePriceRate(number string) (priceRate, bool) {
	negative := strings.HasPrefix(number, "-")
	digits := strings.TrimPrefix(strings.TrimPrefix(number, "-"), "+")
	whole, fraction, _ := strings.Cut(digits, ".")
	if whole+fraction == "" {
		return priceRate{}, false
	}
	whole = strings.TrimLeft(whole, "0")
	if len(whole) > maxRateDigits {
		return priceRate{}, false
	}
	fraction = strings.TrimRight(fraction[:min(len(fraction), maxRateDigits-len(whole))], "0")
	units, err := strconv.Atoi("0" + whole + fraction)
	if err != nil {
		return priceRate{}, false
	}
	if negative {
		units = -units
	}
	scale := 1
	for range fraction {
		scale *= 10
	}
	return priceRate{units: units, scale: scale}, true
}

// convert values amount of the base in the quote currency; false when the
// result does not fit.
func (rate priceRate) convert(amount int) (int, bool) {
	return scaleAmount(amount, rate.units, rate.scale)
}

// invert values amount of the quote in the base currency; false for a zero rate.
func (rate priceRate) invert(amount int) (int, bool) {
	return scaleAmount(amount, rate.scale, rate.units)
}

// scaleAmount is amount * multiplier / divisor through 128 bits, truncated
// toward zero.
func scaleAmount(amount, multiplier, divisor int) (int, bool) {
	if divisor == 0 {
		return 0, false
	}
	high, low := bits.Mul64(magnitude(amount), magnitude(multiplier))
	if high >= magnitude(divisor) {
		return 0, false
	}
	quotient, _ := bits.Div64(high, low, magnitude(divisor))
	if quotient > math.MaxInt64 {
		return 0, false
	}
	if (amount < 0) != (multiplier < 0) != (divisor < 0) {
		return -int(quotient), true
	}
	return int(quotient), true
}

func magnitude(value int) uint64 {
	if value < 0 {
		return -uint64(value)
	}
	return uint64(value)
}
