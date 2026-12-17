package app

import (
	"bufio"
	"bytes"
	"encoding/hex"
	"encoding/json"
	"errors"
	"io"
)

const localCanonicalRecordLimit = 1 << 20
const localCanonicalStreamLimit = 256 << 20

// ReadLocalCanonicalStream ingests a completed trusted exporter stream. The
// caller must supply a confined, owned file and verify the source revision.
// Only one record buffer exists; the resulting canonical model is still O(N).
// This function does NOT authorize registration or select an arbitrary path.
func ReadLocalCanonicalStream(input io.Reader) (*LocalCanonicalModel, error) {
	reader := bufio.NewReaderSize(io.LimitReader(input, localCanonicalStreamLimit+1), 64<<10)
	digest := newLocalSHA256()
	model := &LocalCanonicalModel{Version: 1, Options: map[string]string{}, Entries: []BeanEntry{}, Commodities: []string{}}
	// One entry and its postings are decoded into reused scratch values and
	// copied out at end_entry. Finished entries are kept in fixed chunks and
	// joined once at the footer, so the model's slice is allocated exactly once
	// at its final length instead of being regrown while the stream is read.
	const entryChunk = 1024
	var (
		record   localCanonicalRecord
		entry    BeanEntry
		posting  parsedPosting
		postings []parsedPosting
		chunks   [][]BeanEntry
		count    int
	)
	pending := false
	total, records := 0, 0
	entriesStarted := false
	fail := func() (*LocalCanonicalModel, error) { return nil, errors.New("invalid or incomplete canonical stream") }
	for {
		// ReadSlice bounds allocation even if the input has no newline. A record
		// that fits the reader's buffer is used in place: it is consumed before
		// the next read reuses that buffer.
		var line []byte
		for {
			fragment, err := reader.ReadSlice('\n')
			if len(line)+len(fragment) > localCanonicalRecordLimit {
				return fail()
			}
			if err == nil && line == nil {
				line = fragment
				break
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
		record = localCanonicalRecord{}
		if !decodeLocalCanonicalRecord(line, &record) {
			return fail()
		}
		if records == 0 && (record.Type != "header" || record.Version != 1) {
			return fail()
		}
		if record.Type == "footer" {
			if records == 0 || pending || record.Entries != count || record.SHA256 != hex.EncodeToString(digest.Sum(nil)) {
				return fail()
			}
			if _, err := reader.ReadByte(); err != io.EOF {
				return fail()
			}
			model.Entries = make([]BeanEntry, 0, count)
			for _, chunk := range chunks {
				model.Entries = append(model.Entries, chunk...)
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
			if pending || len(record.Entry) == 0 {
				return fail()
			}
			entriesStarted = true
			entry = BeanEntry{}
			if json.Unmarshal(record.Entry, &entry) != nil || entry.Kind == "" || len(entry.Postings) != 0 {
				return fail()
			}
			postings = postings[:0]
			pending = true
		case "posting":
			if !pending || entry.Kind != "transaction" {
				return fail()
			}
			posting = parsedPosting{}
			if json.Unmarshal(record.Posting, &posting) != nil || posting.Account == "" || posting.Quantity.Number == "" || posting.Quantity.Currency == "" {
				return fail()
			}
			postings = append(postings, posting)
		case "end_entry":
			if !pending {
				return fail()
			}
			if entry.Kind == "transaction" {
				// Never nil, even without postings.
				entry.Postings = append(make([]parsedPosting, 0, len(postings)), postings...)
			}
			if len(chunks) == 0 || len(chunks[len(chunks)-1]) == entryChunk {
				chunks = append(chunks, make([]BeanEntry, 0, entryChunk))
			}
			chunks[len(chunks)-1] = append(chunks[len(chunks)-1], entry)
			count++
			pending = false
		default:
			return fail()
		}
	}
}

// localCanonicalRecord is one line of the exporter stream. Unknown members are
// rejected, so a stream from a newer exporter fails instead of being misread.
type localCanonicalRecord struct {
	Type    string          `json:"type"`
	Version int             `json:"version"`
	Key     string          `json:"key"`
	Value   string          `json:"value"`
	Entry   json.RawMessage `json:"entry"`
	Posting json.RawMessage `json:"posting"`
	Entries int             `json:"entries"`
	SHA256  string          `json:"sha256"`
}

// The exporter writes almost every record in one of these exact shapes. A line
// that matches one is split by its bytes instead of being decoded twice; the
// payload is still decoded strictly by the caller.
var (
	localCanonicalEndEntryLine  = []byte(`{"type":"end_entry"}` + "\n")
	localCanonicalEntryPrefix   = []byte(`{"type":"entry","entry":`)
	localCanonicalPostingPrefix = []byte(`{"type":"posting","posting":`)
	localCanonicalRecordSuffix  = []byte("}\n")
)

// decodeLocalCanonicalRecord decodes one newline-terminated record into record,
// which must be zero. It accepts exactly the lines the strict decoder accepts,
// with the same values:
//
//   - `{"type":"end_entry"}` is a complete record with no payload.
//   - `{"type":"entry","entry":V}` and `{"type":"posting","posting":V}` carry
//     V as raw bytes. The caller decodes V with json.Unmarshal, which accepts
//     only a single complete JSON value, and the strict decoder accepts any such
//     line with the same V. When V is not one value the caller's decode fails,
//     just as the strict decoder would have.
//
// Every other line, including any with different spacing or member order, goes
// through the strict decoder.
func decodeLocalCanonicalRecord(line []byte, record *localCanonicalRecord) bool {
	switch {
	case bytes.Equal(line, localCanonicalEndEntryLine):
		record.Type = "end_entry"
		return true
	case bytes.HasPrefix(line, localCanonicalEntryPrefix) && bytes.HasSuffix(line, localCanonicalRecordSuffix) &&
		len(line) > len(localCanonicalEntryPrefix)+len(localCanonicalRecordSuffix):
		record.Type = "entry"
		record.Entry = line[len(localCanonicalEntryPrefix) : len(line)-len(localCanonicalRecordSuffix)]
		return true
	case bytes.HasPrefix(line, localCanonicalPostingPrefix) && bytes.HasSuffix(line, localCanonicalRecordSuffix) &&
		len(line) > len(localCanonicalPostingPrefix)+len(localCanonicalRecordSuffix):
		record.Type = "posting"
		record.Posting = line[len(localCanonicalPostingPrefix) : len(line)-len(localCanonicalRecordSuffix)]
		return true
	}
	decoder := json.NewDecoder(bytes.NewReader(line))
	decoder.DisallowUnknownFields()
	if decoder.Decode(record) != nil {
		return false
	}
	return decoder.Decode(new(any)) == io.EOF
}
