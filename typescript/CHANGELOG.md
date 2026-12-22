# Changelog

## [Unreleased]

## [0.2.1] - 2026-12-22

No changes. Released to keep every SDK on the same version.

## [0.2.0] - 2026-12-22

### Fixed
- `findByReference` matches references as the API's duplicate check does,
  ignoring letter case and surrounding spaces, so a lookup with different
  capitalisation no longer reports an existing payment as missing.

## [0.1.0] - 2026-12-22

Generated from Partner API 1.0.0.

### Added
- `SungakoPay` client for Node.js 20+, Bun, Deno and edge runtimes; refuses to run in a browser.
- Transactions: `collect`, `disburse`, `refund`, `refundSummary`, `get`, `list`, `findByReference`.
- `waitForFinal`: bounded exponential backoff with jitter, 10-minute default limit, `AbortSignal` support; throws `TransactionNotFinalError` with the last state.
- Released under the Apache License 2.0.
- Payment rails, reconciliations and reference data.
- `SungakoPayError` with `code`, `traceId`, `isDuplicate`, `isAuthentication`. Zero runtime dependencies.
- GET retries with a fresh nonce; payment POSTs are never retried.
- `verifyWebhook` and `signWebhook`, with secret rotation support.
