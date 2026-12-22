// Copyright 2026 Sungako Technologies
// SPDX-License-Identifier: Apache-2.0

package sungakopay

import (
	"crypto/hmac"
	"crypto/rand"
	"crypto/sha256"
	"encoding/hex"
	"fmt"
	"strconv"
	"strings"
	"time"
)

// CanonicalRequest returns the string SungakoPay signs for an API-client
// request: METHOD, PATH, TIMESTAMP, NONCE and BODY joined by "\n".
//
// path is the URL path as sent, including the /v1.0.0 base path and without
// the query string. body is the exact bytes sent, or empty.
func CanonicalRequest(method, path, timestamp, nonce string, body []byte) string {
	var b strings.Builder
	b.Grow(len(method) + len(path) + len(timestamp) + len(nonce) + len(body) + 4)
	b.WriteString(strings.ToUpper(method))
	b.WriteByte('\n')
	b.WriteString(path)
	b.WriteByte('\n')
	b.WriteString(timestamp)
	b.WriteByte('\n')
	b.WriteString(nonce)
	b.WriteByte('\n')
	b.Write(body)
	return b.String()
}

// Sign returns the lowercase hex HMAC-SHA256 of a canonical request.
func Sign(secret, canonicalRequest string) string {
	mac := hmac.New(sha256.New, []byte(secret))
	mac.Write([]byte(canonicalRequest))
	return hex.EncodeToString(mac.Sum(nil))
}

// SignedHeaders returns the authentication headers for one request. A new
// nonce and timestamp must be used for every attempt, including retries: the
// API rejects a reused nonce.
func SignedHeaders(apiKey, secret, method, path string, body []byte, now time.Time, nonce string) map[string]string {
	timestamp := strconv.FormatInt(now.Unix(), 10)
	return map[string]string{
		"X-Api-Key":   apiKey,
		"X-Timestamp": timestamp,
		"X-Nonce":     nonce,
		"X-Signature": Sign(secret, CanonicalRequest(method, path, timestamp, nonce, body)),
	}
}

// newNonce returns a random UUID version 4.
func newNonce() (string, error) {
	var b [16]byte
	if _, err := rand.Read(b[:]); err != nil {
		return "", fmt.Errorf("sungakopay: generate nonce: %w", err)
	}
	b[6] = (b[6] & 0x0f) | 0x40
	b[8] = (b[8] & 0x3f) | 0x80
	return fmt.Sprintf("%x-%x-%x-%x-%x", b[0:4], b[4:6], b[6:8], b[8:10], b[10:16]), nil
}
