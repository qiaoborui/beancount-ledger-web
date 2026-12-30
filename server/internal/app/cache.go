package app

import (
	"crypto/sha256"
	"encoding/hex"
	"iter"
	"maps"
	"os"
	"path/filepath"
	"slices"
	"sort"
	"strconv"
	"strings"
	"sync"
	"sync/atomic"
	"time"

	"github.com/borui/beancount-ledger-web/server/internal/ledgercore"
)

type LedgerVersion struct {
	Version     string  `json:"version"`
	LatestMtime float64 `json:"latestMtimeMs"`
	FileCount   int     `json:"fileCount"`
}

var localSnapshotSequence atomic.Uint64

type LedgerSnapshot struct {
	// Process-local identity binds cursors to this exact transformed model.
	localReadModelID uint64
	LedgerVersion
	BeanEntries       []BeanEntry       `json:"-"`
	SourceBeanEntries []BeanEntry       `json:"-"`
	BeanErrors        []BeanParseError  `json:"-"`
	OptionsMap        map[string]string `json:"-"`
	Transactions      []Transaction     `json:"transactions"`
	transactionsAsc   []int
	transactionsDesc  []int
	RawBalances       map[string]map[string]int `json:"-"`
	PriceIndex        PriceIndex                `json:"-"`
	AccountMap        map[string]Account        `json:"-"`
	Balances          map[string]int            `json:"balances"`
	AccountBalances   []AccountBalance          `json:"accountBalances"`
	BalanceAssertions []BalanceAssertion        `json:"balanceAssertions"`
	Accounts          []Account                 `json:"accounts"`
	Commodities       []string                  `json:"commodities"`
	Prices            []Price                   `json:"prices"`
	ParsedAt          int64                     `json:"parsedAt"`
	// Deferred raw transaction source for a registered canonical model. When
	// set, Transactions carry no editor drafts; see snapshotEditable.
	localSource *localSourceDrafts
	// Shared by copies of the snapshot, which only differ in editor drafts.
	// Nil until prepareLedgerSnapshot.
	derived *snapshotDerived
	// Set only on a visibleSnapshot: the accounts it leaves out, every account
	// of the ledger, and by transaction index the postings before the hidden
	// ones were dropped.
	hiddenAccounts map[string]bool
	allAccounts    []Account
	wholePostings  map[int][]Posting
}

// snapshotDerived keeps what depends only on the revision but takes a pass over
// all of it, and that several requests ask for.
type snapshotDerived struct {
	mu sync.Mutex
	// The whole net-worth history per valuation currency.
	netWorth map[string][]NetWorthPoint
	// The ledger without its hidden accounts; see visibleSnapshot.
	visible *LedgerSnapshot

	tagsOnce     sync.Once
	tags         []string
	tagsComplete bool
}

// snapshotNetWorthHistory returns rows that callers must not change.
func snapshotNetWorthHistory(snapshot *LedgerSnapshot, valuationCurrency string) []NetWorthPoint {
	build := func() []NetWorthPoint {
		return netWorthHistoryWithPriceIndex(snapshotTransactionsAsc(snapshot).All(), snapshotPriceIndex(snapshot), valuationCurrency)
	}
	derived := snapshot.derived
	if derived == nil {
		return build()
	}
	derived.mu.Lock()
	defer derived.mu.Unlock()
	rows, ok := derived.netWorth[valuationCurrency]
	if !ok {
		rows = build()
		if derived.netWorth == nil {
			derived.netWorth = map[string][]NetWorthPoint{}
		}
		derived.netWorth[valuationCurrency] = rows
	}
	return rows
}

// snapshotTags returns every tag, sorted, or false when there are too many to
// send along with a page.
func snapshotTags(snapshot *LedgerSnapshot) ([]string, bool) {
	derived := snapshot.derived
	if derived == nil {
		return collectTags(snapshot.Transactions)
	}
	derived.tagsOnce.Do(func() {
		derived.tags, derived.tagsComplete = collectTags(snapshot.Transactions)
	})
	return derived.tags, derived.tagsComplete
}

func collectTags(txns []Transaction) ([]string, bool) {
	seen, size := map[string]bool{}, 0
	for i := range txns {
		for _, tag := range txns[i].Tags {
			if !seen[tag] {
				seen[tag] = true
				size += len(tag)
			}
		}
		if len(seen) > localSearchTagLimit || size > localSearchTagByteLimit {
			return nil, false
		}
	}
	return slices.Sorted(maps.Keys(seen)), true
}

type LedgerCache struct {
	cfg           Config
	mu            sync.Mutex
	snapshot      *LedgerSnapshot
	version       LedgerVersion
	versionReadAt time.Time
	metrics       *Metrics
	// Set for registered immutable models: lets freshness checks run in
	// O(files) stats instead of re-walking and re-hashing the source.
	stamps       *localSourceStamps
	stampVersion LedgerVersion
}

