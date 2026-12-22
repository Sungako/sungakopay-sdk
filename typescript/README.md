# SungakoPay Node.js / TypeScript SDK

> Pre-release (0.x): the API surface may change in a minor version.

```bash
npm install @sungakopay/sdk
```

Node.js 20+, Bun, Deno and edge runtimes. No runtime dependencies. Server-side
only: the client refuses to start in a browser, because the API secret can move
money.

```ts
import { SungakoPay, SungakoPayError } from "@sungakopay/sdk";

const sungako = new SungakoPay({
  apiKey: process.env.SUNGAKOPAY_API_KEY!,
  apiSecret: process.env.SUNGAKOPAY_API_SECRET!,
  environment: "sandbox", // or "production"
});

try {
  const tx = await sungako.transactions.collect({
    amount: "250.00",            // decimal string, never minor units
    currencyCode: "ZMW",
    paymentRailId: 3,            // from sungako.paymentRails.list()
    partyIdentifier: "260977123456",
    reference: "ORDER-10042",    // unique; reuse it when retrying
  });
  if (tx.paymentAction?.type === "redirect") {
    // send the customer to tx.paymentAction.url
  }
} catch (err) {
  if (err instanceof SungakoPayError && err.isDuplicate) {
    // already accepted: use the original payment
    const original = await sungako.transactions.findByReference("ORDER-10042");
  } else throw err;
}
```

## Ambiguous outcomes

If `collect` or `disburse` times out or the connection drops, you do not know
whether SungakoPay accepted the payment. Do not create another one.

1. Keep the same `reference`. It is your idempotency key: SungakoPay accepts
   each reference once per account and answers a repeat with
   `DUPLICATE_TRANSACTION`.
2. Look the payment up: `await sungako.transactions.findByReference(ref)`.
3. If it returns `null`, the request never arrived. Submit it again with the
   same reference.
4. Otherwise follow that transaction to a final state with a webhook or
   `waitForFinal`, and reconcile from it.

```ts
import { TransactionNotFinalError } from "@sungakopay/sdk";

try {
  const final = await sungako.transactions.waitForFinal(tx.id, { timeoutMs: 120_000 });
} catch (err) {
  if (err instanceof TransactionNotFinalError) {
    // still in progress: keep err.lastTransaction?.id and rely on the webhook
  } else throw err;
}
```

`waitForFinal` polls with exponential backoff and jitter (2 s, doubling to at
most 30 s) for at most 10 minutes by default, and accepts an `AbortSignal`. It
stops at once on a 4xx error other than 429.

## Webhooks (Express)

```ts
import express from "express";
import { verifyWebhook, WebhookVerificationError } from "@sungakopay/sdk";

app.post("/webhooks/sungakopay", express.raw({ type: "application/json" }), async (req, res) => {
  try {
    const event = await verifyWebhook(req.body, req.headers, process.env.SUNGAKOPAY_WEBHOOK_SECRET!);
    // A valid signature proves SungakoPay sent it, not that it is new.
    // Deduplicate by event.id, confirm with sungako.transactions.get, then fulfil.
    res.sendStatus(204);
  } catch (err) {
    if (err instanceof WebhookVerificationError) return res.sendStatus(400);
    throw err;
  }
});
```

Use the raw body. `express.json()` re-encodes it and the signature will not match.

## Behaviour

- Every request is signed with a fresh nonce and timestamp (Web Crypto).
- GET requests are retried on network errors, 429, 502, 503 and 504. Payment
  POSTs are never retried automatically.
- `sungako.request("operationId", …)` calls any operation in the contract,
  with types generated from the OpenAPI document.

## Licence

Apache License 2.0. See [LICENSE](LICENSE) and [NOTICE](NOTICE).
