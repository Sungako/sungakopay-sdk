// Copyright 2026 Sungako Technologies
// SPDX-License-Identifier: Apache-2.0

package sungakopay

import (
	"context"
	"errors"
	"math/rand"
	"strings"
	"time"

	"github.com/Sungako/sungakopay-sdk/go/api"
)

// TransactionsService initiates and reads transactions.
type TransactionsService struct{ api *api.ClientWithResponses }

// Collect requests a payment from a customer. The returned transaction is
// usually pending: wait for a webhook or use Get/WaitForFinal. When
// PaymentAction is set, send the customer to PaymentAction.Url (card) or show
// the bank-transfer instructions.
func (s *TransactionsService) Collect(ctx context.Context, req CollectionRequest) (*Transaction, error) {
	r, err := s.api.CreateCollectionWithResponse(ctx, req)
	if err != nil {
		return nil, err
	}
	env, err := result(r.HTTPResponse, r.Body, r.JSON200, nil)
	if err != nil {
		return nil, err
	}
	return &env.Data, nil
}

// Disburse sends money from your merchant balance to a recipient.
func (s *TransactionsService) Disburse(ctx context.Context, req DisbursementRequest) (*Transaction, error) {
	r, err := s.api.CreateDisbursementWithResponse(ctx, req)
	if err != nil {
		return nil, err
	}
	env, err := result(r.HTTPResponse, r.Body, r.JSON200, nil)
	if err != nil {
		return nil, err
	}
	return &env.Data, nil
}

// Refund returns all (Amount nil) or part of a successful collection. Reuse
// the same Reference when retrying the same refund.
func (s *TransactionsService) Refund(ctx context.Context, req RefundRequest) (*Transaction, error) {
	r, err := s.api.CreateRefundWithResponse(ctx, req)
	if err != nil {
		return nil, err
	}
	env, err := result(r.HTTPResponse, r.Body, r.JSON200, nil)
	if err != nil {
		return nil, err
	}
	return &env.Data, nil
}

// RefundSummary returns how much of a successful collection can still be
// refunded, as calculated by SungakoPay.
func (s *TransactionsService) RefundSummary(ctx context.Context, sourceTransactionID string) (*RefundSummary, error) {
	r, err := s.api.GetRefundSummaryWithResponse(ctx, sourceTransactionID)
	if err != nil {
		return nil, err
	}
	env, err := result(r.HTTPResponse, r.Body, r.JSON200, nil)
	if err != nil {
		return nil, err
	}
	return &env.Data, nil
}

// Get returns the current state of a transaction. It is the authoritative
// answer, including after a webhook.
func (s *TransactionsService) Get(ctx context.Context, id string) (*Transaction, error) {
	r, err := s.api.GetTransactionWithResponse(ctx, id)
	if err != nil {
		return nil, err
	}
	env, err := result(r.HTTPResponse, r.Body, r.JSON200, nil)
	if err != nil {
		return nil, err
	}
	return &env.Data, nil
}

// List returns one page of transactions visible to your credentials.
func (s *TransactionsService) List(ctx context.Context, params *ListTransactionsParams) (*Page[Transaction], error) {
	r, err := s.api.ListTransactionsWithResponse(ctx, params)
	if err != nil {
		return nil, err
	}
	env, err := result(r.HTTPResponse, r.Body, r.JSON200, nil)
	if err != nil {
		return nil, err
	}
	return &Page[Transaction]{Items: env.Data, Pagination: env.Meta.Pagination}, nil
}

// ErrTransactionNotFound is returned by FindByReference when no transaction
// has the reference: the payment was not created.
var ErrTransactionNotFound = errors.New("sungakopay: no transaction with this reference")

// FindByReference returns the transaction created with reference, or
// ErrTransactionNotFound. Use it after an ambiguous outcome (timeout, dropped
// connection) instead of sending a new payment:
//
//	tx, err := client.Transactions.Collect(ctx, req)
//	var apiErr *sungakopay.Error
//	if err != nil && (!errors.As(err, &apiErr) || apiErr.StatusCode >= 500) {
//		// Outcome unknown: the API may have accepted the payment.
//		tx, err = client.Transactions.FindByReference(ctx, req.Reference)
//		if errors.Is(err, sungakopay.ErrTransactionNotFound) {
//			tx, err = client.Transactions.Collect(ctx, req) // same reference
//		}
//	}
//
// References match as SungakoPay's duplicate check does: ignoring letter case
// and surrounding spaces, within your own account. If the lookup itself fails,
// retry the lookup; do not resend the payment until a lookup succeeds.
func (s *TransactionsService) FindByReference(ctx context.Context, reference string) (*Transaction, error) {
	if strings.TrimSpace(reference) == "" {
		return nil, errors.New("sungakopay: reference is required")
	}
	page, err := s.List(ctx, &ListTransactionsParams{Reference: &reference, Limit: Int(10)})
	if err != nil {
		return nil, err
	}
	// The API applies the same rule. Checking again here keeps the result
	// correct against API versions that treated a comma as a list separator.
	want := normalizeReference(reference)
	for i := range page.Items {
		if normalizeReference(page.Items[i].Reference) == want {
			return &page.Items[i], nil
		}
	}
	return nil, ErrTransactionNotFound
}

