# @sungakopay/vue

Vue 3 and Nuxt composables that show a payment's progress. They poll **your** backend, never SungakoPay: API keys stay on your server.

```bash
npm install @sungakopay/vue
```

```vue
<script setup lang="ts">
import { usePaymentStatus } from "@sungakopay/vue";
const props = defineProps<{ transactionId: string }>();
const { status, error } = usePaymentStatus(() => props.transactionId, { endpoint: "/api/sungakopay/status" });
</script>

<template>
  <p v-if="error">We could not check the payment. Refresh to try again.</p>
  <p v-else-if="status === 'successful'">Paid. Thank you!</p>
  <p v-else-if="status === 'failed'">The payment did not go through.</p>
  <p v-else>Approve the payment on your phone…</p>
</template>
```

The endpoint returns `{ id, status, amount, currencyCode, reference, failureReason }`. In Nuxt, write it as a server route (`server/api/sungakopay/status.get.ts`) with the Node SDK (`@sungakopay/sdk`), and check that the transaction belongs to the signed-in customer before returning it.

The composable is for display only: fulfil orders on your server from the verified webhook. Polling stops when the component unmounts or the id changes.

> **Pre-release (0.x).** The API may change in a minor version until 1.0. Not yet published to the registry.

## More

- [Integration guide](https://sungakopay.com/developers/integration-guide.md): flows, errors, webhooks and going live.
- [API reference (OpenAPI)](https://sungakopay.com/developers/openapi.yaml).
- Security issues: see [SECURITY.md](https://github.com/Sungako/sungakopay-sdk/security/policy).

Apache-2.0. See LICENSE and NOTICE.
