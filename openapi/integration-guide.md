# SungakoPay integration guide

This guide is written for developers and for AI coding assistants. It is the
complete, authoritative recipe for adding SungakoPay payments to an
application. When this guide and the OpenAPI document disagree, the OpenAPI
document wins.

- OpenAPI 3.0 contract: https://sungakopay.com/developers/openapi.json (also `.yaml`)
- Interactive API reference: https://sungakopay.com/docs.html
- SDKs and webhook tools: https://sungakopay.com/sdks.html
- Signing test vectors: https://sungakopay.com/developers/sdk-conformance.json

## What SungakoPay does

SungakoPay is a Zambian payment API. With one integration a business can:

- **collect** money from customers through mobile money and the other
  channels enabled for the account (`GET /payment-rails` lists them; sandbox
  also offers simulated card, wallet and bank channels);
- **disburse** money from its SungakoPay balance to people;
- **refund** all or part of a successful collection;
- **read** transactions and **reconcile** its own records against SungakoPay's.

SungakoPay holds the ledger, fees, limits and payment approvals. Your
application asks for payments and reacts to their outcome. It never calculates
fees or balances itself.

## Rules an integration must follow

1. **Server-side only.** The API secret signs requests that move money. Keep it
   in server environment variables. Never put it in browser JavaScript, a
   mobile or Flutter app, a POS app, or source control. Mobile and web
   front-ends call *your* backend, and your backend calls SungakoPay.
2. **Amounts are decimal strings in major units**: `"250.00"` means K250.00.
   Never send integer minor units (`25000`) and never compute money with binary
   floating point. Keep amounts as strings or use a decimal type.
