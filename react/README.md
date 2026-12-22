# @sungakopay/react

React hooks that show a payment's progress. They poll **your** backend, never SungakoPay: API keys stay on your server.

```bash
npm install @sungakopay/react
```

```tsx
import { usePaymentStatus } from "@sungakopay/react";

function PaymentProgress({ transactionId }: { transactionId: string }) {
  const { status, error } = usePaymentStatus(transactionId, { endpoint: "/api/sungakopay/status" });
  if (error) return <p>We could not check the payment. Refresh to try again.</p>;
  if (status === "successful") return <p>Paid. Thank you!</p>;
  if (status === "failed") return <p>The payment did not go through.</p>;
  return <p>Approve the payment on your phone…</p>;
}
```

The endpoint returns `{ id, status, amount, currencyCode, reference, failureReason }`. With Next.js, `createStatusHandler` from `@sungakopay/nextjs` builds it. Elsewhere, call `transactions.get` with a server SDK and return those fields, **after checking the transaction belongs to the signed-in customer**.

The hook is for display only. Fulfil orders on your server from the verified webhook, never because the browser says a payment succeeded.

Polling backs off from 2 s to 15 s and stops after 10 minutes (`PaymentStatusTimeoutError`: the payment is still in progress, not failed). A 4xx from your endpoint stops it with `PaymentStatusError`.

> **Pre-release (0.x).** The API may change in a minor version until 1.0. Not yet published to the registry.

## More

- [Integration guide](https://sungakopay.com/developers/integration-guide.md): flows, errors, webhooks and going live.
- [API reference (OpenAPI)](https://sungakopay.com/developers/openapi.yaml).
- Security issues: see [SECURITY.md](https://github.com/Sungako/sungakopay-sdk/security/policy).

Apache-2.0. See LICENSE and NOTICE.