// normalizeReference applies the API's uniqueness rule for references,
// lower(trim(reference)): surrounding spaces removed, letter case ignored.
func normalizeReference(reference string) string {
	return strings.ToLower(strings.Trim(reference, " "))
}

// WaitOptions controls WaitForFinal. Zero values use the defaults.
type WaitOptions struct {
	// Interval is the first delay between checks. Default 2s.
	Interval time.Duration
	// MaxInterval caps the growing delay. Default 30s.
	MaxInterval time.Duration
	// Timeout bounds the whole wait. Default 10 minutes. The context's own
	// deadline applies too, whichever is sooner.
	Timeout time.Duration
}

// ErrNotFinal is returned by WaitForFinal when the wait ends before the
// transaction is final. The returned transaction holds the last state seen;
// it is still in progress, not failed. Keep tracking it by webhook or later
// polling.
var ErrNotFinal = errors.New("sungakopay: transaction is not final yet")

// WaitForFinal polls Get until the transaction is successful or failed, with
// exponential backoff and jitter, for at most opts.Timeout (default 10
// minutes) or until ctx is cancelled. Each request also has the HTTP client's
// own timeout. Prefer webhooks in production; use this for scripts, tests and
// as a fallback when a webhook did not arrive.
func (s *TransactionsService) WaitForFinal(ctx context.Context, id string, opts WaitOptions) (*Transaction, error) {
	interval, maxInterval, timeout := opts.Interval, opts.MaxInterval, opts.Timeout
	if interval <= 0 {
		interval = 2 * time.Second
	}
	if maxInterval <= 0 {
		maxInterval = 30 * time.Second
	}
	if timeout <= 0 {
		timeout = 10 * time.Minute
	}
	ctx, cancel := context.WithTimeout(ctx, timeout)
	defer cancel()

	var last *Transaction
	for {
		tx, err := s.Get(ctx, id)
		switch {
		case err == nil:
			last = tx
			if IsFinal(tx.Status) {
				return tx, nil
			}
		case ctx.Err() != nil:
			return last, ErrNotFinal
		default:
			var apiErr *Error
			// A rejected request (bad ID, permissions) will not improve by waiting.
			if errors.As(err, &apiErr) && apiErr.StatusCode < 500 && apiErr.StatusCode != 429 {
				return last, err
			}
		}
		if err := sleepContext(ctx, jitter(interval)); err != nil {
			return last, ErrNotFinal
		}
		if interval *= 2; interval > maxInterval {
			interval = maxInterval
		}
	}
}

// jitter spreads polls between 75% and 100% of d so many waiting clients do
// not poll in lockstep.
func jitter(d time.Duration) time.Duration {
	return d*3/4 + time.Duration(rand.Int63n(int64(d/4)+1))
}

// PaymentRailsService lists payment channels.
type PaymentRailsService struct{ api *api.ClientWithResponses }

// List returns the channels your credentials may use. Pass the returned Id as
// PaymentRailId. Category may be nil.
func (s *PaymentRailsService) List(ctx context.Context, params *ListPaymentRailsParams) ([]PaymentRail, error) {
	r, err := s.api.ListPaymentRailsWithResponse(ctx, params)
	if err != nil {
		return nil, err
	}
	env, err := result(r.HTTPResponse, r.Body, r.JSON200, nil)
	if err != nil {
		return nil, err
	}
	return env.Data, nil
}

// Get returns one channel.
func (s *PaymentRailsService) Get(ctx context.Context, id string) (*PaymentRail, error) {
	r, err := s.api.GetPaymentRailWithResponse(ctx, id)
	if err != nil {
		return nil, err
	}
	env, err := result(r.HTTPResponse, r.Body, r.JSON200, nil)
	if err != nil {
		return nil, err
	}
	return &env.Data, nil
}

// ReconciliationsService compares your records with SungakoPay's. It never
// changes a transaction or a balance.
type ReconciliationsService struct{ api *api.ClientWithResponses }

