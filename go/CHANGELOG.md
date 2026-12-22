# Changelog

## [Unreleased]

## [0.2.1] - 2026-12-22

No changes. Released to keep every SDK on the same version.

## [0.2.0] - 2026-12-22

No changes. Released to keep every SDK on the same version.

## [0.1.0] - unreleased

Generated from Partner API 1.0.0.

### Added
- `NewClient` with sandbox and production environments and request signing.
- Transactions: `Collect`, `Disburse`, `Refund`, `RefundSummary`, `Get`, `List`, `FindByReference` (matches references ignoring letter case and surrounding spaces, as the API's duplicate check does).
- `WaitForFinal`: bounded exponential backoff with jitter, 10-minute default limit, cancellable through `ctx`; returns `ErrNotFinal` with the last state.
- Released under the Apache License 2.0.
- Payment rails, reconciliations and reference data.
- `*Error` with `Code` and `TraceID`; `IsDuplicate`, `IsAuthentication`.
- GET retries with a fresh nonce; payment POSTs are never retried.
- `webhook` package: `ConstructEvent`, `Verify`, `Sign`, with secret rotation support.
