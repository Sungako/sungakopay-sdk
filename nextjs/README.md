# @sungakopay/nextjs

Next.js (App Router) helpers: a server-only client, a webhook Route Handler and the payment-status route that `@sungakopay/react` polls.

```bash
npm install @sungakopay/nextjs @sungakopay/react
```

Importing it into a Client Component fails the build (`server-only`), so the API secret cannot reach the browser.

`.env.local`:

```bash
SUNGAKOPAY_API_KEY=an_sbox_...
SUNGAKOPAY_API_SECRET=ak_sbox_...
SUNGAKOPAY_ENVIRONMENT=sandbox
SUNGAKOPAY_WEBHOOK_SECRET=whsec_...
```

Start a payment in a Server Action:

```ts
"use server";
import { sungakoPayFromEnv } from "@sungakopay/nextjs";

export async function pay(orderId: string, phone: string, railId: number) {
  const order = await db.orders.get(orderId);           // amounts come from your database, never the browser
  const tx = await sungakoPayFromEnv().transactions.collect({
    amount: order.total,                                 // decimal string such as "250.00"
    currencyCode: "ZMW", paymentRailId: railId, partyIdentifier: phone,
    reference: `ORDER-${order.id}`,
  });
  await db.orders.setTransaction(order.id, tx.id);
  return tx.id;
}
```

`app/api/sungakopay/webhook/route.ts`:

```ts
import { createWebhookHandler, sungakoPayFromEnv } from "@sungakopay/nextjs";

export const POST = createWebhookHandler({
  onEvent: async (event) => {
    if (event.type === "webhook.test" || await db.events.seen(event.id)) return;
    const tx = await sungakoPayFromEnv().transactions.get(event.data.transaction.id); // confirm before fulfilling
    await db.orders.applyPayment(tx);
    await db.events.markSeen(event.id);
  },
});
```

`app/api/sungakopay/status/route.ts`:

```ts
import { createStatusHandler } from "@sungakopay/nextjs";

export const GET = createStatusHandler({
  // Required: only the order's owner may see its payment.
  authorize: async (req, transactionId) => (await currentUserOwnsTransaction(req, transactionId)),
});
```

It returns only `id`, `status`, `amount`, `currencyCode`, `reference` and `failureReason`, never the customer's phone number or fees. Everything from `@sungakopay/sdk` is re-exported.

> **Pre-release (0.x).** The API may change in a minor version until 1.0. Not yet published to the registry.

## More

- [Integration guide](https://sungakopay.com/developers/integration-guide.md): flows, errors, webhooks and going live.
- [API reference (OpenAPI)](https://sungakopay.com/developers/openapi.yaml).
- Security issues: see [SECURITY.md](https://github.com/Sungako/sungakopay-sdk/security/policy).

Apache-2.0. See LICENSE and NOTICE.
