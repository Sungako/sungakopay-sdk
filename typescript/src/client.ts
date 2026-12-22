// Copyright 2026 Sungako Technologies
// SPDX-License-Identifier: Apache-2.0

import type { components, operations, paths } from "./generated/schema.js";
import { SungakoPayError, TransactionNotFinalError } from "./errors.js";
import { signedHeaders } from "./signing.js";
import { VERSION } from "./version.js";

export type Schemas = components["schemas"];
export type Transaction = Schemas["TransactionResponse"];
export type TransactionStatus = Transaction["status"];
export type CollectionRequest = Schemas["CollectionRequest"];
export type DisbursementRequest = Schemas["DisburseOrCollectRequest"];
export type RefundRequest = Schemas["RefundRequest"];
export type RefundSummary = Schemas["RefundSummary"];
export type PaymentRail = Schemas["PaymentRail"];
export type Pagination = Schemas["Pagination"];
export type Reconciliation = Schemas["Reconciliation"];
export type ReconciliationRequest = Schemas["ReconciliationRequest"];
export type ReconciliationItem = Schemas["ReconciliationItem"];

export const environments = {
  /** Simulated payment rails. No real money moves. */
  sandbox: "https://sandbox.sungakopay.com/v1.0.0",
  /** Real money. */
  production: "https://api.sungakopay.com/v1.0.0",
} as const;

export interface SungakoPayOptions {
  apiKey: string;
  apiSecret: string;
  environment: keyof typeof environments;
  /** Overrides `environment`, for example for a local mock. Must include /v1.0.0. */
  baseUrl?: string;
  /** Retries for GET requests on network errors, 429, 502, 503 and 504. Default 2. */
  maxRetries?: number;
  /** Per-request timeout in milliseconds. Default 30000. */
  timeoutMs?: number;
  /** Appended to the User-Agent, for example "my-shop/1.4". */
  appInfo?: string;
  fetch?: typeof fetch;
  /**
   * The SDK refuses to run in a browser because the API secret would be
   * exposed to every visitor. Do not set this for real credentials.
   */
  dangerouslyAllowBrowser?: boolean;
}

export interface Page<T> {
  items: T[];
  pagination: Pagination;
}

type Method = "GET" | "POST";
type Query = Record<string, string | number | boolean | undefined>;

// Every operation in the generated contract must be routed here. Adding or
// removing an operation in the spec is a compile error until this table and
// the wrappers below are updated.
const routes = {
  listCountries: ["GET", "/countries"],
  getCountry: ["GET", "/countries/{id}"],
  getCurrency: ["GET", "/currencies/{id}"],
  listCurrencyCodes: ["GET", "/currency-codes"],
  listPaymentRails: ["GET", "/payment-rails"],
  getPaymentRail: ["GET", "/payment-rails/{id}"],
  listReconciliations: ["GET", "/reconciliations"],
  createReconciliation: ["POST", "/reconciliations"],
  getReconciliation: ["GET", "/reconciliations/{id}"],
  listReconciliationItems: ["GET", "/reconciliations/{id}/items"],
  reportReconciliation: ["POST", "/reconciliations/{id}/report"],
  listStatuses: ["GET", "/statuses"],
  getStatus: ["GET", "/statuses/{id}"],
  listTransactionTypes: ["GET", "/transaction-types"],
  getTransactionType: ["GET", "/transaction-types/{id}"],
  listTransactions: ["GET", "/transactions"],
  createCollection: ["POST", "/transactions/collection"],
  createDisbursement: ["POST", "/transactions/disbursement"],
  createRefund: ["POST", "/transactions/refund"],
  getTransaction: ["GET", "/transactions/{id}"],
  getRefundSummary: ["GET", "/transactions/{sourceId}/refund-summary"],
} as const satisfies Record<keyof operations, readonly [Method, keyof paths]>;

type OperationId = keyof typeof routes;
type JsonOf<R> = R extends { content: { "application/json": infer B } } ? B : never;
type Success<K extends OperationId> = JsonOf<
  operations[K]["responses"] extends infer R ? (200 extends keyof R ? R[200] : 201 extends keyof R ? R[201] : never) : never
>;
type BodyOf<K extends OperationId> = operations[K] extends { requestBody: infer B } ? JsonOf<B> : never;
type QueryOf<K extends OperationId> = operations[K]["parameters"] extends { query?: infer Q } ? Q : never;

/** A transaction is final when it is successful or failed. */
/**
 * Fails fast when a key is used against another environment's host. The API
 * enforces this too (401); checking here gives a clear message instead.
 * Keys start an_prod_ (production) or an_sbox_ (sandbox and development).
 */
