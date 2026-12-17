package app

import (
	"bufio"
	"bytes"
	"crypto/sha256"
	"encoding/hex"
	"encoding/json"
	"errors"
	"io"
	"os"
	"path/filepath"
	"reflect"
	"strings"
	"testing"
)

// readLocalCanonicalStreamReference is ReadLocalCanonicalStream as it was before
// the record fast path, scratch reuse and chunked entries: every line strictly
// decoded twice, one entry allocated per record. The real reader must give the
// same model, or fail, on every input.
func readLocalCanonicalStreamReference(input io.Reader) (*LocalCanonicalModel, error) {
	reader := bufio.NewReaderSize(io.LimitReader(input, localCanonicalStreamLimit+1), 64<<10)
	digest := sha256.New()
	model := &LocalCanonicalModel{Version: 1, Options: map[string]string{}, Entries: []BeanEntry{}, Commodities: []string{}}
	var pending *BeanEntry
	total, records := 0, 0
	entriesStarted := false
	fail := func() (*LocalCanonicalModel, error) { return nil, errors.New("invalid or incomplete canonical stream") }
	for {
		var line []byte
		for {
			fragment, err := reader.ReadSlice('\n')
			if len(line)+len(fragment) > localCanonicalRecordLimit {
				return fail()
			}
			line = append(line, fragment...)
			if err == bufio.ErrBufferFull {
				continue
			}
			if err != nil {
				return fail()
			}
			break
		}
		total += len(line)
		if total > localCanonicalStreamLimit {
			return fail()
		}
		var record struct {
			Type    string          `json:"type"`
			Version int             `json:"version"`
			Key     string          `json:"key"`
			Value   string          `json:"value"`
			Entry   json.RawMessage `json:"entry"`
			Posting json.RawMessage `json:"posting"`
			Entries int             `json:"entries"`
			SHA256  string          `json:"sha256"`
		}
		decoder := json.NewDecoder(bytes.NewReader(line))
		decoder.DisallowUnknownFields()
		if decoder.Decode(&record) != nil {
			return fail()
		}
		if decoder.Decode(new(any)) != io.EOF {
			return fail()
		}
		if records == 0 && (record.Type != "header" || record.Version != 1) {
			return fail()
		}
		if record.Type == "footer" {
			if records == 0 || pending != nil || record.Entries != len(model.Entries) || record.SHA256 != hex.EncodeToString(digest.Sum(nil)) {
				return fail()
			}
			if _, err := reader.ReadByte(); err != io.EOF {
				return fail()
			}
			return model, nil
		}
		digest.Write(line)
		records++
		switch record.Type {
		case "header":
			if records != 1 || record.Version != 1 {
				return fail()
			}
		case "option":
			if entriesStarted || record.Key == "" {
				return fail()
			}
			if _, exists := model.Options[record.Key]; exists {
				return fail()
			}
			model.Options[record.Key] = record.Value
		case "commodity":
			if entriesStarted || record.Value == "" {
				return fail()
			}
			model.Commodities = append(model.Commodities, record.Value)
		case "entry":
			if pending != nil || len(record.Entry) == 0 {
				return fail()
			}
			entriesStarted = true
			var entry BeanEntry
			if json.Unmarshal(record.Entry, &entry) != nil || entry.Kind == "" || len(entry.Postings) != 0 {
				return fail()
			}
			if entry.Kind == "transaction" {
				entry.Postings = []parsedPosting{}
			}
			pending = &entry
		case "posting":
			if pending == nil || pending.Kind != "transaction" {
				return fail()
			}
			var posting parsedPosting
			if json.Unmarshal(record.Posting, &posting) != nil || posting.Account == "" || posting.Quantity.Number == "" || posting.Quantity.Currency == "" {
				return fail()
			}
			pending.Postings = append(pending.Postings, posting)
		case "end_entry":
			if pending == nil {
				return fail()
			}
			model.Entries = append(model.Entries, *pending)
			pending = nil
		default:
			return fail()
		}
	}
}

// canonicalStreamWithFooter appends a valid footer to records (header first,
// no footer), so a variant is judged on its records rather than its digest.
func canonicalStreamWithFooter(records []byte) []byte {
	entries := 0
	for line := range bytes.Lines(records) {
		var record struct {
			Type string `json:"type"`
		}
		if json.Unmarshal(line, &record) == nil && record.Type == "end_entry" {
			entries++
		}
	}
	sum := sha256.Sum256(records)
	footer, _ := json.Marshal(map[string]any{"type": "footer", "entries": entries, "sha256": hex.EncodeToString(sum[:])})
	return append(append(append([]byte(nil), records...), footer...), '\n')
}

func assertCanonicalStreamParity(t *testing.T, raw []byte) *LocalCanonicalModel {
	t.Helper()
	want, wantErr := readLocalCanonicalStreamReference(bytes.NewReader(raw))
	got, gotErr := ReadLocalCanonicalStream(bytes.NewReader(raw))
	if (wantErr == nil) != (gotErr == nil) {
		t.Fatalf("reference err=%v, reader err=%v", wantErr, gotErr)
	}
	if !reflect.DeepEqual(got, want) {
		t.Fatal("reader model differs from the reference model")
	}
	return got
}

