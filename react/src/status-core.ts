// Copyright 2026 Sungako Technologies
// SPDX-License-Identifier: Apache-2.0
//
// Shared by @sungakopay/react and @sungakopay/vue. scripts/generate.sh copies
// this file into each package; edit it here, never in the copies.
//
// Runs in the browser and talks only to YOUR backend (for example the route
// made by @sungakopay/nextjs createStatusHandler). It never holds API keys.

/** What your status endpoint returns: a safe subset of the transaction. */
export interface PaymentStatusSnapshot {
  id: string;
  status: "pending" | "successful" | "failed" | (string & {});
  amount?: string;
  currencyCode?: string;
  reference?: string;
  failureReason?: string | null;
}

export interface PaymentStatusOptions {
  /** Your backend route. Default "/api/sungakopay/status"; called as `${endpoint}?id=…`. */
  endpoint?: string;
  /** First poll interval. Default 2000 ms, doubling up to maxIntervalMs. */
  intervalMs?: number;
  maxIntervalMs?: number;
  /** Stop polling after this long. Default 10 minutes. The payment may still complete later. */
  timeoutMs?: number;
  /** Extra headers, such as a CSRF token. Cookies are sent for same-origin endpoints. */
  headers?: Record<string, string>;
  fetch?: typeof fetch;
}

/** Thrown when the status endpoint rejects the request (4xx): polling more will not help. */
export class PaymentStatusError extends Error {
  constructor(message: string, readonly status: number) {
    super(message);
    this.name = "PaymentStatusError";
  }
}

/** Polling stopped before the payment was final. It is still in progress, not failed. */
export class PaymentStatusTimeoutError extends Error {
  constructor(readonly last: PaymentStatusSnapshot | null) {
    super("SungakoPay: the payment is still in progress.");
    this.name = "PaymentStatusTimeoutError";
  }
}

export const isFinalStatus = (status: string | undefined): boolean => status === "successful" || status === "failed";

function sleep(ms: number, signal?: AbortSignal): Promise<void> {
  return new Promise((resolve, reject) => {
    if (signal?.aborted) return reject(signal.reason);
    const t = setTimeout(() => {
      signal?.removeEventListener("abort", onAbort);
      resolve();
    }, ms);
    const onAbort = () => {
      clearTimeout(t);
      reject(signal?.reason);
    };
    signal?.addEventListener("abort", onAbort, { once: true });
  });
}

/**
 * Polls your status endpoint until the payment is successful or failed. Calls
 * onUpdate with every snapshot. Network errors and 5xx are retried; a 4xx
 * stops with PaymentStatusError. Display only: fulfil orders on your server
 * from the verified webhook, never because the browser says so.
 */
export async function pollPaymentStatus(
  transactionId: string,
  options: PaymentStatusOptions = {},
  onUpdate: (snapshot: PaymentStatusSnapshot) => void = () => {},
  signal?: AbortSignal,
): Promise<PaymentStatusSnapshot> {
  const doFetch = options.fetch ?? globalThis.fetch.bind(globalThis);
  const endpoint = options.endpoint ?? "/api/sungakopay/status";
  const url = `${endpoint}${endpoint.includes("?") ? "&" : "?"}id=${encodeURIComponent(transactionId)}`;
  const deadline = Date.now() + (options.timeoutMs ?? 600_000);
  let interval = options.intervalMs ?? 2000;
  let last: PaymentStatusSnapshot | null = null;
  for (;;) {
    try {
      const res = await doFetch(url, { headers: { Accept: "application/json", ...options.headers }, credentials: "same-origin", signal });
      if (res.status >= 400 && res.status < 500 && res.status !== 429) {
        throw new PaymentStatusError(`SungakoPay: status endpoint answered ${res.status}.`, res.status);
      }
      if (res.ok) {
        const snapshot = (await res.json()) as PaymentStatusSnapshot;
        last = snapshot;
        onUpdate(snapshot);
        if (isFinalStatus(snapshot.status)) return snapshot;
      }
    } catch (e) {
      if (e instanceof PaymentStatusError || signal?.aborted) throw e;
      // Network error: keep polling.
    }
    const remaining = deadline - Date.now();
    if (remaining <= 0) throw new PaymentStatusTimeoutError(last);
    await sleep(Math.min(interval, remaining), signal);
    interval = Math.min(interval * 2, options.maxIntervalMs ?? 15_000);
  }
}
