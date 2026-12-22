// Copyright 2026 Sungako Technologies
// SPDX-License-Identifier: Apache-2.0

package sungakopay

import "github.com/Sungako/sungakopay-sdk/go/api"

// Public names for the generated models. They are aliases, so values move
// freely between this package and the generated api package.
type (
	CollectionRequest   = api.CollectionRequest
	DisbursementRequest = api.DisburseOrCollectRequest
	RefundRequest       = api.RefundRequest
	Transaction         = api.TransactionResponse
	TransactionStatus   = api.TransactionResponseStatus
	PaymentAction       = api.PaymentAction
	RefundSummary       = api.RefundSummary
	Pagination          = api.Pagination

	PaymentRail         = api.PaymentRail
	PaymentRailCategory = api.ListPaymentRailsParamsCategory
	Currency            = api.Currency
	Country             = api.Country
	Status              = api.Status
	TransactionType     = api.TransactionType

	Reconciliation              = api.Reconciliation
	ReconciliationRequest       = api.ReconciliationRequest
	ReconciliationLine          = api.ReconciliationLine
	ReconciliationItem          = api.ReconciliationItem
	ReconciliationReportRequest = api.ReconciliationReportRequest

	ListTransactionsParams        = api.ListTransactionsParams
	ListPaymentRailsParams        = api.ListPaymentRailsParams
	ListReconciliationsParams     = api.ListReconciliationsParams
	ListReconciliationItemsParams = api.ListReconciliationItemsParams
)

// Transaction statuses. Only StatusSuccessful confirms that money moved.
const (
	StatusPending    TransactionStatus = "pending"
	StatusProcessing TransactionStatus = "processing"
	StatusSuccessful TransactionStatus = "successful"
	StatusFailed     TransactionStatus = "failed"
)

// IsFinal reports whether a status is terminal (successful or failed).
func IsFinal(s TransactionStatus) bool { return s == StatusSuccessful || s == StatusFailed }

// Page is one page of a list result.
type Page[T any] struct {
	Items      []T
	Pagination Pagination
}