// Create submits up to 5,000 of your records and returns the totals.
func (s *ReconciliationsService) Create(ctx context.Context, req ReconciliationRequest) (*Reconciliation, error) {
	r, err := s.api.CreateReconciliationWithResponse(ctx, req)
	if err != nil {
		return nil, err
	}
	env, err := result(r.HTTPResponse, r.Body, r.JSON201, nil)
	if err != nil {
		return nil, err
	}
	return &env.Data, nil
}

// List returns reconciliations, newest first.
func (s *ReconciliationsService) List(ctx context.Context, params *ListReconciliationsParams) (*Page[Reconciliation], error) {
	r, err := s.api.ListReconciliationsWithResponse(ctx, params)
	if err != nil {
		return nil, err
	}
	env, err := result(r.HTTPResponse, r.Body, r.JSON200, nil)
	if err != nil {
		return nil, err
	}
	return &Page[Reconciliation]{Items: env.Data, Pagination: env.Meta.Pagination}, nil
}

// Get returns one reconciliation.
func (s *ReconciliationsService) Get(ctx context.Context, id string) (*Reconciliation, error) {
	r, err := s.api.GetReconciliationWithResponse(ctx, id)
	if err != nil {
		return nil, err
	}
	env, err := result(r.HTTPResponse, r.Body, r.JSON200, nil)
	if err != nil {
		return nil, err
	}
	return &env.Data, nil
}

// Items returns the per-transaction results of a reconciliation.
func (s *ReconciliationsService) Items(ctx context.Context, id string, params *ListReconciliationItemsParams) (*Page[ReconciliationItem], error) {
	r, err := s.api.ListReconciliationItemsWithResponse(ctx, id, params)
	if err != nil {
		return nil, err
	}
	env, err := result(r.HTTPResponse, r.Body, r.JSON200, nil)
	if err != nil {
		return nil, err
	}
	return &Page[ReconciliationItem]{Items: env.Data, Pagination: env.Meta.Pagination}, nil
}

// Report sends a discrepancy report to SungakoPay operations.
func (s *ReconciliationsService) Report(ctx context.Context, id string, req ReconciliationReportRequest) (*Reconciliation, error) {
	r, err := s.api.ReportReconciliationWithResponse(ctx, id, req)
	if err != nil {
		return nil, err
	}
	env, err := result(r.HTTPResponse, r.Body, r.JSON201, nil)
	if err != nil {
		return nil, err
	}
	return &env.Data, nil
}

// ReferenceService reads reference data.
type ReferenceService struct{ api *api.ClientWithResponses }

// CurrencyCodes returns the currency codes accepted by the API.
func (s *ReferenceService) CurrencyCodes(ctx context.Context) ([]string, error) {
	r, err := s.api.ListCurrencyCodesWithResponse(ctx)
	if err != nil {
		return nil, err
	}
	env, err := result(r.HTTPResponse, r.Body, r.JSON200, nil)
	if err != nil {
		return nil, err
	}
	return env.Data, nil
}

// Currency returns one currency.
func (s *ReferenceService) Currency(ctx context.Context, id string) (*Currency, error) {
	r, err := s.api.GetCurrencyWithResponse(ctx, id)
	if err != nil {
		return nil, err
	}
	env, err := result(r.HTTPResponse, r.Body, r.JSON200, nil)
	if err != nil {
		return nil, err
	}
	return &env.Data, nil
}

// Countries returns all countries.
func (s *ReferenceService) Countries(ctx context.Context) ([]Country, error) {
	r, err := s.api.ListCountriesWithResponse(ctx)
	if err != nil {
		return nil, err
	}
	env, err := result(r.HTTPResponse, r.Body, r.JSON200, nil)
	if err != nil {
		return nil, err
	}
	return env.Data, nil
}

// Statuses returns all transaction statuses.
func (s *ReferenceService) Statuses(ctx context.Context) ([]Status, error) {
	r, err := s.api.ListStatusesWithResponse(ctx)
	if err != nil {
		return nil, err
	}
	env, err := result(r.HTTPResponse, r.Body, r.JSON200, nil)
	if err != nil {
		return nil, err
	}
	return env.Data, nil
}

// TransactionTypes returns the active transaction types.
func (s *ReferenceService) TransactionTypes(ctx context.Context) ([]TransactionType, error) {
	r, err := s.api.ListTransactionTypesWithResponse(ctx)
	if err != nil {
		return nil, err
	}
	env, err := result(r.HTTPResponse, r.Body, r.JSON200, nil)
	if err != nil {
		return nil, err
	}
	return env.Data, nil
}
