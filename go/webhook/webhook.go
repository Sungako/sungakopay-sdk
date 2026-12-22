// Copyright 2026 Sungako Technologies
// SPDX-License-Identifier: Apache-2.0

// Package webhook verifies and parses SungakoPay webhook events.
//
//	http.HandleFunc("/webhooks/sungakopay", func(w http.ResponseWriter, r *http.Request) {
//		payload, _ := io.ReadAll(io.LimitReader(r.Body, 1<<20))
//		event, err := webhook.ConstructEvent(payload, r.Header, os.Getenv("SUNGAKOPAY_WEBHOOK_SECRET"))
//		if err != nil {
//			http.Error(w, "invalid signature", http.StatusBadRequest)
//			return
//		}
//		// Deduplicate by event.ID, then update your order.
//		w.WriteHeader(http.StatusOK)
//	})
//
// Verify the raw bytes exactly as received: parsing and re-encoding the JSON
// first changes the bytes and the signature will not match.
package webhook

import (
	"crypto/hmac"
	"crypto/sha256"
	"encoding/hex"
	"encoding/json"
	"errors"
	"fmt"
	"net/http"
	"strconv"
	"strings"
	"time"

	"github.com/Sungako/sungakopay-sdk/go/api"
)

// Headers sent with every delivery.
const (
	HeaderEventID   = "SungakoPay-Event-Id"
	HeaderEvent     = "SungakoPay-Event"
	HeaderTimestamp = "SungakoPay-Timestamp"
	HeaderSignature = "SungakoPay-Signature"
)

// DefaultTolerance is how far the delivery timestamp may be from now.
const DefaultTolerance = 5 * time.Minute

// Event types.
const (
	TransactionSucceeded = "transaction.succeeded"
	TransactionFailed    = "transaction.failed"
	Test                 = "webhook.test"
)

var (
	ErrMissingHeader    = errors.New("webhook: missing SungakoPay-Timestamp or SungakoPay-Signature header")
	ErrInvalidSignature = errors.New("webhook: signature does not match")
	ErrTimestamp        = errors.New("webhook: timestamp outside tolerance")
)

// Event is a verified delivery. Transaction is set for transaction events.
type Event struct {
	ID          string                  `json:"id"`
	Type        string                  `json:"type"`
	APIVersion  string                  `json:"apiVersion"`
	CreatedAt   time.Time               `json:"createdAt"`
	Environment string                  `json:"environment"`
	Test        bool                    `json:"test"`
	Transaction *api.WebhookTransaction `json:"-"`
	Raw         json.RawMessage         `json:"-"`
}

// Sign returns the SungakoPay-Signature value for a payload. Use it to build
// test deliveries for your own webhook handler.
func Sign(secret string, timestamp int64, payload []byte) string {
	mac := hmac.New(sha256.New, []byte(secret))
	fmt.Fprintf(mac, "%d.", timestamp)
	mac.Write(payload)
	return "v1=" + hex.EncodeToString(mac.Sum(nil))
}

// Verify checks a payload against its timestamp and signature headers. During
// secret rotation pass both the new and the old secret.
func Verify(payload []byte, timestamp, signature string, tolerance time.Duration, now time.Time, secrets ...string) error {
	if timestamp == "" || signature == "" {
		return ErrMissingHeader
	}
	ts, err := strconv.ParseInt(strings.TrimSpace(timestamp), 10, 64)
	if err != nil {
		return ErrTimestamp
	}
	if tolerance > 0 {
		skew := now.Sub(time.Unix(ts, 0))
		if skew > tolerance || skew < -tolerance {
			return ErrTimestamp
		}
	}
	for _, secret := range secrets {
		if secret == "" {
			continue
		}
		expected := Sign(secret, ts, payload)
		for _, candidate := range strings.Split(signature, ",") {
			if hmac.Equal([]byte(expected), []byte(strings.TrimSpace(candidate))) {
				return nil
			}
		}
	}
	return ErrInvalidSignature
}

// ConstructEvent verifies the delivery with DefaultTolerance and parses it.
func ConstructEvent(payload []byte, header http.Header, secrets ...string) (*Event, error) {
	if err := Verify(payload, header.Get(HeaderTimestamp), header.Get(HeaderSignature), DefaultTolerance, time.Now(), secrets...); err != nil {
		return nil, err
	}
	return Parse(payload)
}

// Parse decodes a payload that has already been verified.
func Parse(payload []byte) (*Event, error) {
	var e Event
	if err := json.Unmarshal(payload, &e); err != nil {
		return nil, fmt.Errorf("webhook: decode event: %w", err)
	}
	e.Raw = append(json.RawMessage(nil), payload...)
	if e.Type == TransactionSucceeded || e.Type == TransactionFailed {
		var body struct {
			Data struct {
				Transaction api.WebhookTransaction `json:"transaction"`
			} `json:"data"`
		}
		if err := json.Unmarshal(payload, &body); err != nil {
			return nil, fmt.Errorf("webhook: decode transaction: %w", err)
		}
		e.Transaction = &body.Data.Transaction
	}
	return &e, nil
}
