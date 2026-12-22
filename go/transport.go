// Copyright 2026 Sungako Technologies
// SPDX-License-Identifier: Apache-2.0

package sungakopay

import (
	"bytes"
	"context"
	"io"
	"math/rand"
	"net/http"
	"strconv"
	"time"
)

// signingDoer signs every attempt and retries only requests that are safe to
// repeat.
//
// Payment-creating POSTs are never retried automatically. If a POST times out
// you cannot know whether SungakoPay received it; retry it yourself with the
// same reference so a duplicate is rejected instead of paying twice, or look
// the transaction up first.
type signingDoer struct {
	http       *http.Client
	apiKey     string
	secret     string
	userAgent  string
	maxRetries int
	now        func() time.Time
	nonce      func() (string, error)
	sleep      func(context.Context, time.Duration) error
}

func (d *signingDoer) Do(req *http.Request) (*http.Response, error) {
	var body []byte
	if req.Body != nil {
		var err error
		body, err = io.ReadAll(req.Body)
		_ = req.Body.Close()
		if err != nil {
			return nil, err
		}
	}
	retryable := req.Method == http.MethodGet || req.Method == http.MethodHead
	for attempt := 0; ; attempt++ {
		attemptReq, err := d.sign(req, body)
		if err != nil {
			return nil, err
		}
		resp, err := d.http.Do(attemptReq)
		if !retryable || attempt >= d.maxRetries || !shouldRetry(resp, err) || req.Context().Err() != nil {
			return resp, err
		}
		wait := backoff(attempt, resp)
		if resp != nil {
			_, _ = io.Copy(io.Discard, io.LimitReader(resp.Body, 64<<10))
			_ = resp.Body.Close()
		}
		if err := d.sleep(req.Context(), wait); err != nil {
			return nil, err
		}
	}
}

func (d *signingDoer) sign(req *http.Request, body []byte) (*http.Request, error) {
	nonce, err := d.nonce()
	if err != nil {
		return nil, err
	}
	out := req.Clone(req.Context())
	if body != nil {
		out.Body = io.NopCloser(bytes.NewReader(body))
		out.ContentLength = int64(len(body))
		out.GetBody = func() (io.ReadCloser, error) { return io.NopCloser(bytes.NewReader(body)), nil }
	}
	for k, v := range SignedHeaders(d.apiKey, d.secret, req.Method, req.URL.EscapedPath(), body, d.now(), nonce) {
		out.Header.Set(k, v)
	}
	out.Header.Set("User-Agent", d.userAgent)
	out.Header.Set("Accept", "application/json")
	return out, nil
}

func shouldRetry(resp *http.Response, err error) bool {
	if err != nil {
		return true
	}
	switch resp.StatusCode {
	case http.StatusTooManyRequests, http.StatusBadGateway, http.StatusServiceUnavailable, http.StatusGatewayTimeout:
		return true
	}
	return false
}

func backoff(attempt int, resp *http.Response) time.Duration {
	if resp != nil {
		if s, err := strconv.Atoi(resp.Header.Get("Retry-After")); err == nil && s >= 0 && s <= 60 {
			return time.Duration(s) * time.Second
		}
	}
	base := 500 * time.Millisecond << attempt
	if base > 8*time.Second {
		base = 8 * time.Second
	}
	return base/2 + time.Duration(rand.Int63n(int64(base/2)+1))
}

func sleepContext(ctx context.Context, d time.Duration) error {
	t := time.NewTimer(d)
	defer t.Stop()
	select {
	case <-ctx.Done():
		return ctx.Err()
	case <-t.C:
		return nil
	}
}
