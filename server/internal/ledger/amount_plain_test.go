package ledger

import (
	"fmt"
	"math"
	"math/big"
	"math/rand"
	"testing"
)

func TestPlainCentsMatchesExactArithmetic(t *testing.T) {
	exact := func(number string) int {
		rat, ok := new(big.Rat).SetString(number)
		if !ok {
			t.Fatalf("not a number: %q", number)
		}
		value, _ := rat.Mul(rat, big.NewRat(100, 1)).Float64()
		return int(math.Round(value))
	}
	numbers := []string{"0", "-0", "+7", "7.", ".5", "0.005", "-0.005", "0.0049999999999", "1.005", "-1.995", "9999999999999", "0.00000000000005"}
	random := rand.New(rand.NewSource(1))
	for range 20_000 {
		number := fmt.Sprintf("%.*f", random.Intn(7), (random.Float64()-0.5)*math.Pow(10, float64(random.Intn(9))))
		numbers = append(numbers, number)
	}
	for _, number := range numbers {
		if got, ok := plainCents(number); !ok || got != exact(number) {
			t.Fatalf("%s: got %d (%v), want %d", number, got, ok, exact(number))
		}
	}
	for _, number := range []string{"-", ".", "1e3", "1/2", "1,000", "1.2.3", "1234567890123456", "999999999999999", " 1"} {
		if _, ok := plainCents(number); ok {
			t.Errorf("%q is not plain", number)
		}
	}
	if (BeanAmount{Number: "1e3"}).Cents() != 100_000 || (BeanAmount{Number: "1,000"}).Cents() != 100_000 {
		t.Error("other notations changed")
	}
}
