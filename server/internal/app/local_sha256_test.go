package app

import (
	"bytes"
	"crypto/sha256"
	"math/rand"
	"testing"
)

// The platform SHA-256 must produce crypto/sha256's digests for every input
// size and every way the input is split across writes, including writes that
// straddle and exceed the internal buffer.
func TestLocalSHA256MatchesCryptoSHA256(t *testing.T) {
	random := rand.New(rand.NewSource(1))
	sizes := []int{0, 1, 55, 56, 63, 64, 65, commonSHA256TestChunk - 1, commonSHA256TestChunk,
		commonSHA256TestChunk + 1, 3*commonSHA256TestChunk + 17, 5 << 20}
	for _, size := range sizes {
		data := make([]byte, size)
		random.Read(data)
		want := sha256.Sum256(data)
		if got := localSHA256Sum(data); got != want {
			t.Fatalf("Sum size %d: got %x want %x", size, got, want)
		}
		for _, step := range []int{1, 7, 100, 4096, commonSHA256TestChunk - 3, commonSHA256TestChunk + 5, size + 1} {
			if size > 1<<20 && step < 100 {
				continue
			}
			digest := newLocalSHA256()
			for rest := data; len(rest) > 0; {
				n := min(len(rest), 1+random.Intn(step))
				if written, err := digest.Write(rest[:n]); err != nil || written != n {
					t.Fatalf("Write = %d, %v", written, err)
				}
				rest = rest[n:]
			}
			// Sum must not disturb the running state.
			if first, second := digest.Sum(nil), digest.Sum([]byte{9}); !bytes.Equal(first, want[:]) || !bytes.Equal(second[1:], want[:]) || second[0] != 9 {
				t.Fatalf("size %d step %d: got %x want %x", size, step, first, want)
			}
			digest.Write([]byte("more"))
			if got, more := digest.Sum(nil), sha256.Sum256(append(append([]byte(nil), data...), "more"...)); !bytes.Equal(got, more[:]) {
				t.Fatalf("size %d step %d: write after Sum diverged", size, step)
			}
			digest.Reset()
			digest.Write(data)
			if got := digest.Sum(nil); !bytes.Equal(got, want[:]) {
				t.Fatalf("size %d: Reset left state behind", size)
			}
			if digest.Size() != sha256.Size || digest.BlockSize() != sha256.BlockSize {
				t.Fatalf("Size/BlockSize = %d/%d", digest.Size(), digest.BlockSize())
			}
		}
	}
}

// Larger than the CommonCrypto write buffer, so the cases above cross it.
const commonSHA256TestChunk = 64 << 10
