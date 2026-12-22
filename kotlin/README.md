# SungakoPay Kotlin SDK

Official client for the [SungakoPay](https://sungakopay.com) Partner API.

- Kotlin 2.x on the JVM (Java 11+): suspend functions over the Java SDK, which it depends on at the same version.
- Ktor, Spring WebFlux or any coroutine server. Not for Android apps: the API secret must stay on your server.
- Signs every request (HMAC-SHA256, fresh nonce per attempt).
- Amounts are decimal strings. No floating point touches money.
- Payment POSTs are never retried. GETs retry on network errors, 429, 502, 503 and 504.
- A key only works in the environment it was created in: an `an_prod_` key with the sandbox (or the reverse) fails at construction, and the API refuses it with 401.
- Server-side only: the API secret can move money.

> **Pre-release (0.x).** The API may change in a minor version until 1.0. Not yet published to the registry.

## Install

```kotlin
dependencies { implementation("com.sungakopay:sungakopay-kotlin:0.1.0") }
```

## Collect a payment

```kotlin
val sungako = sungakoPay {
    apiKey = System.getenv("SUNGAKOPAY_API_KEY")
    apiSecret = System.getenv("SUNGAKOPAY_API_SECRET")
    environment = Environment.SANDBOX
}
val request = CollectionRequest().amount("250.00").currencyCode("ZMW").paymentRailId(3L)
    .partyIdentifier("260977123456").reference("ORDER-10042")
val tx = try {
    sungako.collect(request)
} catch (e: SungakoPayException) {
    if (!e.isRetryable && !e.isDuplicate) throw e
    sungako.findByReference("ORDER-10042") ?: throw e // outcome unknown: look it up, do not pay again
}
val done = sungako.waitForFinal(tx.id) // suspends between polls
```

## Webhooks

Verify the raw request body, never re-serialised JSON. A valid signature proves SungakoPay sent the event, not that it is new: deduplicate by event id and confirm the transaction with a GET before fulfilling an order.

Use `com.sungakopay.Webhooks.verify(rawBody, timestampHeader, signatureHeader, listOf(secret))` from the Java SDK.

## Development

`mvn test (after mvn install in java/)`. The generated contract layer is rewritten by `scripts/generate.sh`; do not edit it by hand.

## More

- [Integration guide](https://sungakopay.com/developers/integration-guide.md): flows, errors, webhooks and going live.
- [API reference (OpenAPI)](https://sungakopay.com/developers/openapi.yaml).
- Security issues: see [SECURITY.md](https://github.com/Sungako/sungakopay-sdk/security/policy).

Apache-2.0. See LICENSE and NOTICE.
