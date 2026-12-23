package mobilegit

import (
	"bytes"
	"os"
	"path/filepath"
	"testing"

	git "github.com/go-git/go-git/v5"
)

// Attachments are pushed and pulled byte for byte, under Unicode names.
func TestBinaryAttachmentSurvivesPushFetchAndExport(t *testing.T) {
	root := t.TempDir()
	remote := filepath.Join(root, "remote.git")
	if _, err := git.PlainInit(remote, true); err != nil {
		t.Fatal(err)
	}
	content := make([]byte, 0, 3<<20)
	for index := range 3 << 20 {
		content = append(content, byte(index*7+index>>8))
	}
	name := "documents/Expenses/Home/2026-10-18.搬家发票.pdf"
	source, target := filepath.Join(root, "source"), filepath.Join(root, "target")
	write(t, source, "main.bean", "; main\n")
	write(t, source, name, string(content))
	pushCache, fetchCache := filepath.Join(root, "push"), filepath.Join(root, "fetch")
	commit := localCommit(t, pushCache, source, "")
	push := request{Operation: "push", StorageRoot: pushCache, URL: fileRemote(remote), Branch: "main", Commit: commit,
		ExpectedRemoteHead: ptr(""), Username: "ephemeral-user", Password: "ephemeral-token-never-persist"}
	call(t, push)
	fetch := push
	fetch.Operation, fetch.StorageRoot = "fetch", fetchCache
	call(t, fetch)
	call(t, request{Operation: "export", StorageRoot: fetchCache, Commit: commit, Directory: target})
	got, err := os.ReadFile(filepath.Join(target, filepath.FromSlash(name)))
	if err != nil || !bytes.Equal(got, content) {
		t.Fatalf("attachment changed in transit: %d of %d bytes, %v", len(got), len(content), err)
	}
}
