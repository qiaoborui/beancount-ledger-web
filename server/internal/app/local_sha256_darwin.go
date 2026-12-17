//go:build darwin && cgo

package app

/*
#include <CommonCrypto/CommonDigest.h>
*/
import "C"

import (
	"hash"
	"unsafe"
)

// commonCryptoChunk bounds one CC_SHA256_Update call, whose length is a
// 32-bit CC_LONG. Writes are buffered up to the same size so that a stream
// hashed one short line at a time still costs few cgo calls.
const commonCryptoChunk = 64 << 10

type commonCryptoSHA256 struct {
	ctx    C.CC_SHA256_CTX
	buffer []byte
}

func platformSHA256Sum(data []byte) [32]byte {
	var ctx C.CC_SHA256_CTX
	C.CC_SHA256_Init(&ctx)
	commonCryptoUpdate(&ctx, data)
	var sum [32]byte
	C.CC_SHA256_Final((*C.uchar)(unsafe.Pointer(&sum[0])), &ctx)
	return sum
}

func newPlatformSHA256() hash.Hash {
	h := &commonCryptoSHA256{buffer: make([]byte, 0, commonCryptoChunk)}
	h.Reset()
	return h
}

func commonCryptoUpdate(ctx *C.CC_SHA256_CTX, data []byte) {
	for len(data) > 0 {
		n := min(len(data), commonCryptoChunk)
		C.CC_SHA256_Update(ctx, unsafe.Pointer(&data[0]), C.CC_LONG(n))
		data = data[n:]
	}
}

func (h *commonCryptoSHA256) flush() {
	commonCryptoUpdate(&h.ctx, h.buffer)
	h.buffer = h.buffer[:0]
}

func (h *commonCryptoSHA256) Write(p []byte) (int, error) {
	n := len(p)
	if len(h.buffer)+len(p) > cap(h.buffer) {
		h.flush()
		if len(p) >= cap(h.buffer) {
			commonCryptoUpdate(&h.ctx, p)
			return n, nil
		}
	}
	h.buffer = append(h.buffer, p...)
	return n, nil
}

// Sum appends the digest of everything written so far without changing it.
func (h *commonCryptoSHA256) Sum(b []byte) []byte {
	h.flush()
	ctx := h.ctx
	var sum [32]byte
	C.CC_SHA256_Final((*C.uchar)(unsafe.Pointer(&sum[0])), &ctx)
	return append(b, sum[:]...)
}

func (h *commonCryptoSHA256) Reset() {
	h.buffer = h.buffer[:0]
	C.CC_SHA256_Init(&h.ctx)
}

func (h *commonCryptoSHA256) Size() int { return C.CC_SHA256_DIGEST_LENGTH }

func (h *commonCryptoSHA256) BlockSize() int { return C.CC_SHA256_BLOCK_BYTES }
