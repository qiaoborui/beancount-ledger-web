package app

import (
	"bytes"
	"io"
	"io/fs"
	"os"
	"path/filepath"
	"strings"
	"sync"
)

// Reading a ledger's included files ahead of the source walk.
//
// The walk visits files one at a time, and on iOS each read is mostly system
// call latency: a staged tree, whose files are all fresh copies the memo has
// not seen, took 60 to 100 ms for 285 files on an iPhone 16 Pro. Once a file
// has been read, its plain include targets are read here by a few goroutines
// while the walk carries on.
//
// The walk itself is unchanged: it still stats every file, makes every check
// and reports every error in the same order. It takes a prefetched read only
// when the file's identity after that read (device, inode, size, mtime, ctime)
// equals the identity the walk's own Lstat saw, and the read has exactly that
// size; otherwise it reads the file itself as before.

const (
	localSourcePrefetchWorkers = 8
	// Prefetched bytes held at once; the walk itself rejects more than 64 MiB.
	localSourcePrefetchBudget = 64 << 20
)

type localSourcePrefetched struct {
	done chan struct{}
	raw  []byte
	key  localSourceMemoKey
	ok   bool
}

type localSourcePrefetch struct {
	root   string
	mu     sync.Mutex
	files  map[string]*localSourcePrefetched
	slots  chan struct{}
	budget int64
}

// newLocalSourcePrefetch reads ahead only inside root, the workspace the walk
// is confined to; the walk rejects any include outside it before reading.
func newLocalSourcePrefetch(root string) *localSourcePrefetch {
	return &localSourcePrefetch{root: root, files: map[string]*localSourcePrefetched{},
		slots: make(chan struct{}, localSourcePrefetchWorkers), budget: localSourcePrefetchBudget}
}

// includes starts reading the plain include targets named in raw, the content
// of the file at full. Glob includes are left to the walk.
func (p *localSourcePrefetch) includes(full string, raw []byte) {
	if p == nil || !bytes.Contains(raw, []byte("include")) {
		return
	}
	directory := filepath.Dir(full)
	for line := range strings.SplitSeq(string(raw), "\n") {
		match := includeRe.FindStringSubmatch(strings.TrimSpace(strings.TrimSuffix(line, "\r")))
		if match == nil || filepath.IsAbs(match[1]) {
			continue
		}
		path := filepath.Join(directory, match[1])
		relative, err := filepath.Rel(p.root, path)
		if err != nil || !fs.ValidPath(filepath.ToSlash(relative)) || strings.ContainsAny(path, `*?[\`) {
			continue
		}
		p.start(path)
	}
}

func (p *localSourcePrefetch) start(path string) {
	p.mu.Lock()
	if _, exists := p.files[path]; exists {
		p.mu.Unlock()
		return
	}
	file := &localSourcePrefetched{done: make(chan struct{})}
	p.files[path] = file
	p.mu.Unlock()
	go func() {
		defer close(file.done)
		p.slots <- struct{}{}
		defer func() { <-p.slots }()
		file.raw, file.key, file.ok = p.read(path)
	}()
}

func (p *localSourcePrefetch) read(path string) ([]byte, localSourceMemoKey, bool) {
	info, err := os.Lstat(path)
	if err != nil || !info.Mode().IsRegular() || info.Size() > 8<<20 {
		return nil, localSourceMemoKey{}, false
	}
	p.mu.Lock()
	if p.budget < info.Size() {
		p.mu.Unlock()
		return nil, localSourceMemoKey{}, false
	}
	p.budget -= info.Size()
	p.mu.Unlock()
	file, err := os.Open(path)
	if err != nil {
		return nil, localSourceMemoKey{}, false
	}
	defer file.Close()
	raw, err := io.ReadAll(io.LimitReader(file, info.Size()+1))
	if err != nil {
		return nil, localSourceMemoKey{}, false
	}
	after, err := file.Stat()
	if err != nil || !after.Mode().IsRegular() || int64(len(raw)) != after.Size() {
		return nil, localSourceMemoKey{}, false
	}
	key, ok := localSourceMemoKeyFor(path, after)
	return raw, key, ok
}

// take returns the prefetched content of full when it was read from exactly
// the file the walk's Lstat identified as want.
func (p *localSourcePrefetch) take(full string, want localSourceMemoKey) ([]byte, bool) {
	if p == nil {
		return nil, false
	}
	p.mu.Lock()
	file, exists := p.files[full]
	p.mu.Unlock()
	if !exists {
		return nil, false
	}
	<-file.done
	if !file.ok || file.key != want || int64(len(file.raw)) != want.size {
		return nil, false
	}
	raw := file.raw
	file.raw = nil
	return raw, true
}
