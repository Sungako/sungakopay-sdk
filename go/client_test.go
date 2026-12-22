// Copyright 2026 Sungako Technologies
// SPDX-License-Identifier: Apache-2.0

package sungakopay

import (
	"context"
	"crypto/hmac"
	"crypto/sha256"
	"encoding/hex"
	"errors"
	"io"
	"net/http"
	"net/http/httptest"
	"strings"
	"sync"
	"testing"
	"time"
)

const (
	testKey    = "ak_test_123"
	testSecret = "sk_test_456"
)

// fakeAPI verifies signatures the way auth/middleware/hmacHandler.go does,
// independently of the SDK's signing code, and records each attempt.
type fakeAPI struct {
	mu       sync.Mutex
	nonces   []string
	handlers map[string]func(w http.ResponseWriter, r *http.Request, body []byte)
}

func (f *fakeAPI) ServeHTTP(w http.ResponseWriter, r *http.Request) {
	body, _ := io.ReadAll(r.Body)
	ts, nonce := r.Header.Get("X-Timestamp"), r.Header.Get("X-Nonce")
	mac := hmac.New(sha256.New, []byte(testSecret))
	mac.Write([]byte(r.Method + "\n" + r.URL.Path + "\n" + ts + "\n" + nonce + "\n" + string(body)))
	f.mu.Lock()
	for _, seen := range f.nonces {
		if seen == nonce {
			f.mu.Unlock()
			writeJSON(w, 401, `{"success":false,"code":"AUTHENTICATION_FAILED","message":"replayed nonce","traceId":"t-replay"}`)
			return
		}
	}
	f.nonces = append(f.nonces, nonce)
	f.mu.Unlock()
	if r.Header.Get("X-Api-Key") != testKey || !hmac.Equal([]byte(hex.EncodeToString(mac.Sum(nil))), []byte(r.Header.Get("X-Signature"))) {
		writeJSON(w, 401, `{"success":false,"code":"AUTHENTICATION_FAILED","message":"Authentication failed","traceId":"t-auth"}`)
		return
	}
	h, ok := f.handlers[r.Method+" "+r.URL.Path]
	if !ok {
		writeJSON(w, 404, `{"success":false,"code":"NOT_FOUND","message":"not found","traceId":"t-404"}`)
		return
	}
	h(w, r, body)
}

func writeJSON(w http.ResponseWriter, status int, body string) {
	w.Header().Set("Content-Type", "application/json")
	w.WriteHeader(status)
	_, _ = io.WriteString(w, body)
}

const txJSON = `{"id":"0198fce3-2b1d-7c49-b04d-2b37a4cc6500","reference":"INV-1","status":"%s","statusId":3,"transactionType":"collection","amount":"250.00","currencyCode":"ZMW","paymentRail":{"id":3,"code":"airtel","name":"Airtel"},"platformFee":"2.50","createdAt":"2026-08-20T10:30:00Z"}`

func envelope(data string) string {
	return `{"timestamp":"2026-08-20T10:30:00Z","success":true,"code":"SUCCESS","message":"ok","traceId":"t-1","data":` + data + `}`
}

func newTestClient(t *testing.T, f *fakeAPI) *Client {
	t.Helper()
	srv := httptest.NewServer(f)
	t.Cleanup(srv.Close)
	c, err := NewClient(Config{APIKey: testKey, APISecret: testSecret, BaseURL: srv.URL + "/v1.0.0"})
	if err != nil {
		t.Fatal(err)
	}
	c.doer.sleep = func(context.Context, time.Duration) error { return nil }
	return c
}