export function checkKeyEnvironment(apiKey: string, host: string): void {
  const hostEnv = ({ "api.sungakopay.com": "production", "sandbox.sungakopay.com": "sandbox", "api-development.sungakopay.com": "development" } as Record<string, string>)[host.toLowerCase()];
  const keyEnv = apiKey.startsWith("an_prod_") ? "production" : apiKey.startsWith("an_sbox_") ? "sandbox" : undefined;
  if (!hostEnv || !keyEnv) return;
  if ((keyEnv === "production") !== (hostEnv === "production")) {
    throw new Error(`SungakoPay: this is a ${keyEnv} API key, but the client is set to ${hostEnv} (${host}). A key only works in the environment it was created in.`);
  }
}

export function isFinal(status: TransactionStatus): boolean {
  return status === "successful" || status === "failed";
}

/**
 * SungakoPay Partner API client. Use it only on a server you control.
 *
 * ```ts
 * const sungako = new SungakoPay({ apiKey, apiSecret, environment: "sandbox" });
 * const tx = await sungako.transactions.collect({ amount: "250.00", currencyCode: "ZMW",
 *   paymentRailId: 3, partyIdentifier: "260977123456", reference: "INV-12345" });
 * ```
 *
 * It adds no payment rules of its own: amounts, fees, limits, permissions and
 * approvals are decided by the API.
 */
export class SungakoPay {
  readonly transactions: Transactions;
  readonly paymentRails: PaymentRails;
  readonly reconciliations: Reconciliations;
  readonly reference: ReferenceData;

  private readonly baseUrl: URL;
  private readonly fetchImpl: typeof fetch;
  private readonly userAgent: string;

  constructor(private readonly options: SungakoPayOptions) {
    if (!options?.apiKey || !options.apiSecret) throw new Error("SungakoPay: apiKey and apiSecret are required.");
    const isBrowser = typeof (globalThis as { window?: unknown }).window !== "undefined" && typeof (globalThis as { document?: unknown }).document !== "undefined";
    if (isBrowser && !options.dangerouslyAllowBrowser) {
      throw new Error("SungakoPay: this SDK must run on your server. In a browser your API secret would be visible to every visitor.");
    }
    const base = options.baseUrl ?? environments[options.environment];
    if (!base) throw new Error('SungakoPay: set environment to "sandbox" or "production".');
    this.baseUrl = new URL(base.endsWith("/") ? base : `${base}/`);
    checkKeyEnvironment(options.apiKey, this.baseUrl.hostname);
    this.fetchImpl = options.fetch ?? globalThis.fetch.bind(globalThis);
    this.userAgent = `sungakopay-node/${VERSION}${options.appInfo ? ` ${options.appInfo}` : ""}`;
    this.transactions = new Transactions(this);
    this.paymentRails = new PaymentRails(this);
    this.reconciliations = new Reconciliations(this);
    this.reference = new ReferenceData(this);
  }

  /** Calls any operation in the contract by its operationId. */
  async request<K extends OperationId>(
    operation: K,
    opts: { path?: Record<string, string>; query?: QueryOf<K>; body?: BodyOf<K>; signal?: AbortSignal } = {},
  ): Promise<Success<K>> {
    const [method, template] = routes[operation];
    const relative = template.replace(/\{(\w+)\}/g, (_, name: string) => {
      const value = opts.path?.[name];
      if (!value) throw new Error(`SungakoPay: ${operation} needs path parameter "${name}".`);
      return encodeURIComponent(value);
    });
    const url = new URL(relative.slice(1), this.baseUrl);
    for (const [k, v] of Object.entries((opts.query ?? {}) as Query)) if (v !== undefined) url.searchParams.set(k, String(v));
    const body = opts.body === undefined ? undefined : new TextEncoder().encode(JSON.stringify(opts.body));
    const retries = method === "GET" ? (this.options.maxRetries ?? 2) : 0;

    for (let attempt = 0; ; attempt++) {
      let response: Response;
      try {
        response = await this.send(method, url, body, opts.signal);
      } catch (err) {
        if (attempt >= retries || opts.signal?.aborted) throw err;
        await delay(backoff(attempt));
        continue;
      }
      if (attempt < retries && [429, 502, 503, 504].includes(response.status)) {
        await response.body?.cancel();
        await delay(backoff(attempt, response.headers.get("retry-after")));
        continue;
      }
      const text = await response.text();
      let json: unknown;
      try {
        json = text ? JSON.parse(text) : undefined;
      } catch {
        json = undefined;
      }
      if (!response.ok) {
        const e = (json ?? {}) as { code?: string; message?: string; traceId?: string; data?: unknown };
        throw new SungakoPayError(response.status, e.code ?? `HTTP_${response.status}`, e.message ?? response.statusText, e.traceId, e.data);
      }
      return json as Success<K>;
    }
  }

