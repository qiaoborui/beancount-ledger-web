package app

import (
	"os"
	"path/filepath"
	"strings"
	"testing"
)

// The assistant's runtime directories hold thousands of files Go never opens.
// They are neither scanned per request nor copied into a staged runtime, while
// the runtime's own files, and the assistant directory entries themselves,
// stay strict.
func TestLocalRuntimeSkipsAssistantDirectories(t *testing.T) {
	input := localTestRequest(t)
	runtime := input.RuntimeRoot
	elsewhere := t.TempDir()
	for _, name := range []string{"agent", "agent-history", "agent-attachments", "agent-artifacts", "agent-memory", "agent-sync"} {
		mustWrite(t, filepath.Join(runtime, name, "draft", "workspace", "main.bean"), "; draft\n")
		// A link inside an assistant directory is the assistant's business.
		if err := os.Symlink(elsewhere, filepath.Join(runtime, name, "draft", "link")); err != nil {
			t.Fatal(err)
		}
	}
	mustWrite(t, filepath.Join(runtime, "receipt.json"), "{}")
	if _, err := localConfig(input); err != nil {
		t.Fatalf("assistant files rejected the runtime: %v", err)
	}

	destination := filepath.Join(t.TempDir(), "staged-runtime")
	if err := copyLocalRuntime(runtime, destination); err != nil {
		t.Fatal(err)
	}
	entries, err := os.ReadDir(destination)
	if err != nil {
		t.Fatal(err)
	}
	var copied []string
	for _, entry := range entries {
		copied = append(copied, entry.Name())
	}
	if strings.Join(copied, ",") != "receipt.json" {
		t.Fatalf("staged runtime holds %v, want only receipt.json", copied)
	}

	// Elsewhere in the runtime a link is still rejected...
	link := filepath.Join(runtime, "imports", "link")
	if err := os.MkdirAll(filepath.Dir(link), 0o700); err != nil {
		t.Fatal(err)
	}
	if err := os.Symlink(elsewhere, link); err != nil {
		t.Fatal(err)
	}
	if _, err := localConfig(input); err == nil {
		t.Fatal("symlink in runtime accepted")
	}
	if err := os.Remove(link); err != nil {
		t.Fatal(err)
	}
	// ...as is a link, or a nested directory, that only borrows an assistant
	// directory's name.
	if err := os.RemoveAll(filepath.Join(runtime, "agent")); err != nil {
		t.Fatal(err)
	}
	if err := os.Symlink(elsewhere, filepath.Join(runtime, "agent")); err != nil {
		t.Fatal(err)
	}
	if _, err := localConfig(input); err == nil {
		t.Fatal("symlinked assistant directory accepted")
	}
	if err := copyLocalRuntime(runtime, filepath.Join(t.TempDir(), "again")); err == nil {
		t.Fatal("symlinked assistant directory copied")
	}
	if err := os.Remove(filepath.Join(runtime, "agent")); err != nil {
		t.Fatal(err)
	}
	nested := filepath.Join(runtime, "imports", "agent")
	if err := os.MkdirAll(nested, 0o700); err != nil {
		t.Fatal(err)
	}
	if err := os.Symlink(elsewhere, filepath.Join(nested, "link")); err != nil {
		t.Fatal(err)
	}
	if _, err := localConfig(input); err == nil {
		t.Fatal("nested agent directory skipped")
	}
}

// A plain include no longer goes through filepath.Glob, but a missing file
// reports the same error.
func TestLocalSourceMissingPlainIncludeError(t *testing.T) {
	input := localTestRequest(t)
	mustWrite(t, filepath.Join(input.WorkspaceRoot, "main.bean"), "include \"missing/file.bean\"\n")
	cfg, err := localConfig(input)
	if err != nil {
		t.Fatal(err)
	}
	if _, err := ledgerVersion(cfg); err == nil || err.Error() != "ledger include has no matching files: missing/file.bean" {
		t.Fatalf("err = %v", err)
	}
}
