package main

import (
	"encoding/json"
	"errors"
	"os"
	"path/filepath"
	"sync"
	"time"
)

// spendLedger records what each subject spent this calendar month (UTC), in
// micro-dollars of upstream cost. It is one JSON file per month, rewritten
// atomically after every charge: enough for one relay instance; a shared
// database replaces it when the relay runs on more than one.
type spendLedger struct {
	dir string
	now func() time.Time

	mu    sync.Mutex
	month string
	spent map[string]int64
}

func openSpendLedger(dir string, now func() time.Time) (*spendLedger, error) {
	if err := os.MkdirAll(dir, 0o700); err != nil {
		return nil, err
	}
	ledger := &spendLedger{dir: dir, now: now}
	ledger.mu.Lock()
	defer ledger.mu.Unlock()
	return ledger, ledger.rollLocked()
}

func monthOf(t time.Time) string { return t.UTC().Format("2006-01") }

// nextMonth is when the current allowance resets.
func nextMonth(t time.Time) time.Time {
	t = t.UTC()
	return time.Date(t.Year(), t.Month()+1, 1, 0, 0, 0, 0, time.UTC)
}

// rollLocked loads the current month's file when the month has changed.
func (l *spendLedger) rollLocked() error {
	month := monthOf(l.now())
	if month == l.month {
		return nil
	}
	spent := map[string]int64{}
	raw, err := os.ReadFile(l.path(month))
	switch {
	case err == nil:
		if err := json.Unmarshal(raw, &spent); err != nil {
			return err
		}
	case !errors.Is(err, os.ErrNotExist):
		return err
	}
	l.month, l.spent = month, spent
	return nil
}

func (l *spendLedger) path(month string) string {
	return filepath.Join(l.dir, "spend-"+month+".json")
}

func (l *spendLedger) spentBy(subject string) (int64, error) {
	l.mu.Lock()
	defer l.mu.Unlock()
	if err := l.rollLocked(); err != nil {
		return 0, err
	}
	return l.spent[subject], nil
}

func (l *spendLedger) charge(subject string, micros int64) error {
	if micros <= 0 {
		return nil
	}
	l.mu.Lock()
	defer l.mu.Unlock()
	if err := l.rollLocked(); err != nil {
		return err
	}
	l.spent[subject] += micros
	raw, err := json.Marshal(l.spent)
	if err != nil {
		return err
	}
	temp, err := os.CreateTemp(l.dir, ".spend-*")
	if err != nil {
		return err
	}
	defer os.Remove(temp.Name())
	if _, err := temp.Write(raw); err != nil {
		temp.Close()
		return err
	}
	if err := temp.Close(); err != nil {
		return err
	}
	return os.Rename(temp.Name(), l.path(l.month))
}