  private async send(method: Method, url: URL, body: Uint8Array | undefined, signal?: AbortSignal): Promise<Response> {
    // Signed per attempt: the API rejects a reused nonce.
    const auth = await signedHeaders({ apiKey: this.options.apiKey, apiSecret: this.options.apiSecret, method, path: url.pathname, body });
    const headers: Record<string, string> = { ...auth, Accept: "application/json", "User-Agent": this.userAgent };
    if (body) headers["Content-Type"] = "application/json";
    const timeout = AbortSignal.timeout(this.options.timeoutMs ?? 30_000);
    return this.fetchImpl(url, {
      method,
      headers,
      body: body as BodyInit | undefined,
      signal: signal ? AbortSignal.any([signal, timeout]) : timeout,
    });
  }
}

function backoff(attempt: number, retryAfter?: string | null): number {
  const seconds = Number(retryAfter);
  if (retryAfter && Number.isFinite(seconds) && seconds >= 0 && seconds <= 60) return seconds * 1000;
  const base = Math.min(500 * 2 ** attempt, 8000);
  return base / 2 + Math.random() * (base / 2);
}

function delay(ms: number, signal?: AbortSignal): Promise<void> {
  return new Promise((resolve, reject) => {
    if (signal?.aborted) return reject(signal.reason);
    const timer = setTimeout(() => {
      signal?.removeEventListener("abort", onAbort);
      resolve();
    }, ms);
    const onAbort = () => {
      clearTimeout(timer);
      reject(signal?.reason);
    };
    signal?.addEventListener("abort", onAbort, { once: true });
  });
}

class Transactions {
  constructor(private readonly c: SungakoPay) {}

  /**
   * Requests a payment from a customer. Usually returns `pending`: wait for a
   * webhook or poll `get`. If `paymentAction` is set, redirect the customer to
   * `paymentAction.url` (card) or show the bank-transfer instructions.
   * Not retried automatically; retry with the same `reference`.
   */
  async collect(body: CollectionRequest, signal?: AbortSignal): Promise<Transaction> {
    return (await this.c.request("createCollection", { body, signal })).data;
  }

  /** Sends money from your merchant balance. Not retried automatically. */
  async disburse(body: DisbursementRequest, signal?: AbortSignal): Promise<Transaction> {
    return (await this.c.request("createDisbursement", { body, signal })).data;
  }

  /** Refunds all (omit `amount`) or part of a successful collection. */
  async refund(body: RefundRequest, signal?: AbortSignal): Promise<Transaction> {
    return (await this.c.request("createRefund", { body, signal })).data;
  }

  /** How much of a successful collection can still be refunded. */
  async refundSummary(sourceTransactionId: string, signal?: AbortSignal): Promise<RefundSummary> {
    return (await this.c.request("getRefundSummary", { path: { sourceId: sourceTransactionId }, signal })).data;
  }

  /** Current, authoritative state of a transaction. */
  async get(id: string, signal?: AbortSignal): Promise<Transaction> {
    return (await this.c.request("getTransaction", { path: { id }, signal })).data;
  }

  async list(query?: QueryOf<"listTransactions">, signal?: AbortSignal): Promise<Page<Transaction>> {
    const r = await this.c.request("listTransactions", { query, signal });
    return { items: r.data, pagination: r.meta.pagination };
  }

  /**
   * The transaction created with `reference`, or `null` if none exists (the
   * payment was not created). Use it after an ambiguous outcome instead of
   * sending a new payment; if it returns `null`, resend with the same
   * reference. If the lookup itself fails, retry the lookup, not the payment.
   * References match as SungakoPay's duplicate check does: ignoring letter
   * case and surrounding spaces, within your own account.
   */
  async findByReference(reference: string, signal?: AbortSignal): Promise<Transaction | null> {
    if (!reference.trim()) throw new Error("SungakoPay: reference is required.");
    const page = await this.list({ reference, limit: 10 }, signal);
    // The API applies the same rule. Checking again here keeps the result
    // correct against API versions that treated a comma as a list separator.
    const want = normalizeReference(reference);
    return page.items.find((t) => normalizeReference(t.reference) === want) ?? null;
  }

