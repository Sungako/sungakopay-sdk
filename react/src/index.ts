// Copyright 2026 Sungako Technologies
// SPDX-License-Identifier: Apache-2.0

import { useEffect, useRef, useState } from "react";
import { isFinalStatus, pollPaymentStatus, type PaymentStatusOptions, type PaymentStatusSnapshot } from "./status-core.js";

export * from "./status-core.js";

export interface PaymentStatusState {
  transaction: PaymentStatusSnapshot | null;
  status: PaymentStatusSnapshot["status"] | null;
  isFinal: boolean;
  isPolling: boolean;
  error: Error | null;
}

/**
 * Shows a payment's progress in React. Polls YOUR backend (see
 * @sungakopay/nextjs createStatusHandler, or any route that returns
 * PaymentStatusSnapshot), never SungakoPay directly: API keys stay on the
 * server. Display only: fulfil orders from the verified webhook.
 *
 * ```tsx
 * const { status, error } = usePaymentStatus(transactionId);
 * if (status === "successful") return <p>Paid. Thank you!</p>;
 * if (status === "failed") return <p>The payment did not go through.</p>;
 * return <p>Approve the payment on your phone…</p>;
 * ```
 */
export function usePaymentStatus(transactionId: string | null | undefined, options: PaymentStatusOptions = {}): PaymentStatusState {
  const [state, setState] = useState<PaymentStatusState>({ transaction: null, status: null, isFinal: false, isPolling: false, error: null });
  const optionsRef = useRef(options);
  optionsRef.current = options;

  useEffect(() => {
    if (!transactionId) return;
    const controller = new AbortController();
    setState({ transaction: null, status: null, isFinal: false, isPolling: true, error: null });
    pollPaymentStatus(
      transactionId,
      optionsRef.current,
      (t) => setState({ transaction: t, status: t.status, isFinal: isFinalStatus(t.status), isPolling: !isFinalStatus(t.status), error: null }),
      controller.signal,
    ).catch((error: unknown) => {
      if (controller.signal.aborted) return;
      setState((s) => ({ ...s, isPolling: false, error: error instanceof Error ? error : new Error(String(error)) }));
    });
    return () => controller.abort();
  }, [transactionId, options.endpoint]);

  return state;
}
