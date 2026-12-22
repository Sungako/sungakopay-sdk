// Copyright 2026 Sungako Technologies
// SPDX-License-Identifier: Apache-2.0

// Package sungakopay is the official Go client for the SungakoPay Partner API.
//
//	client, err := sungakopay.NewClient(sungakopay.Config{
//		APIKey:      os.Getenv("SUNGAKOPAY_API_KEY"),
//		APISecret:   os.Getenv("SUNGAKOPAY_API_SECRET"),
//		Environment: sungakopay.Sandbox,
//	})
//	tx, err := client.Transactions.Collect(ctx, sungakopay.CollectionRequest{
//		Amount: "250.00", CurrencyCode: "ZMW", PaymentRailId: 3,
//		PartyIdentifier: sungakopay.String("260977123456"), Reference: "INV-12345",
//	})
//
// The client signs every request, unwraps response envelopes and returns
// *Error for rejected requests. It adds no payment rules of its own: amounts,
// fees, limits, permissions and approvals are decided by the API.
//
// Use it only on servers you control. An API secret in a browser, mobile app
// or POS terminal can be extracted and used to move money.
package sungakopay

import (
	"errors"
	"net/http"
	"strings"
	"time"

	"fmt"
	"github.com/Sungako/sungakopay-sdk/go/api"
	"net/url"
)

// Environment selects the API host.
type Environment string

const (
	// Sandbox uses simulated payment rails. No real money moves.
	Sandbox Environment = "https://sandbox.sungakopay.com/v1.0.0"
	// Production moves real money.
	Production Environment = "https://api.sungakopay.com/v1.0.0"
)

// Config holds credentials and options. APIKey, APISecret and Environment are
// required.
type Config struct {
	APIKey      string
	APISecret   string
	Environment Environment

	// BaseURL overrides Environment, for example for a local mock server. It
	// must include the /v1.0.0 base path.
	BaseURL string
	// HTTPClient defaults to a client with a 30-second timeout.
	HTTPClient *http.Client
	// MaxRetries applies to GET requests only, on network errors, 429, 502,
	// 503 and 504. Default 2; set a negative value to disable.
	MaxRetries int
	// AppInfo is appended to the User-Agent, for example "my-shop/1.4".
	AppInfo string
}

// Client is safe for concurrent use.
type Client struct {
	Transactions    *TransactionsService
	PaymentRails    *PaymentRailsService
	Reconciliations *ReconciliationsService
	Reference       *ReferenceService

	// API is the generated low-level client for operations this package does
	// not wrap. Requests made through it are signed too.
	API *api.ClientWithResponses

	doer *signingDoer
}

// NewClient validates cfg and returns a Client.
func NewClient(cfg Config) (*Client, error) {
	if strings.TrimSpace(cfg.APIKey) == "" || strings.TrimSpace(cfg.APISecret) == "" {
		return nil, errors.New("sungakopay: APIKey and APISecret are required")
	}
	base := cfg.BaseURL
	if base == "" {
		base = string(cfg.Environment)
	}
	if base == "" {
		return nil, errors.New("sungakopay: set Environment to sungakopay.Sandbox or sungakopay.Production")
	}
	if err := checkKeyEnvironment(cfg.APIKey, base); err != nil {
		return nil, err
	}
	httpClient := cfg.HTTPClient
	if httpClient == nil {
		httpClient = &http.Client{Timeout: 30 * time.Second}
	}
	retries := cfg.MaxRetries
	if retries == 0 {
		retries = 2
	} else if retries < 0 {
		retries = 0
	}
	ua := "sungakopay-go/" + Version
	if cfg.AppInfo != "" {
		ua += " " + cfg.AppInfo
	}
	doer := &signingDoer{
		http: httpClient, apiKey: cfg.APIKey, secret: cfg.APISecret, userAgent: ua,
		maxRetries: retries, now: time.Now, nonce: newNonce, sleep: sleepContext,
	}
	low, err := api.NewClientWithResponses(strings.TrimRight(base, "/"), api.WithHTTPClient(doer))
	if err != nil {
		return nil, err
	}
	return &Client{
		Transactions:    &TransactionsService{api: low},
		PaymentRails:    &PaymentRailsService{api: low},
		Reconciliations: &ReconciliationsService{api: low},
		Reference:       &ReferenceService{api: low},
		API:             low,
		doer:            doer,
	}, nil
}

// String returns a pointer to s, for optional request fields.
func String(s string) *string { return &s }

// Int returns a pointer to i, for optional request fields.
func Int(i int) *int { return &i }

// checkKeyEnvironment fails fast when a key is used against another
// environment's host. The API enforces this too (401); checking here gives a
// clear message. Keys start an_prod_ (production) or an_sbox_ (sandbox and
// development).
func checkKeyEnvironment(apiKey, baseURL string) error {
	u, err := url.Parse(baseURL)
	if err != nil {
		return nil
	}
	hostEnv := map[string]string{"api.sungakopay.com": "production", "sandbox.sungakopay.com": "sandbox", "api-development.sungakopay.com": "development"}[strings.ToLower(u.Hostname())]
	keyEnv := ""
	switch {
	case strings.HasPrefix(apiKey, "an_prod_"):
		keyEnv = "production"
	case strings.HasPrefix(apiKey, "an_sbox_"):
		keyEnv = "sandbox"
	}
	if hostEnv == "" || keyEnv == "" || (keyEnv == "production") == (hostEnv == "production") {
		return nil
	}
	return fmt.Errorf("sungakopay: this is a %s API key, but the client is set to %s (%s); a key only works in the environment it was created in", keyEnv, hostEnv, u.Hostname())
}