3. **`reference` is your idempotency key.** Generate it once per payment and
   store it before calling the API. It is unique per account (ignoring letter
   case and surrounding spaces), so a second request with the same reference is
   rejected with `409 DUPLICATE_TRANSACTION` instead of paying twice. Never
   generate a new reference to retry the same payment. See
   [Ambiguous outcomes](#ambiguous-outcomes-timeouts-and-lost-responses).
4. **Payments are asynchronous.** A new transaction is usually `pending`.
   `pending` and `processing` are not final. Only `successful` means money
   moved, and `failed` is final. Do not fulfil an order on `pending`.
5. **Learn the outcome from a verified webhook, then confirm it.** Verify the
   webhook signature over the raw body. `GET /transactions/{id}` is the
   authoritative state, so use it to confirm and to recover from missed
   webhooks.
6. **Use only the documented endpoints.** Do not invent endpoints, fields or
   status values. Look up `paymentRailId` with `GET /payment-rails`; do not
   hard-code IDs across environments.
7. **Never send card numbers, CVV or PINs** to SungakoPay or log them. Card
   collections return a hosted `paymentAction.url` that you redirect the
   customer to.
8. **Use sandbox first.** A key works only on the host of the environment it
   was created in, and sandbox rails are simulations that move no real money.

## Environments and credentials

| Environment | Base URL | Money |
|---|---|---|
| Sandbox | `https://sandbox.sungakopay.com/v1.0.0` | Simulated |
| Production | `https://api.sungakopay.com/v1.0.0` | Real |

Create an account at https://dashboard.sungakopay.com/signup. In the dashboard,
**Developer → API Keys** issues an API key and secret, and **Developer →
Webhooks** registers webhook endpoints and shows the webhook signing secret
(`whsec_…`) once.

Credentials are bound to the environment they were created in and cannot be
moved. Sandbox keys start `an_sbox_` (secret `ak_sbox_`) and production keys
`an_prod_` (secret `ak_prod_`). A key is accepted only on its own
environment's host: a sandbox key sent to `api.sungakopay.com`, or a production
key sent to `sandbox.sungakopay.com`, is rejected with `401
AUTHENTICATION_FAILED`. A sandbox key can never move real money.

Suggested environment variables:

```bash
SUNGAKOPAY_ENVIRONMENT=sandbox            # or production
SUNGAKOPAY_BASE_URL=https://sandbox.sungakopay.com/v1.0.0
SUNGAKOPAY_API_KEY=...
SUNGAKOPAY_API_SECRET=...
SUNGAKOPAY_WEBHOOK_SECRET=whsec_...
```

Production access depends on merchant onboarding and account permissions. SDKs and API calls
cannot bypass account permissions, payment capabilities or approval controls.
If an operation returns `403 FORBIDDEN`, the account is not permitted to do it
yet. Do not try to work around it.

## Request signing (HMAC-SHA256)

Every request sends four headers:

| Header | Value |
|---|---|
| `X-Api-Key` | Your API key |
| `X-Timestamp` | Unix time in **seconds** |
| `X-Nonce` | A new random **UUID v4** for every request, including retries |
| `X-Signature` | Lowercase hex HMAC-SHA256 of the canonical request, keyed with the API secret |

The canonical request is five fields joined by a single `\n`:

```text
METHOD
PATH
TIMESTAMP
NONCE
BODY
```

- `METHOD` is uppercase, for example `POST`.
- `PATH` is the URL path **including `/v1.0.0`** and **without the query
  string**, for example `/v1.0.0/transactions/collection`.
- `BODY` is the exact bytes sent. Serialise the JSON once, sign that string,
  and send that same string. Use an empty string when there is no body.
- The timestamp must be within 5 minutes in the past or 30 seconds in the
  future of server time, so keep the server clock synchronised (NTP).
- A nonce can be used once. A retried request needs a new nonce, timestamp and
  signature.

A `401 AUTHENTICATION_FAILED` almost always means one of these: a wrong secret,
a body re-serialised after signing, the query string included in `PATH`, a
missing `/v1.0.0`, a sandbox key used on production (or the reverse), or clock
skew.

## Integration flow

1. **List channels**: `GET /payment-rails` (optionally `?category=mobile_money`).
   Show the customer the channels and use the chosen `id` as `paymentRailId`.
2. **Create an order** in your database with status `awaiting_payment` and a
   unique `reference`.
3. **Collect**: `POST /transactions/collection`

   ```json
   {
     "amount": "250.00",
     "currencyCode": "ZMW",
     "paymentRailId": 3,
     "partyIdentifier": "260977123456",
     "reference": "ORDER-10042",
     "description": "Order 10042"
   }
   ```

   For mobile money, `partyIdentifier` is the customer's Zambian number, and
   its prefix must match the provider: Airtel 097/077, MTN 096/076, Zamtel
   095/075. The customer approves the prompt on their phone.
   Store the returned `id` on the order.
4. **Handle `paymentAction`** if present: `redirect` means send the customer
   to `paymentAction.url` (hosted card page); `bank_transfer` means show the
   returned bank instructions.
5. **Receive the webhook** `transaction.succeeded` or `transaction.failed`,
   verify it, deduplicate by event ID, then confirm with
   `GET /transactions/{id}` before fulfilling.
6. **Fallback**: if no webhook arrives in a few minutes, poll
   `GET /transactions/{id}` with growing intervals (for example 2s, 4s, 8s,
   up to 30s).

Disbursements (`POST /transactions/disbursement`, `partyIdentifier`
required) and refunds (`POST /transactions/refund` with `transactionId`,
`reference`, `reason` and an optional partial `amount`) follow the same
asynchronous pattern. `GET /transactions/{sourceId}/refund-summary` returns how
much of a collection can still be refunded.

## Ambiguous outcomes: timeouts and lost responses

A payment request can reach SungakoPay and be accepted even though your
application never receives the response (timeout, dropped connection, process
crash). SDKs never retry payment requests automatically for this reason.
Recover like this:

1. **Before sending**, save the payment in your database with its `reference`
   and a local state such as `submitting`.
2. **If the outcome is ambiguous** (timeout, network error, 5xx, or a crash
   before you stored the response), do not create a new payment and do not
   change the reference.
3. **Look it up**: `GET /transactions?reference=<your reference>`. The lookup
   matches the way duplicates are detected (ignoring letter case and
   surrounding spaces) and only searches your own account.
   - One result: the payment exists. Store its `id` and continue from its
     `status`.
   - No result: it was not created. Resend the **same** request with the
     **same** reference. If that returns `409 DUPLICATE_TRANSACTION`, another
     attempt got through in the meantime; look it up again.
   - The lookup itself fails: retry the lookup with backoff. Do not resend the
     payment until a lookup succeeds.
4. **Reconcile the final state**: wait for the webhook or poll
   `GET /transactions/{id}` until it is `successful` or `failed`.
5. **Daily**, reconcile your records with `POST /reconciliations` so a
   payment that slipped through every other check is still found.

The Go and TypeScript SDKs provide `FindByReference` / `findByReference` for
step 3.

## Responses and errors

Successful responses are wrapped:

```json
{ "success": true, "code": "SUCCESS", "message": "Request successful",
  "data": { "...": "..." }, "traceId": "0198fce3-...", "timestamp": "2026-08-20T10:30:00Z" }
```

Errors use the same envelope with `success: false`. Handle errors by `code`,
log `traceId`, and show the customer a friendly message rather than `message`.

| HTTP | `code` | What to do |
|---|---|---|
| 400 | `INVALID_REQUEST` | Fix the request; do not retry unchanged |
| 401 | `AUTHENTICATION_FAILED` | Check key, secret, environment, signing and clock |
| 400 | `AMOUNT_TOO_HIGH` | Amount is above the currency's maximum per transaction (the message states it); split the payment or contact SungakoPay |
| 402 | `INSUFFICIENT_FUNDS` | Balance too low for the disbursement |
| 403 | `FORBIDDEN` | Account not permitted; contact SungakoPay |
| 404 | `NOT_FOUND` | Wrong ID or not visible to these credentials |
| 409 | `DUPLICATE_TRANSACTION` | Reference already used; look up the original |
| 429 | `RATE_LIMIT_EXCEEDED` | Back off and retry later |
| 500/503 | `INTERNAL_ERROR` / `SERVICE_UNAVAILABLE` | GET: retry with backoff. Payment POST: look up by reference before retrying with the same reference |

## Webhooks

SungakoPay POSTs JSON to your HTTPS endpoint for `transaction.succeeded`,
`transaction.failed` and the dashboard's synthetic `webhook.test`.

Headers: `SungakoPay-Event-Id`, `SungakoPay-Event`, `SungakoPay-Timestamp`,
`SungakoPay-Signature` (`v1=<hex>`).

Verify before trusting anything:

1. Read the **raw body bytes**. Do not parse and re-encode the JSON first.
2. Compute `"v1=" + hex(HMAC-SHA256(webhook_secret, timestamp + "." + raw_body))`.
3. Compare with `SungakoPay-Signature` in constant time.
4. **Reject timestamps more than 5 minutes from now.** This limits how long a
   captured delivery can be replayed.
5. **Deduplicate by event `id`.** A valid signature proves the event came from
   SungakoPay. It does not prove you have not already processed it: SungakoPay
   retries deliveries, the same event can arrive twice, and a captured
   delivery can be replayed within the 5-minute window. Record the event `id`
   with a unique constraint in the same database transaction as the order
   update, and skip events you have already recorded.
6. **Make processing idempotent.** Only move an order forward (for example
   `awaiting_payment` → `paid`). Never pay out, ship or credit twice because
   an event arrived twice.
7. **Confirm with `GET /transactions/{id}`** before fulfilling. The webhook
   tells you something changed; the API is authoritative.
8. Respond `2xx` quickly and do slow work in a background job.

**Test events.** The dashboard's *Send test event* delivers `webhook.test`,
which has `"test": true` and no transaction. Events built with the website's
local webhook tool have IDs starting with `evt_local_` and `"test": true`.
SungakoPay never sends either marker on a real transaction event. Handle
`webhook.test` by responding `2xx` only; in production, ignore any event with
`"test": true`.

Failed deliveries are retried after 30s, 2m, 5m, 10m and 15m (6 attempts in
total).

```json
{
  "id": "evt_0198fce32b1d7c49b04d2b37a4cc6599",
  "type": "transaction.succeeded",
  "apiVersion": "2026-08-25",
  "createdAt": "2026-08-20T10:31:02.123456Z",
  "environment": "sandbox",
  "data": { "transaction": {
    "id": "0198fce3-2b1d-7c49-b04d-2b37a4cc6500", "reference": "ORDER-10042",
    "transactionType": "collection", "status": "successful",
    "amount": "250.00", "currencyCode": "ZMW", "platformFee": "2.50",
    "paymentRail": { "id": 3, "code": "airtel", "name": "Airtel Mobile Money" },
    "createdAt": "2026-08-20T10:30:00Z", "updatedAt": "2026-08-20T10:31:02Z"
  } }
}
```

## Sandbox test values

Sandbox mobile-money and bank channels decide the outcome from the last two
digits of the amount's minor units: `.02` declines, `.03` simulates provider
unavailability, `.04` delays then succeeds, `.05` delays then fails, and any
other value succeeds. For example `"10.00"` succeeds and `"10.02"` fails.

Sandbox card collections return a hosted page. Test cards: `4242424242420000`
succeeds, `4242424242420018` declines, `4242424242420026` simulates provider
unavailability, `4242424242420034` delays then succeeds, `4242424242420042`
delays then fails.

## SDKs

All SDKs are released together at the same version. They are pre-releases
(0.x may change in a minor version). Only `@sungakopay/sdk` 0.1.0 is published
so far; every other package below is **not yet published**.

| Language / framework | Package |
|---|---|
| TypeScript / Node.js (Express, Fastify, Bun, Deno, edge) | npm `@sungakopay/sdk` |
| Next.js (App Router: webhook and status route handlers) | npm `@sungakopay/nextjs` |
| React, Vue / Nuxt (payment status in the browser, no keys) | npm `@sungakopay/react`, `@sungakopay/vue` |
| PHP / Laravel | Packagist `sungakopay/sungakopay-php` |
| WordPress / WooCommerce | `sungakopay-woocommerce.zip` from the SDK repository's GitHub releases |
| Python (Django, Flask, FastAPI) | PyPI `sungakopay` |
| Go | `github.com/Sungako/sungakopay-sdk/go` |
| Java, Kotlin (Spring, Ktor) | Maven `com.sungakopay:sungakopay-java`, `com.sungakopay:sungakopay-kotlin` |
| C# / .NET | NuGet `SungakoPay` |
| Ruby (Rails, Sinatra) | RubyGems `sungakopay` |
| Rust | crates.io `sungakopay` |
| Swift (server: Vapor, Hummingbird) | SwiftPM `https://github.com/Sungako/sungakopay-sdk.git` |
| Dart (server) and SungakoPay POS terminals | pub.dev `sungakopay` |

Every SDK signs requests, never retries a payment POST, takes amounts only as
decimal strings, and refuses a key from another environment before sending
anything.

Until a package is published, use the HTTP API with the recipes below. They
are tested against the signing test vectors.

### Go (once published)

```go
client, err := sungakopay.NewClient(sungakopay.Config{
	APIKey: os.Getenv("SUNGAKOPAY_API_KEY"), APISecret: os.Getenv("SUNGAKOPAY_API_SECRET"),
	Environment: sungakopay.Sandbox,
})
tx, err := client.Transactions.Collect(ctx, sungakopay.CollectionRequest{
	Amount: "250.00", CurrencyCode: "ZMW", PaymentRailId: 3,
	PartyIdentifier: sungakopay.String("260977123456"), Reference: "ORDER-10042",
})
// Webhooks: event, err := webhook.ConstructEvent(rawBody, r.Header, os.Getenv("SUNGAKOPAY_WEBHOOK_SECRET"))
```

### TypeScript / Node.js (once published)

```ts
import { SungakoPay, verifyWebhook } from "@sungakopay/sdk";

const sungako = new SungakoPay({
  apiKey: process.env.SUNGAKOPAY_API_KEY!, apiSecret: process.env.SUNGAKOPAY_API_SECRET!,
  environment: "sandbox",
});
const tx = await sungako.transactions.collect({
  amount: "250.00", currencyCode: "ZMW", paymentRailId: 3,
  partyIdentifier: "260977123456", reference: "ORDER-10042",
});
// Express: app.post("/webhooks/sungakopay", express.raw({ type: "application/json" }), async (req, res) => {
//   const event = await verifyWebhook(req.body, req.headers, process.env.SUNGAKOPAY_WEBHOOK_SECRET!); ... });
```

### Laravel (PHP 8.1+)

`config/services.php`:

```php
'sungakopay' => [
    'base_url' => env('SUNGAKOPAY_BASE_URL', 'https://sandbox.sungakopay.com/v1.0.0'),
    'key' => env('SUNGAKOPAY_API_KEY'),
    'secret' => env('SUNGAKOPAY_API_SECRET'),
    'webhook_secret' => env('SUNGAKOPAY_WEBHOOK_SECRET'),
],
```

`app/Services/SungakoPay.php`:

```php
<?php

namespace App\Services;

use Illuminate\Http\Client\Response;
use Illuminate\Support\Facades\Http;
use Illuminate\Support\Str;
use RuntimeException;

final class SungakoPay
{
    /** Amounts are decimal strings such as "250.00". Never pass floats. */
    public function collect(array $payload): array
    {
        return $this->send('POST', '/transactions/collection', $payload);
    }

    public function disburse(array $payload): array
    {
        return $this->send('POST', '/transactions/disbursement', $payload);
    }

    public function refund(array $payload): array
    {
        return $this->send('POST', '/transactions/refund', $payload);
    }

    public function transaction(string $id): array
    {
        return $this->send('GET', '/transactions/' . rawurlencode($id));
    }

    public function paymentRails(?string $category = null): array
    {
        return $this->send('GET', '/payment-rails', null, array_filter(['category' => $category]));
    }

    private function send(string $method, string $path, ?array $payload = null, array $query = []): array
    {
        $url = rtrim(config('services.sungakopay.base_url'), '/') . $path;
        $body = $payload === null ? '' : json_encode($payload, JSON_THROW_ON_ERROR | JSON_UNESCAPED_SLASHES | JSON_UNESCAPED_UNICODE);
        $timestamp = (string) time();
        $nonce = (string) Str::uuid(); // UUID v4, new for every request
        $signature = hash_hmac('sha256', implode("\n", [$method, parse_url($url, PHP_URL_PATH), $timestamp, $nonce, $body]), config('services.sungakopay.secret'));

        $request = Http::timeout(30)->acceptJson()->withHeaders([
            'X-Api-Key' => config('services.sungakopay.key'),
            'X-Timestamp' => $timestamp,
            'X-Nonce' => $nonce,
            'X-Signature' => $signature,
        ]);
        if ($payload !== null) {
            $request = $request->withBody($body, 'application/json'); // send exactly the signed bytes
        }
        /** @var Response $response */
        $response = $request->send($method, $url, $query ? ['query' => $query] : []);

        if ($response->failed()) {
            throw new RuntimeException(sprintf('SungakoPay %d %s: %s (trace %s)', $response->status(),
                $response->json('code', 'HTTP_ERROR'), $response->json('message', 'request failed'), $response->json('traceId', '-')));
        }
        return $response->json('data');
    }
}
```

`routes/api.php` (API routes are not CSRF-protected):

```php
Route::post('/webhooks/sungakopay', \App\Http\Controllers\SungakoPayWebhookController::class);
```

`app/Http/Controllers/SungakoPayWebhookController.php`:

```php
<?php

namespace App\Http\Controllers;

use App\Jobs\HandleSungakoPayEvent;
use Illuminate\Http\Request;

class SungakoPayWebhookController
{
    public function __invoke(Request $request)
    {
        $payload = $request->getContent(); // raw bytes, never re-encoded
        $timestamp = (string) $request->header('SungakoPay-Timestamp');
        $signature = (string) $request->header('SungakoPay-Signature');

        if (! ctype_digit($timestamp) || abs(time() - (int) $timestamp) > 300) {
            abort(400, 'Stale webhook');
        }
        $expected = 'v1=' . hash_hmac('sha256', $timestamp . '.' . $payload, config('services.sungakopay.webhook_secret'));
        if (! hash_equals($expected, $signature)) {
            abort(400, 'Invalid signature');
        }

        // The job must deduplicate by $event['id'] (for example a unique column)
        // and confirm with SungakoPay::transaction() before fulfilling an order.
        HandleSungakoPayEvent::dispatch(json_decode($payload, true, flags: JSON_THROW_ON_ERROR));

        return response()->noContent();
    }
}
```

### Python (3.10+, `pip install httpx`)

```python
import hashlib, hmac, json, os, time, uuid
from urllib.parse import urlsplit

import httpx

BASE_URL = os.environ.get("SUNGAKOPAY_BASE_URL", "https://sandbox.sungakopay.com/v1.0.0")

def signature(secret: str, method: str, path: str, timestamp: str, nonce: str, body: bytes) -> str:
    message = b"\n".join([method.upper().encode(), path.encode(), timestamp.encode(), nonce.encode(), body])
    return hmac.new(secret.encode(), message, hashlib.sha256).hexdigest()

def sungakopay(method: str, path: str, payload: dict | None = None, params: dict | None = None) -> dict:
    url = BASE_URL.rstrip("/") + path
    body = b"" if payload is None else json.dumps(payload, separators=(",", ":"), ensure_ascii=False).encode()
    timestamp, nonce = str(int(time.time())), str(uuid.uuid4())
    headers = {
        "X-Api-Key": os.environ["SUNGAKOPAY_API_KEY"],
        "X-Timestamp": timestamp,
        "X-Nonce": nonce,
        "X-Signature": signature(os.environ["SUNGAKOPAY_API_SECRET"], method, urlsplit(url).path, timestamp, nonce, body),
        "Accept": "application/json",
    }
    if payload is not None:
        headers["Content-Type"] = "application/json"
    response = httpx.request(method, url, content=body or None, params=params, headers=headers, timeout=30)
    envelope = response.json()
    if response.is_error:
        raise RuntimeError(f"SungakoPay {response.status_code} {envelope.get('code')}: {envelope.get('message')} (trace {envelope.get('traceId')})")
    return envelope["data"]

def webhook_valid(secret: str, timestamp: str, payload: bytes, header: str) -> bool:
    if not timestamp.isdigit() or abs(time.time() - int(timestamp)) > 300:
        return False
    expected = "v1=" + hmac.new(secret.encode(), timestamp.encode() + b"." + payload, hashlib.sha256).hexdigest()
    return hmac.compare_digest(expected, header)

# tx = sungakopay("POST", "/transactions/collection", {"amount": "250.00", "currencyCode": "ZMW",
#     "paymentRailId": 3, "partyIdentifier": "260977123456", "reference": "ORDER-10042"})
```

## Flutter and mobile apps

Never call the SungakoPay API from a Flutter, Android, iOS or web app. Anything
shipped in an app, including an API secret, can be extracted from it, and the
secret can move money. The Dart SDK refuses to run in Flutter or on the web
for this reason, and the Swift SDK does not build for iOS. (The one exception
is the SungakoPay POS app, which signs with its own terminal credentials bound
to one device. Terminal mode is only for SungakoPay POS terminals.)

For the app's status screen, `@sungakopay/react` and `@sungakopay/vue` poll
**your** backend, never SungakoPay.

Instead:

1. The app sends the order to **your backend** with your own user
   authentication (for example `POST /orders/{id}/pay`). It never sends an
   amount the backend should trust: the backend looks the amount up from the
   order.
2. Your backend creates the payment with an SDK and a unique `reference`,
   stores the transaction ID and returns only what the app needs to show
   (status and a message).
3. The app shows "Approve the payment on your phone" and asks **your backend**
   for the order status, or listens on your own push channel.
4. Your backend learns the result from the signed webhook (confirmed with
   `GET /transactions/{id}`) and marks the order paid.

## AI coding assistants

An assistant such as Claude Code, Cursor, Copilot or Codex integrates
SungakoPay correctly when it follows the rules at the top of this guide. Point
it at this guide (or at https://sungakopay.com/developers/llms.txt) before it
writes code.

Two aids are in pre-release and not yet published: a rules file to copy into
your project (`ai/sungakopay-rules.md`) and an MCP server (`@sungakopay/mcp`)
with the guide, the API reference, signed test webhooks and read-only sandbox
lookups. Both will be linked from the [SDKs page](https://sungakopay.com/sdks.html)
when published.

## Checklist before going live

- Secrets only in server environment variables; none in client code or git.
- Production base URL and production credentials together.
- Every payment has a stored unique `reference`, and retries reuse it.
- Orders are fulfilled only on `successful`, confirmed with
  `GET /transactions/{id}`.
- The webhook handler verifies the raw body, checks the timestamp,
  deduplicates by event ID and responds quickly.
- `traceId` is logged for every failed call.
- A reconciliation job compares your records with `POST /reconciliations`.
