// Copyright 2026 Sungako Technologies
// SPDX-License-Identifier: Apache-2.0

package sungakopay

import (
	"encoding/json"
	"errors"
	"fmt"
	"net/http"
)

// Error is a response SungakoPay rejected. Code is the stable machine-readable
// value (for example INVALID_REQUEST or DUPLICATE_TRANSACTION); Message is
// for people. Quote TraceID when contacting support.
type Error struct {
	StatusCode int
	Code       string
	Message    string
	TraceID    string
	Data       json.RawMessage
}

func (e *Error) Error() string {
	if e.TraceID != "" {
		return fmt.Sprintf("sungakopay: %d %s: %s (trace %s)", e.StatusCode, e.Code, e.Message, e.TraceID)
	}
	return fmt.Sprintf("sungakopay: %d %s: %s", e.StatusCode, e.Code, e.Message)
}

// IsDuplicate reports whether the request reused a reference that SungakoPay
// already accepted. The original payment exists; do not create another.
func IsDuplicate(err error) bool {
	var e *Error
	return errors.As(err, &e) && e.Code == "DUPLICATE_TRANSACTION"
}

// IsAuthentication reports whether the credentials or signature were rejected.
// Check the API key, secret, environment and server clock.
func IsAuthentication(err error) bool {
	var e *Error
	return errors.As(err, &e) && e.StatusCode == http.StatusUnauthorized
}

func errorFrom(resp *http.Response, body []byte) error {
	e := &Error{StatusCode: resp.StatusCode, Code: http.StatusText(resp.StatusCode), Message: "unexpected response"}
	var envelope struct {
		Code    string          `json:"code"`
		Message string          `json:"message"`
		TraceID string          `json:"traceId"`
		Data    json.RawMessage `json:"data"`
	}
	if json.Unmarshal(body, &envelope) == nil && envelope.Code != "" {
		e.Code, e.Message, e.TraceID, e.Data = envelope.Code, envelope.Message, envelope.TraceID, envelope.Data
	}
	return e
}

// result unwraps a generated response: the success envelope when the status is
// 2xx, otherwise an *Error built from the error envelope.
func result[T any](resp *http.Response, body []byte, ok *T, err error) (*T, error) {
	if err != nil {
		return nil, err
	}
	if resp.StatusCode >= 200 && resp.StatusCode < 300 && ok != nil {
		return ok, nil
	}
	return nil, errorFrom(resp, body)
}