  /**
   * Polls `get` until the transaction is successful or failed, with
   * exponential backoff and jitter, for at most `timeoutMs` (default 10
   * minutes) or until `signal` aborts. Throws `TransactionNotFinalError`
   * (carrying the last state) when time runs out: the payment is still in
   * progress, not failed. Prefer webhooks in production.
   */
  async waitForFinal(
    id: string,
    opts: { intervalMs?: number; maxIntervalMs?: number; timeoutMs?: number; signal?: AbortSignal } = {},
  ): Promise<Transaction> {
    let interval = opts.intervalMs ?? 2000;
    const max = opts.maxIntervalMs ?? 30_000;
    const deadline = AbortSignal.timeout(opts.timeoutMs ?? 600_000);
    const signal = opts.signal ? AbortSignal.any([opts.signal, deadline]) : deadline;
    let last: Transaction | undefined;
    for (;;) {
      try {
        last = await this.get(id, signal);
        if (isFinal(last.status)) return last;
      } catch (err) {
        if (signal.aborted) throw new TransactionNotFinalError(last);
        // A rejected request (bad ID, permissions) will not improve by waiting.
        // Network errors, per-request timeouts, 429 and 5xx are transient: keep polling.
        if (err instanceof SungakoPayError && err.status < 500 && err.status !== 429) throw err;
      }
      try {
        await delay(interval * (0.75 + Math.random() * 0.25), signal);
      } catch {
        throw new TransactionNotFinalError(last);
      }
      interval = Math.min(interval * 2, max);
    }
  }
}

class PaymentRails {
  constructor(private readonly c: SungakoPay) {}

  /** Channels your credentials may use. Pass the returned `id` as `paymentRailId`. */
  async list(query?: QueryOf<"listPaymentRails">, signal?: AbortSignal): Promise<PaymentRail[]> {
    return (await this.c.request("listPaymentRails", { query, signal })).data;
  }

  async get(id: string | number, signal?: AbortSignal): Promise<PaymentRail> {
    return (await this.c.request("getPaymentRail", { path: { id: String(id) }, signal })).data;
  }
}

class Reconciliations {
  constructor(private readonly c: SungakoPay) {}

  /** Compares up to 5,000 of your records with SungakoPay's. Never changes money. */
  async create(body: ReconciliationRequest, signal?: AbortSignal): Promise<Reconciliation> {
    return (await this.c.request("createReconciliation", { body, signal })).data;
  }

  async list(query?: QueryOf<"listReconciliations">, signal?: AbortSignal): Promise<Page<Reconciliation>> {
    const r = await this.c.request("listReconciliations", { query, signal });
    return { items: r.data, pagination: r.meta.pagination };
  }

  async get(id: string, signal?: AbortSignal): Promise<Reconciliation> {
    return (await this.c.request("getReconciliation", { path: { id }, signal })).data;
  }

  async items(id: string, query?: QueryOf<"listReconciliationItems">, signal?: AbortSignal): Promise<Page<ReconciliationItem>> {
    const r = await this.c.request("listReconciliationItems", { path: { id }, query, signal });
    return { items: r.data, pagination: r.meta.pagination };
  }

  /** Sends a discrepancy report to SungakoPay operations. */
  async report(id: string, body: Schemas["ReconciliationReportRequest"], signal?: AbortSignal): Promise<Reconciliation> {
    return (await this.c.request("reportReconciliation", { path: { id }, body, signal })).data;
  }
}

class ReferenceData {
  constructor(private readonly c: SungakoPay) {}

  async currencyCodes(signal?: AbortSignal): Promise<string[]> {
    return (await this.c.request("listCurrencyCodes", { signal })).data;
  }
  async currency(id: string, signal?: AbortSignal): Promise<Schemas["Currency"]> {
    return (await this.c.request("getCurrency", { path: { id }, signal })).data;
  }
  async countries(signal?: AbortSignal): Promise<Schemas["Country"][]> {
    return (await this.c.request("listCountries", { signal })).data;
  }
  async statuses(signal?: AbortSignal): Promise<Schemas["Status"][]> {
    return (await this.c.request("listStatuses", { signal })).data;
  }
  async transactionTypes(signal?: AbortSignal): Promise<Schemas["TransactionType"][]> {
    return (await this.c.request("listTransactionTypes", { signal })).data;
  }
}

/** The API's uniqueness rule for references: lower(trim(reference)). */
function normalizeReference(reference: string): string {
  return reference.replace(/^ +| +$/g, "").toLowerCase();
}
