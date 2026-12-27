package app

// importHints tell the review page what the importer knows about an entry
// besides its accounts. They travel with the preview's text as metadata and
// are taken off before an entry is shown or written.
type importHints struct {
	// Instrument is the wallet or card the funding account stands for, and
	// CounterInstrument the one at the other end of a transfer.
	Instrument        string `json:"instrument,omitempty"`
	CounterInstrument string `json:"counterInstrument,omitempty"`
	// CategoryBasis and FundingBasis say where a suggested account came from:
	// history, card, name or bill. Empty when it is not a suggestion.
	CategoryBasis string `json:"categoryBasis,omitempty"`
	FundingBasis  string `json:"fundingBasis,omitempty"`
}

func (hints *importHints) fields() []struct {
	key   string
	value *string
} {
	return []struct {
		key   string
		value *string
	}{
		{"import-hint-instrument", &hints.Instrument},
		{"import-hint-counter-instrument", &hints.CounterInstrument},
		{"import-hint-category", &hints.CategoryBasis},
		{"import-hint-funding", &hints.FundingBasis},
	}
}

func (hints importHints) metadata() []bookedMetadata {
	var out []bookedMetadata
	for _, field := range hints.fields() {
		if *field.value != "" {
			out = append(out, bookedMetadata{Key: field.key, Value: *field.value})
		}
	}
	return out
}

func takeImportHints(metadata map[string]string) importHints {
	var hints importHints
	for _, field := range hints.fields() {
		*field.value = metadata[field.key]
		delete(metadata, field.key)
	}
	return hints
}
