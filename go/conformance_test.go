// Copyright 2026 Sungako Technologies
// SPDX-License-Identifier: Apache-2.0

package sungakopay

import (
	"encoding/json"
	"net/url"
	"os"
	"strconv"
	"testing"
	"time"

	"github.com/Sungako/sungakopay-sdk/go/webhook"
)

// conformance mirrors openapi/sdk-conformance.json, which the SungakoPay
// backend generates from its own signing functions.
type conformance struct {
	RequestSigning []struct {
		Name, Secret, Method, URL, Path, Timestamp, Nonce, Body string
		CanonicalRequest                                        string `json:"canonicalRequest"`
		ExpectedSignature                                       string `json:"expectedSignature"`
	} `json:"requestSigning"`
	WebhookSignature []struct {
		Name, Secret, Body string
		Timestamp          int64  `json:"timestamp"`
		SignatureHeader    string `json:"signatureHeader"`
		Valid              bool   `json:"valid"`
	} `json:"webhookSignature"`
}

func loadConformance(t *testing.T) conformance {
	t.Helper()
	raw, err := os.ReadFile("../openapi/sdk-conformance.json")
	if err != nil {
		t.Fatal(err)
	}
	var c conformance
	if err := json.Unmarshal(raw, &c); err != nil {
		t.Fatal(err)
	}
	if len(c.RequestSigning) == 0 || len(c.WebhookSignature) == 0 {
		t.Fatal("conformance file has no vectors")
	}
	return c
}

func TestRequestSigningConformance(t *testing.T) {
	for _, v := range loadConformance(t).RequestSigning {
		t.Run(v.Name, func(t *testing.T) {
			u, err := url.Parse(v.URL)
			if err != nil {
				t.Fatal(err)
			}
			if u.EscapedPath() != v.Path {
				t.Fatalf("path from URL %q, vector says %q", u.EscapedPath(), v.Path)
			}
			canonical := CanonicalRequest(v.Method, u.EscapedPath(), v.Timestamp, v.Nonce, []byte(v.Body))
			if canonical != v.CanonicalRequest {
				t.Fatalf("canonical request\n got %q\nwant %q", canonical, v.CanonicalRequest)
			}
			if got := Sign(v.Secret, canonical); got != v.ExpectedSignature {
				t.Fatalf("signature %s, want %s", got, v.ExpectedSignature)
			}
		})
	}
}

func TestWebhookSignatureConformance(t *testing.T) {
	for _, v := range loadConformance(t).WebhookSignature {
		t.Run(v.Name, func(t *testing.T) {
			err := webhook.Verify([]byte(v.Body), strconv.FormatInt(v.Timestamp, 10), v.SignatureHeader, webhook.DefaultTolerance, time.Unix(v.Timestamp, 0), v.Secret)
			if v.Valid && err != nil {
				t.Fatalf("valid vector rejected: %v", err)
			}
			if !v.Valid && err == nil {
				t.Fatal("invalid vector accepted")
			}
		})
	}
}