func TestCollectSignsAndUnwraps(t *testing.T) {
	var got string
	f := &fakeAPI{handlers: map[string]func(http.ResponseWriter, *http.Request, []byte){
		"POST /v1.0.0/transactions/collection": func(w http.ResponseWriter, r *http.Request, body []byte) {
			got = string(body)
			if !strings.HasPrefix(r.Header.Get("User-Agent"), "sungakopay-go/") {
				t.Errorf("user agent %q", r.Header.Get("User-Agent"))
			}
			writeJSON(w, 200, envelope(strings.Replace(txJSON, "%s", "pending", 1)))
		},
	}}
	c := newTestClient(t, f)
	tx, err := c.Transactions.Collect(context.Background(), CollectionRequest{
		Amount: "250.00", CurrencyCode: "ZMW", PaymentRailId: 3, PartyIdentifier: String("260977123456"), Reference: "INV-1",
	})
	if err != nil {
		t.Fatal(err)
	}
	if tx.Status != StatusPending || tx.Amount != "250.00" || tx.PaymentRail.Code != "airtel" {
		t.Fatalf("unexpected transaction %+v", tx)
	}
	if !strings.Contains(got, `"amount":"250.00"`) {
		t.Fatalf("amount must be sent as a decimal string, body %s", got)
	}
}

func TestErrorEnvelope(t *testing.T) {
	f := &fakeAPI{handlers: map[string]func(http.ResponseWriter, *http.Request, []byte){
		"POST /v1.0.0/transactions/collection": func(w http.ResponseWriter, r *http.Request, _ []byte) {
			writeJSON(w, 409, `{"success":false,"code":"DUPLICATE_TRANSACTION","message":"Transaction already exists","traceId":"t-dup"}`)
		},
	}}
	_, err := newTestClient(t, f).Transactions.Collect(context.Background(), CollectionRequest{Amount: "1.00", CurrencyCode: "ZMW", PaymentRailId: 3, Reference: "INV-1"})
	var apiErr *Error
	if !errors.As(err, &apiErr) || apiErr.TraceID != "t-dup" || !IsDuplicate(err) {
		t.Fatalf("got %v", err)
	}
}

func TestGetRetriesWithFreshNonce(t *testing.T) {
	calls := 0
	f := &fakeAPI{handlers: map[string]func(http.ResponseWriter, *http.Request, []byte){
		"GET /v1.0.0/transactions/abc": func(w http.ResponseWriter, r *http.Request, _ []byte) {
			calls++
			if calls == 1 {
				writeJSON(w, 503, `{"success":false,"code":"SERVICE_UNAVAILABLE","message":"try later","traceId":"t-503"}`)
				return
			}
			writeJSON(w, 200, envelope(strings.Replace(txJSON, "%s", "successful", 1)))
		},
	}}
	tx, err := newTestClient(t, f).Transactions.Get(context.Background(), "abc")
	if err != nil || tx.Status != StatusSuccessful || calls != 2 {
		t.Fatalf("tx=%v err=%v calls=%d", tx, err, calls)
	}
	if len(f.nonces) != 2 || f.nonces[0] == f.nonces[1] {
		t.Fatalf("each attempt needs its own nonce: %v", f.nonces)
	}
}

func TestPaymentPostIsNeverRetried(t *testing.T) {
	calls := 0
	f := &fakeAPI{handlers: map[string]func(http.ResponseWriter, *http.Request, []byte){
		"POST /v1.0.0/transactions/disbursement": func(w http.ResponseWriter, r *http.Request, _ []byte) {
			calls++
			writeJSON(w, 503, `{"success":false,"code":"SERVICE_UNAVAILABLE","message":"try later","traceId":"t-503"}`)
		},
	}}
	_, err := newTestClient(t, f).Transactions.Disburse(context.Background(), DisbursementRequest{Amount: "5.00", CurrencyCode: "ZMW", PaymentRailId: 3, PartyIdentifier: "260961234567", Reference: "P-1"})
	if err == nil || calls != 1 {
		t.Fatalf("err=%v calls=%d; a payment POST must reach the server once", err, calls)
	}
}