func NewLedgerCache(cfg Config) *LedgerCache {
	return NewLedgerCacheWithMetrics(cfg, nil)
}

func NewLedgerCacheWithMetrics(cfg Config, metrics *Metrics) *LedgerCache {
	return &LedgerCache{cfg: cfg, metrics: metrics}
}

func (c *LedgerCache) Version() (LedgerVersion, error) {
	return c.currentVersion(false)
}

func (c *LedgerCache) Snapshot() (*LedgerSnapshot, error) {
	if err := ensureLedgerReady(c.cfg); err != nil {
		return nil, err
	}
	version, err := c.currentVersion(c.cfg.localCanonicalOwned)
	if err != nil {
		return nil, err
	}
	// An owned canonical model is immutable for one exact source generation.
	// Never rebuild changed source using already-booked postings from its past.
	if c.cfg.localCanonicalOwned && version.Version != c.cfg.localCanonicalVersion {
		return nil, ErrLocalModelUnavailable
	}

	c.mu.Lock()
	defer c.mu.Unlock()
	if c.snapshot != nil && c.snapshot.Version == version.Version {
		c.metrics.observeCache(cacheFilesystemSnapshot, cacheResultHit)
		return c.snapshot, nil
	}
	c.metrics.observeCache(cacheFilesystemSnapshot, cacheResultMiss)
	loadStarted := time.Now()
	lines, err := readConfiguredLedgerLines(c.cfg)
	if err != nil {
		c.metrics.observeOperation(operationFilesystemSnapshot, operationResultError, loadStarted)
		return nil, err
	}
	parseStarted := time.Now()
	var compiled BeanParseResult
	var sourceEntries []BeanEntry
	var segments ledgercore.SourceSegments
	deferRaw := c.cfg.localTransport && c.cfg.localCanonical != nil && localDeferRawParse
	if deferRaw {
		// The canonical loader has already validated and transformed the
		// ledger. Hashes need only exact block text; transaction bodies are
		// parsed later, and only for requests that return editor drafts.
		segments = ledgercore.SegmentLines(lines)
		compiled.Entries, err = localCanonicalEntries(c.cfg, segments.Entries)
		if err != nil {
			return nil, err
		}
	} else if c.cfg.localTransport && c.cfg.localCanonical != nil {
		// The canonical loader has already validated and transformed the
		// ledger. Parse raw source exclusively for editor drafts and hashes.
		sourceEntries = ParseBeanLines(lines).Entries
		compiled.Entries, err = localCanonicalEntries(c.cfg, sourceEntries)
		if err != nil {
			return nil, err
		}
	} else {
		compiled = CompileBeanLines(lines)
	}
	parseResult := operationResultSuccess
	if len(compiled.Errors) > 0 {
		parseResult = operationResultWithParseErrors
	}
	c.metrics.observeOperation(operationBeanCompile, parseResult, parseStarted)
	entries := compiled.Entries
	var txns []Transaction
	var options map[string]string
	var localSource *localSourceDrafts
	if deferRaw {
		txns = localCanonicalTransactionRows(entries, segments.Entries, false)
		localSource = newLocalSourceDrafts(segments)
		options = copyStringMap(c.cfg.localCanonical.Options)
	} else if c.cfg.localTransport && c.cfg.localCanonical != nil {
		txns = localCanonicalTransactions(entries, sourceEntries)
		sourceEntries = compactLocalCanonicalSource(sourceEntries, txns)
		options = copyStringMap(c.cfg.localCanonical.Options)
	} else {
		txns = TransactionsFromBeanEntries(entries)
		options = OptionsMapFromBeanEntries(entries)
	}
	accounts := AccountsFromBeanEntries(entries)
	prices := PricesFromBeanEntries(entries)
	balanceAssertions := BalanceAssertionsFromBeanEntries(entries)
	commodities := CommoditiesFromBeanEntries(entries)
	if c.cfg.localTransport && c.cfg.localCanonical != nil {
		commodities = localCanonicalCommodities(entries, c.cfg.localCanonical)
	}
	rawBalances := CurrentBalances(txns)
	priceIndex := NewPriceIndex(prices)
	accountMap := accountByName(accounts)
	snapshot := &LedgerSnapshot{
		LedgerVersion:     version,
		BeanEntries:       entries,
		SourceBeanEntries: sourceEntries,
		BeanErrors:        compiled.Errors,
		OptionsMap:        options,
		Transactions:      txns,
		RawBalances:       rawBalances,
		PriceIndex:        priceIndex,
		AccountMap:        accountMap,
		Balances:          nativeAccountBalances(rawBalances, accountMap),
		AccountBalances:   AccountBalanceRowsWithPriceIndex(rawBalances, priceIndex, ""),
		BalanceAssertions: balanceAssertions,
		Accounts:          accounts,
		Commodities:       commodities,
		Prices:            prices,
		ParsedAt:          time.Now().UnixMilli(),
		localSource:       localSource,
	}
	prepareLedgerSnapshot(snapshot)
	c.snapshot = snapshot
	c.metrics.observeOperation(operationFilesystemSnapshot, operationResultSuccess, loadStarted)
	return snapshot, nil
}

