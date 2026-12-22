// Copyright 2026 Sungako Technologies
// SPDX-License-Identifier: Apache-2.0

import { computed, getCurrentScope, onScopeDispose, readonly, ref, toValue, watch, type MaybeRefOrGetter } from "vue";
import { isFinalStatus, pollPaymentStatus, type PaymentStatusOptions, type PaymentStatusSnapshot } from "./status-core.js";

export * from "./status-core.js";

/**
 * Shows a payment's progress in Vue or Nuxt. Polls YOUR backend (any route
 * returning PaymentStatusSnapshot), never SungakoPay directly: API keys stay
 * on the server. Display only: fulfil orders from the verified webhook.
 *
 * ```vue
 * <script setup lang="ts">
 * const { status, error } = usePaymentStatus(() => props.transactionId);
 * </script>
 * ```
 */
export function usePaymentStatus(transactionId: MaybeRefOrGetter<string | null | undefined>, options: PaymentStatusOptions = {}) {
  const transaction = ref<PaymentStatusSnapshot | null>(null);
  const error = ref<Error | null>(null);
  const isPolling = ref(false);
  let controller: AbortController | null = null;

  const stop = () => {
    controller?.abort();
    controller = null;
  };

  watch(
    () => toValue(transactionId),
    (id) => {
      stop();
      transaction.value = null;
      error.value = null;
      if (!id) {
        isPolling.value = false;
        return;
      }
      const c = new AbortController();
      controller = c;
      isPolling.value = true;
      pollPaymentStatus(id, options, (t) => {
        transaction.value = t;
        isPolling.value = !isFinalStatus(t.status);
      }, c.signal).catch((e: unknown) => {
        if (c.signal.aborted) return;
        isPolling.value = false;
        error.value = e instanceof Error ? e : new Error(String(e));
      });
    },
    { immediate: true },
  );

  if (getCurrentScope()) onScopeDispose(stop);

  return {
    transaction: readonly(transaction),
    status: computed(() => transaction.value?.status ?? null),
    isFinal: computed(() => isFinalStatus(transaction.value?.status)),
    isPolling: readonly(isPolling),
    error: readonly(error),
    stop,
  };
}
