# Changelog

All notable changes to this SDK are documented here. The format follows
[Keep a Changelog](https://keepachangelog.com) and the SDK uses
[Semantic Versioning](https://semver.org).

## [Unreleased]

## [0.2.1] - 2026-12-22

No changes. Released to keep every SDK on the same version.

## [0.2.0] - 2026-12-22

### Changed

- Minimum supported Dart SDK is now 3.5.0 (was 3.4.0), as required by the
  `lints` ^5.0.0 dev dependency.

### Added

- First release: signed requests, transactions (collect, disburse, refund,
  refund summary, get, list, find by reference, bounded wait for final status),
  payment rails, reconciliations, `request()` for any operation in the contract, and webhook verification. Refuses to run in Flutter or on the web with a merchant API key.
- Terminal mode (`SungakoPay.terminal`) for SungakoPay POS credentials, signed with the terminal binding and tested against the server's terminal vectors; `rawRequest` for terminal paths.
- Fails fast when a key is used against another environment's host.
  Generated from Partner API contract 1.0.0.

