package app

import "hash"

// SHA-256 for the local (embedded) engine's hot paths: the canonical stream
// digest, ledger source content hashes and snapshot checksums.
//
// Go only enables its ARMv8 SHA-256 instructions after CPU feature detection,
// and on iOS it detects none, so crypto/sha256 runs its portable code there:
// hashing the 4 MB stream of a real ledger took about 12 ms on an iPhone 16
// Pro. On Darwin with cgo these use CommonCrypto, which uses the hardware. The
// digests are the same SHA-256 either way.

// localSHA256Sum returns the SHA-256 digest of data.
func localSHA256Sum(data []byte) [32]byte {
	return platformSHA256Sum(data)
}

// newLocalSHA256 returns a streaming SHA-256 hash.
func newLocalSHA256() hash.Hash {
	return newPlatformSHA256()
}
