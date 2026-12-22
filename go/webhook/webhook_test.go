// Copyright 2026 Sungako Technologies
// SPDX-License-Identifier: Apache-2.0

package webhook

import (
	"net/http"
	"strconv"
	"testing"
	"time"
)

const payload = `{"id":"evt_1","type":"transaction.succeeded","apiVersion":"2026-08-25","createdAt":"2026-08-20T10:31:02.123456Z","environment":"sandbox","data":{"transaction":{"id":"0198fce3-2b1d-7c49-b04d-2b37a4cc6500","reference":"INV-1","transactionType":"collection","status":"successful","amount":"250.00","currencyCode":"ZMW","paymentRail":{"id":3,"code":"airtel","name":"Airtel"},"platformFee":"2.50","createdAt":"2026-08-20T10:30:00Z","updatedAt":"2026-08-20T10:31:02Z"}}}`

func headers(secret string, ts int64) http.Header {
	h := http.Header{}
	h.Set(HeaderTimestamp, strconv.FormatInt(ts, 10))
	h.Set(HeaderSignature, Sign(secret, ts, []byte(payload)))
	return h
}

func TestConstructEventParsesTransaction(t *testing.T) {
	e, err := ConstructEvent([]byte(payload), headers("whsec_a", time.Now().Unix()), "whsec_a")
	if err != nil {
		t.Fatal(err)
	}
	if e.Type != TransactionSucceeded || e.Transaction == nil || e.Transaction.Amount != "250.00" || e.Transaction.Reference != "INV-1" {
		t.Fatalf("unexpected event %+v", e)
	}
}

func TestRotationAcceptsEitherSecret(t *testing.T) {
	if _, err := ConstructEvent([]byte(payload), headers("whsec_old", time.Now().Unix()), "whsec_new", "whsec_old"); err != nil {
		t.Fatal(err)
	}
}

func TestRejectsStaleAndForged(t *testing.T) {
	if _, err := ConstructEvent([]byte(payload), headers("whsec_a", time.Now().Add(-10*time.Minute).Unix()), "whsec_a"); err != ErrTimestamp {
		t.Fatalf("stale delivery: %v", err)
	}
	if _, err := ConstructEvent([]byte(payload), headers("whsec_b", time.Now().Unix()), "whsec_a"); err != ErrInvalidSignature {
		t.Fatalf("forged delivery: %v", err)
	}
	if _, err := ConstructEvent([]byte(payload), http.Header{}, "whsec_a"); err != ErrMissingHeader {
		t.Fatalf("missing headers: %v", err)
	}
}