func (c *LedgerCache) Clear() {
	c.mu.Lock()
	defer c.mu.Unlock()
	c.snapshot = nil
	c.version = LedgerVersion{}
	c.versionReadAt = time.Time{}
}

func (c *LedgerCache) MarkDirty() {
	c.mu.Lock()
	defer c.mu.Unlock()
	c.snapshot = nil
	h := sha256.New()
	h.Write([]byte(c.version.Version))
	h.Write([]byte(strconv.FormatInt(time.Now().UnixNano(), 10)))
	c.version.Version = hex.EncodeToString(h.Sum(nil))
	c.versionReadAt = time.Now()
}

const ledgerVersionCacheTTL = 1000 * time.Millisecond

func (c *LedgerCache) currentVersion(forceRefresh bool) (LedgerVersion, error) {
	if err := ensureLedgerReady(c.cfg); err != nil {
		return LedgerVersion{}, err
	}
	if !forceRefresh {
		c.mu.Lock()
		if c.snapshot != nil && !c.versionReadAt.IsZero() && time.Since(c.versionReadAt) < ledgerVersionCacheTTL {
			version := c.version
			c.mu.Unlock()
			return version, nil
		}
		c.mu.Unlock()
	}

	if forceRefresh && c.stamps != nil && c.stamps.matches() {
		c.mu.Lock()
		c.version = c.stampVersion
		c.versionReadAt = time.Now()
		c.mu.Unlock()
		return c.stampVersion, nil
	}

	version, err := ledgerVersion(c.cfg)
	if err != nil {
		return LedgerVersion{}, err
	}

	c.mu.Lock()
	c.version = version
	c.versionReadAt = time.Now()
	c.mu.Unlock()
	return version, nil
}

// transactionOrder keeps only revision-local indices into the primary immutable
// transaction model. Iteration copies one row header, never an entire ledger.
type transactionOrder struct {
	transactions []Transaction
	indices      []int
	// Postings to show instead of the counted ones; see listed.
	whole map[int][]Posting
}

func (o transactionOrder) Len() int { return len(o.indices) }
func (o transactionOrder) At(index int) Transaction {
	txn := o.transactions[o.indices[index]]
	if postings, ok := o.whole[o.indices[index]]; ok {
		txn.Postings = postings
	}
	return txn
}
func (o transactionOrder) All() iter.Seq[Transaction] {
	return func(yield func(Transaction) bool) {
		for index := range o.indices {
			if !yield(o.At(index)) {
				return
			}
		}
	}
}

func sortedTransactionIndices(txns []Transaction) ([]int, []int) {
	asc, desc := make([]int, len(txns)), make([]int, len(txns))
	for i := range txns {
		asc[i], desc[i] = i, i
	}
	// Preserve the existing independent sort orders, including ascending source
	// lines within a day in BOTH directions. Reversing asc would change that.
	sort.Slice(asc, func(i, j int) bool {
		a, b := &txns[asc[i]], &txns[asc[j]]
		if a.Date == b.Date {
			return a.Source.Line < b.Source.Line
		}
		return a.Date < b.Date
	})
	sort.Slice(desc, func(i, j int) bool {
		a, b := &txns[desc[i]], &txns[desc[j]]
		if a.Date == b.Date {
			return a.Source.Line < b.Source.Line
		}
		return a.Date > b.Date
	})
	return asc, desc
}

func sortedTransactionViews(txns []Transaction) (transactionOrder, transactionOrder) {
	asc, desc := sortedTransactionIndices(txns)
	return transactionOrder{transactions: txns, indices: asc}, transactionOrder{transactions: txns, indices: desc}
}

func prepareLedgerSnapshot(snapshot *LedgerSnapshot) {
	if snapshot == nil {
		return
	}
	if snapshot.localReadModelID == 0 {
		snapshot.localReadModelID = localSnapshotSequence.Add(1)
	}
	if snapshot.derived == nil {
		snapshot.derived = &snapshotDerived{}
	}
	if snapshot.RawBalances == nil {
		snapshot.RawBalances = CurrentBalances(snapshot.Transactions)
	}
	if snapshot.PriceIndex.byPair == nil {
		snapshot.PriceIndex = NewPriceIndex(snapshot.Prices)
	}
	if snapshot.AccountMap == nil {
		snapshot.AccountMap = accountByName(snapshot.Accounts)
	}
	if snapshot.Balances == nil {
		snapshot.Balances = nativeAccountBalances(snapshot.RawBalances, snapshot.AccountMap)
	}
	if snapshot.AccountBalances == nil {
		snapshot.AccountBalances = AccountBalanceRowsWithPriceIndex(snapshot.RawBalances, snapshot.PriceIndex, "")
	}
	if snapshot.transactionsAsc == nil || snapshot.transactionsDesc == nil {
		snapshot.transactionsAsc, snapshot.transactionsDesc = sortedTransactionIndices(snapshot.Transactions)
	}
}

