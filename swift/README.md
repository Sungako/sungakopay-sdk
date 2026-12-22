# SungakoPay Swift SDK

Official client for the [SungakoPay](https://sungakopay.com) Partner API.

- Swift 5.9+, async/await, for servers (Vapor, Hummingbird) on Linux and macOS. CryptoKit on Apple platforms, swift-crypto on Linux.
- **Does not build for iOS, tvOS, watchOS or visionOS** on purpose: an app would expose the API secret. Call your own backend from the app.
- Signs every request (HMAC-SHA256, fresh nonce per attempt).
- Amounts are decimal strings. No floating point touches money.
- Payment POSTs are never retried. GETs retry on network errors, 429, 502, 503 and 504.
- A key only works in the environment it was created in: an `an_prod_` key with the sandbox (or the reverse) fails at construction, and the API refuses it with 401.
- Server-side only: the API secret can move money.

> **Pre-release (0.x).** The API may change in a minor version until 1.0. Not yet published to the registry.

## Install

```swift
.package(url: "https://github.com/Sungako/sungakopay-sdk.git", from: "0.1.0"),
// target dependency: .product(name: "SungakoPay", package: "sungakopay-sdk")
```

## Collect a payment

```swift
let sungako = try SungakoPay(apiKey: ProcessInfo.processInfo.environment["SUNGAKOPAY_API_KEY"]!,
                            apiSecret: ProcessInfo.processInfo.environment["SUNGAKOPAY_API_SECRET"]!, environment: .sandbox)
let request = CollectionRequest(amount: "250.00", currencyCode: "ZMW", partyIdentifier: "260977123456",
                                paymentRailId: 3, reference: "ORDER-10042")
let tx: TransactionResponse
do {
    tx = try await sungako.transactions.collect(request)
} catch let e as SungakoPayError where e.isRetryable || e.isDuplicate {
    // Outcome unknown: look it up; do not pay again.
    guard let found = try await sungako.transactions.findByReference("ORDER-10042") else { throw e }
    tx = found
}
```

## Webhooks

Verify the raw request body, never re-serialised JSON. A valid signature proves SungakoPay sent the event, not that it is new: deduplicate by event id and confirm the transaction with a GET before fulfilling an order.

```swift
let event = try Webhook.verify(payload: rawBody, timestamp: req.headers.first(name: "SungakoPay-Timestamp"),
                               signature: req.headers.first(name: "SungakoPay-Signature"), secrets: [secret])
```

## Development

`swift test (from the repository root)`. The generated contract layer is rewritten by `scripts/generate.sh`; do not edit it by hand.

## More

- [Integration guide](https://sungakopay.com/developers/integration-guide.md): flows, errors, webhooks and going live.
- [API reference (OpenAPI)](https://sungakopay.com/developers/openapi.yaml).
- Security issues: see [SECURITY.md](https://github.com/Sungako/sungakopay-sdk/security/policy).

Apache-2.0. See LICENSE and NOTICE.