// Streams written by the Rust exporter for example ledgers in examples/.
func TestCanonicalStreamMatchesReferenceOnExporterStreams(t *testing.T) {
	paths, err := filepath.Glob(filepath.Join("testdata", "canonical-stream", "*.records"))
	if err != nil || len(paths) == 0 {
		t.Fatalf("fixtures: %v %v", paths, err)
	}
	for _, path := range paths {
		t.Run(filepath.Base(path), func(t *testing.T) {
			raw, err := os.ReadFile(path)
			if err != nil {
				t.Fatal(err)
			}
			model := assertCanonicalStreamParity(t, raw)
			if model == nil || len(model.Entries) == 0 {
				t.Fatal("exporter stream was not accepted")
			}
		})
	}
	// Many entries, so the result spans several entry chunks.
	assertCanonicalStreamParity(t, canonicalStreamFixture(t, 2500))
}

// Lines in and around the fast path's exact shapes must be judged exactly as
// the strict decoder judges them.
func TestCanonicalStreamFastPathMatchesStrictDecoding(t *testing.T) {
	const header = `{"type":"header","version":1}` + "\n" + `{"type":"commodity","value":"CNY"}` + "\n"
	const entry = `{"type":"entry","entry":{"Kind":"transaction","Date":"2026-01-02","File":"main.bean","Line":3,"Narration":"Lunch","Metadata":{"k":"v","n":2},"Tags":["t"]}}`
	const posting = `{"type":"posting","posting":{"account":"Expenses:Food","Quantity":{"Number":"12.00","Currency":"CNY"}}}`
	const end = `{"type":"end_entry"}`
	cases := map[string][]string{
		"exporter shape":              {entry, posting, posting, end},
		"no postings":                 {entry, end},
		"open entry":                  {`{"type":"entry","entry":{"Kind":"open","Date":"2026-01-01","Account":"Assets:Cash","Currencies":["CNY"]}}`, end},
		"non-transaction postings []": {`{"type":"entry","entry":{"Kind":"open","Date":"2026-01-01","Postings":[]}}`, end},
		"transaction postings []":     {`{"type":"entry","entry":{"Kind":"transaction","Postings":[]}}`, end},
		"entry postings present":      {`{"type":"entry","entry":{"Kind":"transaction","Postings":[{"account":"A"}]}}`, end},
		"spaced envelope":             {`{"type": "entry", "entry": {"Kind":"transaction"}}`, `{ "type":"end_entry" }`},
		"reordered envelope":          {`{"entry":{"Kind":"transaction"},"type":"entry"}`, posting, end},
		"payload whitespace":          {`{"type":"entry","entry": {"Kind":"transaction"} }`, `{"type":"posting","posting":` + "\t" + `{"account":"A","Quantity":{"Number":"1","Currency":"CNY"}}}`, end},
		"unknown envelope member":     {`{"type":"entry","entry":{"Kind":"transaction"},"extra":1}`, end},
		"unknown entry member":        {`{"type":"entry","entry":{"Kind":"transaction","Surprise":1}}`, end},
		"case-folded entry member":    {`{"type":"entry","entry":{"kind":"transaction","narration":"x"}}`, end},
		"duplicate entry member":      {`{"type":"entry","entry":{"Kind":"open","Kind":"transaction"}}`, end},
		"two values in payload":       {`{"type":"entry","entry":{"Kind":"transaction"}{"Kind":"open"}}`, end},
		"payload closes envelope":     {`{"type":"entry","entry":{"Kind":"transaction"}},"x":{}}`, end},
		"payload truncated":           {`{"type":"entry","entry":{"Kind":"transaction"}`, end},
		"payload not an object":       {`{"type":"entry","entry":"transaction"}`, end},
		"null entry":                  {`{"type":"entry","entry":null}`, end},
		"null posting":                {entry, `{"type":"posting","posting":null}`, end},
		"empty payload":               {`{"type":"entry","entry":}`, end},
		"posting missing currency":    {entry, `{"type":"posting","posting":{"account":"A","Quantity":{"Number":"1"}}}`, end},
		"posting outside entry":       {posting},
		"posting in open":             {`{"type":"entry","entry":{"Kind":"open"}}`, posting, end},
		"end without entry":           {end},
		"end_entry with member":       {`{"type":"end_entry","entry":{"Kind":"open"}}`},
		"end_entry trailing value":    {`{"type":"end_entry"}{}`},
		"entry trailing value":        {entry + ` {}`, end},
		"nested entry without end":    {entry, entry, end},
		"crlf":                        {entry + "\r", posting + "\r", end + "\r"},
		"invalid utf-8":               {`{"type":"entry","entry":{"Kind":"transaction","Narration":"` + "\xff" + `"}}`, end},
		"escaped strings":             {`{"type":"entry","entry":{"Kind":"transaction","Narration":"a\"b\\u4e2d\n"}}`, end},
		"option after entries":        {entry, end, `{"type":"option","key":"k","value":"v"}`},
	}
	for name, lines := range cases {
		t.Run(name, func(t *testing.T) {
			records := header + strings.Join(lines, "\n") + "\n"
			assertCanonicalStreamParity(t, canonicalStreamWithFooter([]byte(records)))
			// Unterminated streams and streams with a wrong footer fail on both.
			assertCanonicalStreamParity(t, []byte(records))
		})
	}
}

// A record longer than the reader's buffer is assembled from several reads and
// must still be decoded correctly.
func TestCanonicalStreamLongRecord(t *testing.T) {
	long := strings.Repeat("长", 40<<10)
	records := `{"type":"header","version":1}` + "\n" +
		`{"type":"entry","entry":{"Kind":"transaction","Narration":"` + long + `"}}` + "\n" +
		`{"type":"end_entry"}` + "\n"
	model := assertCanonicalStreamParity(t, canonicalStreamWithFooter([]byte(records)))
	if model == nil || model.Entries[0].Narration != long {
		t.Fatal("long record was not read")
	}
}
