//go:build !(darwin && cgo)

package app

import (
	"crypto/sha256"
	"hash"
)

func platformSHA256Sum(data []byte) [32]byte { return sha256.Sum256(data) }

func newPlatformSHA256() hash.Hash { return sha256.New() }
