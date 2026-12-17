package app

import (
	"fmt"
	"os"
	"path/filepath"
	"testing"
	"time"
)

func writeCacheFile(t *testing.T, path string, size int, modTime time.Time) {
	t.Helper()
	if err := os.WriteFile(path, make([]byte, size), 0o600); err != nil {
		t.Fatal(err)
	}
	if err := os.Chtimes(path, modTime, modTime); err != nil {
		t.Fatal(err)
	}
}

// Every source version adds an entry, so the cache must keep only the newest
// few or a frequently edited ledger grows without bound.
func TestTrimRuntimeCachesKeepsNewestEntries(t *testing.T) {
	runtimeDir := t.TempDir()
	streamDir := filepath.Join(runtimeDir, "canonical-stream")
	if err := os.MkdirAll(streamDir, 0o700); err != nil {
		t.Fatal(err)
	}
	now := time.Now()
	for i := 0; i < localCanonicalCacheEntries+2; i++ {
		name := fmt.Sprintf("%032x.snap1", i)
		writeCacheFile(t, filepath.Join(streamDir, name), 16, now.Add(-time.Duration(i)*time.Minute))
	}
	trimRuntimeCaches(runtimeDir)

	streams, _ := os.ReadDir(streamDir)
	if len(streams) != localCanonicalCacheEntries {
		t.Fatalf("kept %d snapshots, want %d", len(streams), localCanonicalCacheEntries)
	}
	// The newest entries are the ones that survive.
	if _, err := os.Stat(filepath.Join(streamDir, fmt.Sprintf("%032x.snap1", 0))); err != nil {
		t.Fatalf("newest snapshot was removed: %v", err)
	}
}

// The Python runtime's caches are never read or written again, so an upgraded
// device must not keep them (two ~28MB pickles per 100k ledger, plus the parse
// cache and booking checkpoint). Only those exact directories go: a symlink in
// their place is not followed and other runtime artifacts are kept.
func TestTrimRuntimeCachesRemovesPythonRuntimeCaches(t *testing.T) {
	runtimeDir := t.TempDir()
	for _, name := range legacyRuntimeCacheDirectories {
		dir := filepath.Join(runtimeDir, name, "nested")
		if err := os.MkdirAll(dir, 0o700); err != nil {
			t.Fatal(err)
		}
		writeCacheFile(t, filepath.Join(dir, "entry.picklecache"), 16, time.Now())
	}
	keep := filepath.Join(runtimeDir, "canonical-stream", fmt.Sprintf("%032x.snap1", 0))
	if err := os.MkdirAll(filepath.Dir(keep), 0o700); err != nil {
		t.Fatal(err)
	}
	writeCacheFile(t, keep, 16, time.Now())
	elsewhere := t.TempDir()
	protected := filepath.Join(elsewhere, "keep.txt")
	writeCacheFile(t, protected, 8, time.Now())
	linked := filepath.Join(t.TempDir(), "runtime")
	if err := os.MkdirAll(linked, 0o700); err != nil {
		t.Fatal(err)
	}
	if err := os.Symlink(elsewhere, filepath.Join(linked, "loader-cache")); err != nil {
		t.Fatal(err)
	}

	trimRuntimeCaches(runtimeDir)
	trimRuntimeCaches(linked)

	for _, name := range legacyRuntimeCacheDirectories {
		if _, err := os.Lstat(filepath.Join(runtimeDir, name)); !os.IsNotExist(err) {
			t.Fatalf("%s survived: %v", name, err)
		}
	}
	if _, err := os.Stat(keep); err != nil {
		t.Fatalf("canonical snapshot was removed: %v", err)
	}
	if _, err := os.Stat(protected); err != nil {
		t.Fatalf("a symlinked legacy name was followed: %v", err)
	}
}

// Unrelated files must never be removed; the directories hold other artifacts.
func TestTrimRuntimeCachesIgnoresForeignFiles(t *testing.T) {
	runtimeDir := t.TempDir()
	streamDir := filepath.Join(runtimeDir, "canonical-stream")
	if err := os.MkdirAll(streamDir, 0o700); err != nil {
		t.Fatal(err)
	}
	now := time.Now()
	for i := 0; i < localCanonicalCacheEntries+2; i++ {
		writeCacheFile(t, filepath.Join(streamDir, fmt.Sprintf("%032x.snap1", i)), 8, now.Add(-time.Duration(i)*time.Minute))
	}
	foreign := filepath.Join(streamDir, "notes.txt")
	writeCacheFile(t, foreign, 8, now.Add(-24*time.Hour))
	// A name that is not 32 hex characters is not a cache entry.
	badStem := filepath.Join(streamDir, "not-a-cache.snap1")
	writeCacheFile(t, badStem, 8, now.Add(-24*time.Hour))

	trimRuntimeCaches(runtimeDir)

	for _, path := range []string{foreign, badStem} {
		if _, err := os.Stat(path); err != nil {
			t.Fatalf("foreign file %s was removed: %v", filepath.Base(path), err)
		}
	}
}

// The per-ledger ceiling trims the oldest entries once the snapshots exceed it,
// and it never drops the newest snapshot.
func TestTrimRuntimeCachesEnforcesBudget(t *testing.T) {
	runtimeDir := t.TempDir()
	streamDir := filepath.Join(runtimeDir, "canonical-stream")
	if err := os.MkdirAll(streamDir, 0o700); err != nil {
		t.Fatal(err)
	}
	now := time.Now()
	// Each file is large enough that a couple of them exceed the ceiling.
	size := int(localRuntimeCacheBudget/3) + 1
	newestSnapshot := filepath.Join(streamDir, fmt.Sprintf("%032x.snap1", 0))
	writeCacheFile(t, newestSnapshot, size, now)
	writeCacheFile(t, filepath.Join(streamDir, fmt.Sprintf("%032x.snap1", 1)), size, now.Add(-time.Minute))
	writeCacheFile(t, filepath.Join(streamDir, fmt.Sprintf("%032x.snap1", 2)), size, now.Add(-2*time.Minute))

	trimRuntimeCaches(runtimeDir)

	total := int64(0)
	for _, dir := range []string{streamDir} {
		items, err := os.ReadDir(dir)
		if err != nil {
			t.Fatal(err)
		}
		for _, item := range items {
			info, err := item.Info()
			if err != nil {
				t.Fatal(err)
			}
			total += info.Size()
		}
	}
	if total > localRuntimeCacheBudget {
		t.Fatalf("cache still holds %d bytes, budget %d", total, localRuntimeCacheBudget)
	}
	if _, err := os.Stat(newestSnapshot); err != nil {
		t.Fatalf("newest snapshot must survive the budget trim: %v", err)
	}
}

// A missing runtime directory is normal (nothing loaded yet) and must not panic.
func TestTrimRuntimeCachesToleratesMissingDirectories(t *testing.T) {
	trimRuntimeCaches("")
	trimRuntimeCaches(filepath.Join(t.TempDir(), "absent"))
}
