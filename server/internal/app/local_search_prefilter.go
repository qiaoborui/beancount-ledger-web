package app

import (
	"bytes"
	"encoding/json"
	"errors"
	"slices"
	"strconv"
	"strings"
	"unicode"
	"unicode/utf8"
)

// localSearchPrefilter lets a global search read only the rows that could match
// it, rather than the whole history on every keystroke. Swift still decides what
// matches, so a row may be let through in error but never left out: any text
// this file cannot fold with certainty counts as a possible match.
type localSearchPrefilter struct {
	// Set when the search needs no rows, only the tags to choose from.
	NoRows  bool                    `json:"noRows"`
	Account string                  `json:"account"`
	Tag     string                  `json:"tag"`
	Start   string                  `json:"start"`
	End     string                  `json:"end"` // inclusive, as in the search filters
	Words   []localSearchFilterWord `json:"words"`

	text []byte
}

type localSearchFilterWord struct {
	Text string `json:"text"`
	// Accounts whose label or alias matches the word; Go does not see labels
	// the way the app shows them.
	Accounts []string `json:"accounts"`

	folded   []byte
	accounts map[string]bool
	numeric  bool
}

// Tags beyond this are left to the unfiltered scan and its own limits.
const (
	localSearchTagLimit     = 10_000
	localSearchTagByteLimit = 1 << 18
)

func parseLocalSearchPrefilter(raw string) (*localSearchPrefilter, error) {
	filter := &localSearchPrefilter{}
	if err := json.Unmarshal([]byte(raw), filter); err != nil {
		return nil, errors.New("invalid search prefilter")
	}
	words := filter.Words[:0]
	for _, word := range filter.Words {
		folded, plain := appendSearchFold(nil, word.Text)
		if !plain || len(folded) == 0 || bytes.IndexByte(folded, ' ') >= 0 {
			// Swift may match it in ways that are not reproduced here.
			continue
		}
		word.folded = folded
		word.accounts = make(map[string]bool, len(word.Accounts))
		for _, account := range word.Accounts {
			word.accounts[account] = true
		}
		// The characters of Swift's String(Double), including "inf" and "nan".
		word.numeric = strings.Trim(string(folded), "0123456789.+-einfa") == ""
		words = append(words, word)
	}
	filter.Words = words
	return filter, nil
}

// mayMatch reports whether Swift's search could accept the transaction.
func (f *localSearchPrefilter) mayMatch(txn *Transaction, ledgerRoot string) bool {
	if f.NoRows || f.Start != "" && txn.Date < f.Start || f.End != "" && txn.Date > f.End {
		return false
	}
	if f.Tag != "" && !slices.ContainsFunc(txn.Tags, func(tag string) bool { return searchTextMayEqual(tag, f.Tag) }) {
		return false
	}
	if f.Account != "" && !slices.ContainsFunc(txn.Postings, func(posting Posting) bool { return searchTextMayEqual(posting.Account, f.Account) }) {
		return false
	}
	if len(f.Words) == 0 {
		return true
	}
	plain, numbers := f.foldTransaction(txn, ledgerRoot)
	if !plain {
		return true
	}
	for i := range f.Words {
		word := &f.Words[i]
		if numbers && word.numeric || bytes.Contains(f.text, word.folded) {
			continue
		}
		if len(word.accounts) == 0 || !slices.ContainsFunc(txn.Postings, func(posting Posting) bool { return word.accounts[posting.Account] }) {
			return false
		}
	}
	return true
}

// foldTransaction fills f.text with what LedgerGlobalSearch.transactionMatches
// reads, except account labels and metadata numbers. Fields are separated by a
// space, which no word contains.
func (f *localSearchPrefilter) foldTransaction(txn *Transaction, ledgerRoot string) (plain, numbers bool) {
	f.text, plain = f.text[:0], true
	add := func(text string) {
		var ok bool
		f.text, ok = appendSearchFold(append(f.text, ' '), text)
		plain = plain && ok
	}
	add(txn.Date)
	add(txn.Payee)
	add(txn.Narration)
	add(strings.TrimPrefix(txn.Source.File, ledgerRoot))
	for _, tag := range txn.Tags {
		f.text = append(f.text, " #"...)
		f.text, _ = appendSearchFold(f.text, tag)
		plain = plain && searchTextPlain(tag)
	}
	for _, posting := range txn.Postings {
		add(posting.Account)
		add(posting.Currency)
		amount := posting.Amount
		if amount > 1e14 || amount < -1e14 {
			// Past what "%.2f" of a Double prints exactly.
			return false, numbers
		}
		f.text = append(f.text, ' ')
		if amount < 0 {
			f.text = append(f.text, '-')
		}
		// Swift also adds the shortest form, which is a prefix of this one.
		f.text = strconv.AppendInt(f.text, int64(abs(amount)/100), 10)
		f.text = append(f.text, '.', byte('0'+abs(amount)%100/10), byte('0'+abs(amount)%10))
	}
	for key, value := range txn.Metadata {
		add(key)
		switch value := value.(type) {
		case nil:
		case string:
			add(value)
		case bool:
			add(strconv.FormatBool(value))
		case float64, float32, int, int64, json.Number:
			numbers = true
		default:
			return false, numbers
		}
	}
	return plain, numbers
}

func searchTextMayEqual(text, wanted string) bool {
	return text == wanted || !searchTextPlain(text) || !searchTextPlain(wanted)
}

func searchTextPlain(text string) bool {
	for _, char := range text {
		if _, ok := foldSearchRune(char); !ok {
			return false
		}
	}
	return true
}

func appendSearchFold(out []byte, text string) ([]byte, bool) {
	plain := true
	for _, char := range text {
		folded, ok := foldSearchRune(char)
		plain = plain && ok
		out = utf8.AppendRune(out, folded)
	}
	return out, plain
}

// foldSearchRune folds case and width, and reports false for a character that
// Foundation's case, width and diacritic insensitive search could match with
// something other than itself.
func foldSearchRune(char rune) (rune, bool) {
	if char >= 0xFF01 && char <= 0xFF5E {
		char -= 0xFF01 - '!'
	}
	switch {
	case char >= ' ' && char <= '~':
		return unicode.ToLower(char), true
	case char >= 0x4E00 && char <= 0x9FFF, char == '、', char == '。':
		return char, true
	default:
		return char, false
	}
}
