# SungakoPay .NET SDK

Official client for the [SungakoPay](https://sungakopay.com) Partner API.

- .NET 8+, async, `System.Text.Json`. Pass your own `HttpClient` (for example from `IHttpClientFactory`).
- Typed records generated from the OpenAPI contract; unknown fields are kept in `Extra`.
- Thread-safe: register `SungakoPayClient` as a singleton.
- Signs every request (HMAC-SHA256, fresh nonce per attempt).
- Amounts are decimal strings. No floating point touches money.
- Payment POSTs are never retried. GETs retry on network errors, 429, 502, 503 and 504.
- A key only works in the environment it was created in: an `an_prod_` key with the sandbox (or the reverse) fails at construction, and the API refuses it with 401.
- Server-side only: the API secret can move money.

> **Pre-release (0.x).** The API may change in a minor version until 1.0. Not yet published to the registry.

## Install

```bash
dotnet add package SungakoPay
```

## Collect a payment

```csharp
var sungako = new SungakoPayClient(new SungakoPayOptions
{
    ApiKey = Environment.GetEnvironmentVariable("SUNGAKOPAY_API_KEY")!,
    ApiSecret = Environment.GetEnvironmentVariable("SUNGAKOPAY_API_SECRET")!,
    Environment = SungakoPayEnvironment.Sandbox,
});
var request = new CollectionRequest
{
    Amount = "250.00",                 // decimal string, never a double
    CurrencyCode = "ZMW", PaymentRailId = 3,
    PartyIdentifier = "260977123456",
    Reference = "ORDER-10042",         // unique; it is the idempotency key
};
TransactionResponse tx;
try { tx = await sungako.Transactions.CollectAsync(request); }
catch (SungakoPayException e) when (e.IsRetryable || e.IsDuplicate)
{
    // Outcome unknown: look it up; do not pay again.
    tx = await sungako.Transactions.FindByReferenceAsync("ORDER-10042") ?? throw e;
}
```

## Webhooks

Verify the raw request body, never re-serialised JSON. A valid signature proves SungakoPay sent the event, not that it is new: deduplicate by event id and confirm the transaction with a GET before fulfilling an order.

```csharp
// ASP.NET Core minimal API: read the raw body before any model binding.
app.MapPost("/webhooks/sungakopay", async (HttpRequest req) =>
{
    using var ms = new MemoryStream();
    await req.Body.CopyToAsync(ms);
    try
    {
        var ev = Webhooks.Verify(ms.ToArray(), req.Headers["SungakoPay-Timestamp"], req.Headers["SungakoPay-Signature"], new[] { secret });
        // deduplicate by ev.GetProperty("id"), then confirm with Transactions.GetAsync
        return Results.Ok();
    }
    catch (WebhookVerificationException) { return Results.BadRequest(); }
});
```

## Development

`dotnet test tests/SungakoPay.Tests`. The generated contract layer is rewritten by `scripts/generate.sh`; do not edit it by hand.

## More

- [Integration guide](https://sungakopay.com/developers/integration-guide.md): flows, errors, webhooks and going live.
- [API reference (OpenAPI)](https://sungakopay.com/developers/openapi.yaml).
- Security issues: see [SECURITY.md](https://github.com/Sungako/sungakopay-sdk/security/policy).

Apache-2.0. See LICENSE and NOTICE.
