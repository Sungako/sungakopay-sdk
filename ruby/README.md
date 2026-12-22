# SungakoPay Ruby SDK

Official client for the [SungakoPay](https://sungakopay.com) Partner API.

- Ruby 3.0+, standard library only (no runtime dependencies). Rails, Sinatra or plain Ruby.
- A Float or Integer amount is rejected, never converted.
- Signs every request (HMAC-SHA256, fresh nonce per attempt).
- Amounts are decimal strings. No floating point touches money.
- Payment POSTs are never retried. GETs retry on network errors, 429, 502, 503 and 504.
- A key only works in the environment it was created in: an `an_prod_` key with the sandbox (or the reverse) fails at construction, and the API refuses it with 401.
- Server-side only: the API secret can move money.

> **Pre-release (0.x).** The API may change in a minor version until 1.0. Not yet published to the registry.

## Install

```ruby
gem "sungakopay"
```

## Collect a payment

```ruby
sungako = SungakoPay::Client.new(api_key: ENV.fetch("SUNGAKOPAY_API_KEY"),
                                 api_secret: ENV.fetch("SUNGAKOPAY_API_SECRET"), environment: :sandbox)
request = { amount: "250.00", currencyCode: "ZMW", paymentRailId: 3,
            partyIdentifier: "260977123456", reference: "ORDER-10042" }
begin
  tx = sungako.transactions.collect(request)
rescue SungakoPay::Error => e
  raise unless e.retryable? || e.duplicate?
  # Outcome unknown: look it up; do not pay again.
  tx = sungako.transactions.find_by_reference("ORDER-10042") or raise
end
```

## Webhooks

Verify the raw request body, never re-serialised JSON. A valid signature proves SungakoPay sent the event, not that it is new: deduplicate by event id and confirm the transaction with a GET before fulfilling an order.

```ruby
# Rails: request.raw_post (never params)
event = SungakoPay::Webhook.verify(request.raw_post,
  timestamp: request.headers["SungakoPay-Timestamp"], signature: request.headers["SungakoPay-Signature"],
  secrets: ENV.fetch("SUNGAKOPAY_WEBHOOK_SECRET"))
rescue SungakoPay::WebhookVerificationError
  head :bad_request
```

## Development

`ruby -Ilib test/sdk_test.rb`. The generated contract layer is rewritten by `scripts/generate.sh`; do not edit it by hand.

## More

- [Integration guide](https://sungakopay.com/developers/integration-guide.md): flows, errors, webhooks and going live.
- [API reference (OpenAPI)](https://sungakopay.com/developers/openapi.yaml).
- Security issues: see [SECURITY.md](https://github.com/Sungako/sungakopay-sdk/security/policy).

Apache-2.0. See LICENSE and NOTICE.