func TestQueryStringIsNotSigned(t *testing.T) {
	f := &fakeAPI{handlers: map[string]func(http.ResponseWriter, *http.Request, []byte){
		"GET /v1.0.0/transactions": func(w http.ResponseWriter, r *http.Request, _ []byte) {
			if r.URL.RawQuery == "" {
				t.Error("expected query parameters")
			}
			writeJSON(w, 200, `{"success":true,"code":"SUCCESS","message":"ok","traceId":"t","timestamp":"x","data":[],"meta":{"pagination":{"page":2,"perPage":50,"total":0,"totalPages":0}}}`)
		},
	}}
	page, err := newTestClient(t, f).Transactions.List(context.Background(), &ListTransactionsParams{Page: Int(2), Limit: Int(50)})
	if err != nil || page.Pagination.Page != 2 {
		t.Fatalf("page=%+v err=%v", page, err)
	}
}

func TestWaitForFinal(t *testing.T) {
	calls := 0
	f := &fakeAPI{handlers: map[string]func(http.ResponseWriter, *http.Request, []byte){
		"GET /v1.0.0/transactions/abc": func(w http.ResponseWriter, r *http.Request, _ []byte) {
			calls++
			status := "processing"
			if calls == 3 {
				status = "failed"
			}
			writeJSON(w, 200, envelope(strings.Replace(txJSON, "%s", status, 1)))
		},
	}}
	tx, err := newTestClient(t, f).Transactions.WaitForFinal(context.Background(), "abc", WaitOptions{Interval: time.Millisecond, MaxInterval: time.Millisecond})
	if err != nil || tx.Status != StatusFailed || calls != 3 {
		t.Fatalf("tx=%v err=%v calls=%d", tx, err, calls)
	}
}

func TestConfigValidation(t *testing.T) {
	if _, err := NewClient(Config{APIKey: "k", APISecret: "s"}); err == nil {
		t.Fatal("missing environment must be rejected")
	}
	if _, err := NewClient(Config{Environment: Sandbox}); err == nil {
		t.Fatal("missing credentials must be rejected")
	}
}

func TestFindByReference(t *testing.T) {
	f := &fakeAPI{handlers: map[string]func(http.ResponseWriter, *http.Request, []byte){
		"GET /v1.0.0/transactions": func(w http.ResponseWriter, r *http.Request, _ []byte) {
			ref := r.URL.Query().Get("reference")
			data := "[]"
			switch ref {
			case "INV-1":
				data = "[" + strings.Replace(txJSON, "%s", "pending", 1) + "]"
			case " inv-1 ":
				// The API matches ignoring case and surrounding spaces and
				// returns the reference as it was stored.
				data = "[" + strings.Replace(txJSON, "%s", "pending", 1) + "]"
			case "INV-1,OTHER":
				// A comma makes the API return several references.
				data = "[" + strings.Replace(txJSON, "%s", "pending", 1) + "]"
			}
			writeJSON(w, 200, `{"success":true,"code":"SUCCESS","message":"ok","traceId":"t","timestamp":"x","data":`+data+`,"meta":{"pagination":{"page":1,"perPage":10,"total":1,"totalPages":1}}}`)
		},
	}}
	c := newTestClient(t, f)
	tx, err := c.Transactions.FindByReference(context.Background(), "INV-1")
	if err != nil || tx.Reference != "INV-1" {
		t.Fatalf("tx=%v err=%v", tx, err)
	}
	if tx, err := c.Transactions.FindByReference(context.Background(), " inv-1 "); err != nil || tx.Reference != "INV-1" {
		t.Fatalf("case and surrounding spaces must be ignored: tx=%v err=%v", tx, err)
	}
	if _, err := c.Transactions.FindByReference(context.Background(), "NEVER-SENT"); !errors.Is(err, ErrTransactionNotFound) {
		t.Fatalf("missing reference: %v", err)
	}
	if _, err := c.Transactions.FindByReference(context.Background(), "INV-1,OTHER"); !errors.Is(err, ErrTransactionNotFound) {
		t.Fatalf("only an exact match may be returned: %v", err)
	}
}

