# SungakoPay Java SDK

Official client for the [SungakoPay](https://sungakopay.com) Partner API.

- Java 11+. `java.net.http` and Jackson; plug in your own HTTP client with `Transport`.
- Typed models generated from the OpenAPI contract; unknown fields are kept in `extra()`.
- Thread-safe: create one client and share it (for example as a Spring bean).
- Signs every request (HMAC-SHA256, fresh nonce per attempt).
- Amounts are decimal strings. No floating point touches money.
- Payment POSTs are never retried. GETs retry on network errors, 429, 502, 503 and 504.
- A key only works in the environment it was created in: an `an_prod_` key with the sandbox (or the reverse) fails at construction, and the API refuses it with 401.
- Server-side only: the API secret can move money.

> **Pre-release (0.x).** The API may change in a minor version until 1.0. Not yet published to the registry.

## Install

```xml
<dependency>
  <groupId>com.sungakopay</groupId>
  <artifactId>sungakopay-java</artifactId>
  <version>0.1.0</version>
</dependency>
```

## Collect a payment

```java
SungakoPay sungako = SungakoPay.builder()
    .apiKey(System.getenv("SUNGAKOPAY_API_KEY"))
    .apiSecret(System.getenv("SUNGAKOPAY_API_SECRET"))
    .environment(Environment.SANDBOX)
    .build();

CollectionRequest request = new CollectionRequest()
    .amount("250.00")                  // decimal string, never a double
    .currencyCode("ZMW").paymentRailId(3L)
    .partyIdentifier("260977123456")
    .reference("ORDER-10042");         // unique; it is the idempotency key
TransactionResponse tx;
try {
    tx = sungako.transactions().collect(request);
} catch (SungakoPayException e) {
    if (!e.isRetryable() && !e.isDuplicate()) throw e; // handle by e.code(); log e.traceId()
    // Outcome unknown: look it up; do not pay again.
    tx = sungako.transactions().findByReference("ORDER-10042").orElseThrow(() -> e);
}
```

`waitForFinal(id)` polls for at most 10 minutes and throws `SungakoPayException.NotFinal`: the payment is still in progress, not failed.

## Webhooks

Verify the raw request body, never re-serialised JSON. A valid signature proves SungakoPay sent the event, not that it is new: deduplicate by event id and confirm the transaction with a GET before fulfilling an order.

```java
// Spring: @RequestBody byte[] body (the raw body, not a parsed object)
JsonNode event = Webhooks.verify(body, request.getHeader("SungakoPay-Timestamp"),
    request.getHeader("SungakoPay-Signature"), List.of(webhookSecret)); // WebhookVerification => 400
```

## Development

`mvn test`. The generated contract layer is rewritten by `scripts/generate.sh`; do not edit it by hand.

## More

- [Integration guide](https://sungakopay.com/developers/integration-guide.md): flows, errors, webhooks and going live.
- [API reference (OpenAPI)](https://sungakopay.com/developers/openapi.yaml).
- Security issues: see [SECURITY.md](https://github.com/Sungako/sungakopay-sdk/security/policy).

Apache-2.0. See LICENSE and NOTICE.