func snapshotRawBalances(snapshot *LedgerSnapshot) map[string]map[string]int {
	if snapshot.RawBalances != nil {
		return snapshot.RawBalances
	}
	return CurrentBalances(snapshot.Transactions)
}

func snapshotPriceIndex(snapshot *LedgerSnapshot) PriceIndex {
	if snapshot.PriceIndex.byPair != nil {
		return snapshot.PriceIndex
	}
	return NewPriceIndex(snapshot.Prices)
}

func snapshotAccountMap(snapshot *LedgerSnapshot) map[string]Account {
	if snapshot.AccountMap != nil {
		return snapshot.AccountMap
	}
	return accountByName(snapshot.Accounts)
}

func snapshotTransactionsAsc(snapshot *LedgerSnapshot) transactionOrder {
	if snapshot.transactionsAsc != nil {
		return transactionOrder{transactions: snapshot.Transactions, indices: snapshot.transactionsAsc}
	}
	asc, _ := sortedTransactionViews(snapshot.Transactions)
	return asc
}

func snapshotTransactionsDesc(snapshot *LedgerSnapshot) transactionOrder {
	if snapshot.transactionsDesc != nil {
		return transactionOrder{transactions: snapshot.Transactions, indices: snapshot.transactionsDesc}
	}
	_, desc := sortedTransactionViews(snapshot.Transactions)
	return desc
}

type fileStat struct {
	relative    string
	contentHash [sha256.Size]byte
	mtimeMs     int64
}

func ledgerVersion(cfg Config) (LedgerVersion, error) {
	return ledgerVersionStamped(cfg, nil)
}

func ledgerVersionStamped(cfg Config, stamps *localSourceStamps) (LedgerVersion, error) {
	var stats []fileStat
	var err error
	if cfg.localTransport {
		_, stats, err = walkLocalLedgerSourceStamped(cfg, false, stamps)
	} else {
		stats, err = ledgerVersionFiles(mainBeanPath(cfg), cfg.LedgerRoot, map[string]bool{})
	}
	if err != nil {
		return LedgerVersion{}, err
	}
	sort.Slice(stats, func(i, j int) bool { return stats[i].relative < stats[j].relative })
	hash := sha256.New()
	var latest int64
	for _, stat := range stats {
		hash.Write([]byte(stat.relative))
		hash.Write([]byte{0})
		hash.Write(stat.contentHash[:])
		hash.Write([]byte{0})
		if stat.mtimeMs > latest {
			latest = stat.mtimeMs
		}
	}
	return LedgerVersion{Version: hex.EncodeToString(hash.Sum(nil)), LatestMtime: float64(latest), FileCount: len(stats)}, nil
}

// ledgerVersionFiles collects only the files that affect the loaded ledger:
// the entrypoint and its recursively included files. This deliberately mirrors
// ReadLedgerLines so unrelated historical or import files do not invalidate the
// read model.
func ledgerVersionFiles(entry, ledgerRoot string, seen map[string]bool) ([]fileStat, error) {
	full, err := filepath.Abs(entry)
	if err != nil {
		return nil, err
	}
	if seen[full] {
		return nil, nil
	}
	seen[full] = true

	content, err := os.ReadFile(full)
	if err != nil {
		return nil, err
	}
	info, err := os.Stat(full)
	if err != nil {
		return nil, err
	}
	root, err := filepath.Abs(ledgerRoot)
	if err != nil {
		return nil, err
	}
	relative, err := filepath.Rel(root, full)
	if err != nil {
		return nil, err
	}
	stats := []fileStat{{
		relative:    filepath.ToSlash(relative),
		contentHash: sha256.Sum256(content),
		mtimeMs:     info.ModTime().UnixMilli(),
	}}

	dir := filepath.Dir(full)
	for _, line := range strings.Split(string(content), "\n") {
		match := includeRe.FindStringSubmatch(strings.TrimSpace(strings.TrimSuffix(line, "\r")))
		if match == nil {
			continue
		}
		included, err := ledgerVersionFiles(filepath.Join(dir, match[1]), root, seen)
		if err != nil {
			return nil, err
		}
		stats = append(stats, included...)
	}
	return stats, nil
}