func TestWaitForFinalIsBounded(t *testing.T) {
	f := &fakeAPI{handlers: map[string]func(http.ResponseWriter, *http.Request, []byte){
		"GET /v1.0.0/transactions/abc": func(w http.ResponseWriter, r *http.Request, _ []byte) {
			writeJSON(w, 200, envelope(strings.Replace(txJSON, "%s", "processing", 1)))
		},
	}}
	start := time.Now()
	tx, err := newTestClient(t, f).Transactions.WaitForFinal(context.Background(), "abc", WaitOptions{Interval: time.Millisecond, MaxInterval: 5 * time.Millisecond, Timeout: 50 * time.Millisecond})
	if !errors.Is(err, ErrNotFinal) || tx == nil || tx.Status != StatusProcessing {
		t.Fatalf("tx=%v err=%v", tx, err)
	}
	if time.Since(start) > 2*time.Second {
		t.Fatal("WaitForFinal ignored its timeout")
	}
}

func TestWaitForFinalStopsOnClientError(t *testing.T) {
	calls := 0
	f := &fakeAPI{handlers: map[string]func(http.ResponseWriter, *http.Request, []byte){
		"GET /v1.0.0/transactions/gone": func(w http.ResponseWriter, r *http.Request, _ []byte) {
			calls++
			writeJSON(w, 404, `{"success":false,"code":"NOT_FOUND","message":"not found","traceId":"t-404"}`)
		},
	}}
	_, err := newTestClient(t, f).Transactions.WaitForFinal(context.Background(), "gone", WaitOptions{Interval: time.Millisecond})
	var apiErr *Error
	if !errors.As(err, &apiErr) || apiErr.Code != "NOT_FOUND" || calls != 1 {
		t.Fatalf("err=%v calls=%d", err, calls)
	}
}

func TestWaitForFinalSurvivesServerErrors(t *testing.T) {
	calls := 0
	f := &fakeAPI{handlers: map[string]func(http.ResponseWriter, *http.Request, []byte){
		"GET /v1.0.0/transactions/abc": func(w http.ResponseWriter, r *http.Request, _ []byte) {
			calls++
			if calls <= 4 { // more than the transport's own retries
				writeJSON(w, 503, `{"success":false,"code":"SERVICE_UNAVAILABLE","message":"later","traceId":"t"}`)
				return
			}
			writeJSON(w, 200, envelope(strings.Replace(txJSON, "%s", "successful", 1)))
		},
	}}
	tx, err := newTestClient(t, f).Transactions.WaitForFinal(context.Background(), "abc", WaitOptions{Interval: time.Millisecond, MaxInterval: time.Millisecond})
	if err != nil || tx.Status != StatusSuccessful {
		t.Fatalf("tx=%v err=%v calls=%d", tx, err, calls)
	}
}

func TestKeyMustMatchEnvironment(t *testing.T) {
	cases := []struct {
		key  string
		env  Environment
		base string
		ok   bool
	}{
		{"an_sbox_abc", Sandbox, "", true},
		{"an_prod_abc", Production, "", true},
		{"an_prod_abc", Sandbox, "", false},
		{"an_sbox_abc", Production, "", false},
		{"an_sbox_abc", "", "https://api-development.sungakopay.com/v1.0.0", true},
		{"an_prod_abc", "", "http://127.0.0.1:9/v1.0.0", true}, // local mock: not checked
		{"legacy-key", Production, "", true},                 // no prefix: the API decides
	}
	for _, tc := range cases {
		_, err := NewClient(Config{APIKey: tc.key, APISecret: "s", Environment: tc.env, BaseURL: tc.base})
		if (err == nil) != tc.ok {
			t.Errorf("key %s env %q base %q: err=%v, want ok=%v", tc.key, tc.env, tc.base, err, tc.ok)
		}
	}
}
