package app

import (
	"os"
	"path/filepath"
	"reflect"
	"testing"
	"time"
)

// Reading includes ahead must not change what the source walk returns: the
// lines, file stats and version match a walk that reads every file itself.
func TestLocalSourcePrefetchKeepsWalkResults(t *testing.T) {
	input := localTestRequest(t)
	cfg, err := localConfig(input)
	if err != nil {
		t.Fatal(err)
	}
	clearMemo := func() {
		localSourceMemo.Lock()
		localSourceMemo.entries = nil
		localSourceMemo.Unlock()
	}
	clearMemo()
	lines, stats, err := walkLocalLedgerSource(cfg, true)
	if err != nil {
		t.Fatal(err)
	}
	clearMemo()
	version, err := ledgerVersion(cfg)
	if err != nil {
		t.Fatal(err)
	}
	reference, err := ReadLedgerLines(mainBeanPath(cfg), map[string]bool{})
	if err != nil {
		t.Fatal(err)
	}
	if !reflect.DeepEqual(lines, reference) {
		t.Fatal("walk lines differ from ReadLedgerLines")
	}
	// The non-local path hashes the same files without any read-ahead.
	plain := cfg
	plain.localTransport = false
	want, err := ledgerVersion(plain)
	if err != nil {
		t.Fatal(err)
	}
	if version.Version != want.Version || len(stats) != want.FileCount {
		t.Fatalf("version %s over %d files, want %s over %d", version.Version, len(stats), want.Version, want.FileCount)
	}
}

// A prefetched read is used only for the exact file the walk stats.
func TestLocalSourcePrefetchRejectsChangedFiles(t *testing.T) {
	root := t.TempDir()
	path := filepath.Join(root, "a.bean")
	mustWrite(t, path, "; before\n")
	prefetch := newLocalSourcePrefetch(root)
	prefetch.start(path)
	info, err := os.Lstat(path)
	if err != nil {
		t.Fatal(err)
	}
	key, ok := localSourceMemoKeyFor(path, info)
	if !ok {
		t.Skip("no stat identity on this platform")
	}
	if raw, ok := prefetch.take(path, key); !ok || string(raw) != "; before\n" {
		t.Fatalf("unchanged file: %q %v", raw, ok)
	}

	prefetch.start(filepath.Join(root, "b.bean")) // never created
	if _, ok := prefetch.take(filepath.Join(root, "b.bean"), key); ok {
		t.Fatal("missing file prefetched")
	}

	prefetch = newLocalSourcePrefetch(root)
	prefetch.start(path)
	<-prefetch.files[path].done
	// Rewritten after the read-ahead: same size, but a new mtime and ctime.
	time.Sleep(10 * time.Millisecond)
	mustWrite(t, path, "; after!\n")
	info, err = os.Lstat(path)
	if err != nil {
		t.Fatal(err)
	}
	changed, _ := localSourceMemoKeyFor(path, info)
	if raw, ok := prefetch.take(path, changed); ok {
		t.Fatalf("stale read-ahead used: %q", raw)
	}
}

// Includes that leave the workspace are never read ahead; the walk rejects them.
func TestLocalSourcePrefetchStaysInWorkspace(t *testing.T) {
	parent := t.TempDir()
	root := filepath.Join(parent, "workspace")
	mustWrite(t, filepath.Join(parent, "outside.bean"), "; outside\n")
	mustWrite(t, filepath.Join(root, "inside.bean"), "; inside\n")
	prefetch := newLocalSourcePrefetch(root)
	prefetch.includes(filepath.Join(root, "main.bean"), []byte(
		"include \"../outside.bean\"\ninclude \""+filepath.Join(parent, "outside.bean")+"\"\ninclude \"inside.bean\"\ninclude \"*.bean\"\n"))
	var started []string
	for path := range prefetch.files {
		started = append(started, path)
	}
	if !reflect.DeepEqual(started, []string{filepath.Join(root, "inside.bean")}) {
		t.Fatalf("read ahead %v", started)
	}
}
