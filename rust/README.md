# SungakoPay Rust SDK

Official client for the [SungakoPay](https://sungakopay.com) Partner API.

- Rust 1.75+, blocking client (ureq + rustls). Plug in your own HTTP client with the `Transport` trait.
- Typed models generated from the OpenAPI contract; unknown fields are kept in `extra`.
- Signs every request (HMAC-SHA256, fresh nonce per attempt).
- Amounts are decimal strings. No floating point touches money.
- Payment POSTs are never retried. GETs retry on network errors, 429, 502, 503 and 504.
- A key only works in the environment it was created in: an `an_prod_` key with the sandbox (or the reverse) fails at construction, and the API refuses it with 401.
- Server-side only: the API secret can move money.

> **Pre-release (0.x).** The API may change in a minor version until 1.0. Not yet published to the registry.

## Install

```toml
[dependencies]
sungakopay = "0.1"
```

## Collect a payment

```rust
use sungakopay::{CollectionRequest, Environment, SungakoPay};

let sungako = SungakoPay::new(&std::env::var("SUNGAKOPAY_API_KEY")?, &std::env::var("SUNGAKOPAY_API_SECRET")?, Environment::Sandbox)?;
let request = CollectionRequest {
    amount: "250.00".into(),            // decimal string, never a float
    currency_code: "ZMW".into(),
    payment_rail_id: 3,
    party_identifier: Some("260977123456".into()),
    reference: "ORDER-10042".into(),    // unique; it is the idempotency key
    ..Default::default()
};
let tx = match sungako.transactions().collect(&request) {
    Ok(tx) => tx,
    // No response or 5xx: the outcome is unknown. Look it up; do not pay again.
    Err(e) if e.is_retryable() || e.is_duplicate() => sungako.transactions().find_by_reference(&request.reference)?
        .ok_or(e)?,
    Err(e) => return Err(e.into()),
};
```

`wait_for_final(&tx.id, Duration::from_secs(600))` polls with backoff and returns `Error::NotFinal` when time runs out: the payment is still in progress, not failed.

## Webhooks

Verify the raw request body, never re-serialised JSON. A valid signature proves SungakoPay sent the event, not that it is new: deduplicate by event id and confirm the transaction with a GET before fulfilling an order.

```rust
// The raw body, exactly as received (axum: `body: Bytes`).
let header = |n: &str| headers.get(n).and_then(|v| v.to_str().ok());
let event = sungakopay::webhook::verify(&body, header("SungakoPay-Timestamp"), header("SungakoPay-Signature"),
    &[&secret], 300, None)?; // Err(WebhookVerification) => respond 400
```

## Development

`cargo test`. The generated contract layer is rewritten by `scripts/generate.sh`; do not edit it by hand.

## More

- [Integration guide](https://sungakopay.com/developers/integration-guide.md): flows, errors, webhooks and going live.
- [API reference (OpenAPI)](https://sungakopay.com/developers/openapi.yaml).
- Security issues: see [SECURITY.md](https://github.com/Sungako/sungakopay-sdk/security/policy).

Apache-2.0. See LICENSE and NOTICE.
