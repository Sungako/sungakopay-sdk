// Copyright 2026 Sungako Technologies
// SPDX-License-Identifier: Apache-2.0

// Fails the build if this module is imported into a Client Component: the API
// secret can move money and must never reach the browser.
import "server-only";
import {
  SungakoPay,
  SungakoPayError,
  verifyWebhook,
  WebhookVerificationError,
  type WebhookEvent,
  type SungakoPayOptions,
} from "@sungakopay/sdk";

export * from "@sungakopay/sdk";

/**
 * A client configured from SUNGAKOPAY_API_KEY, SUNGAKOPAY_API_SECRET and
 * SUNGAKOPAY_ENVIRONMENT ("sandbox" by default). Server-only.
 */
export function sungakoPayFromEnv(overrides: Partial<SungakoPayOptions> = {}): SungakoPay {
  const env = process.env;
  return new SungakoPay({
    apiKey: env.SUNGAKOPAY_API_KEY ?? "",
    apiSecret: env.SUNGAKOPAY_API_SECRET ?? "",
    environment: (env.SUNGAKOPAY_ENVIRONMENT as SungakoPayOptions["environment"]) || "sandbox",
    appInfo: "sungakopay-nextjs",
    ...overrides,
  });
}

export interface WebhookHandlerOptions {
  /** Webhook secret(s). Defaults to SUNGAKOPAY_WEBHOOK_SECRET; pass two during a rotation. */
  secret?: string | string[];
  /**
   * Your handling. The signature is already verified. Deduplicate by event.id
   * and confirm the transaction with transactions.get before fulfilling.
   * Throw to make SungakoPay retry the delivery.
   */
  onEvent: (event: WebhookEvent) => Promise<void> | void;
}

/**
 * A Route Handler for webhooks (app/api/sungakopay/webhook/route.ts):
 *
 * ```ts
 * export const POST = createWebhookHandler({ onEvent: async (event) => { ... } });
 * ```
 */
export function createWebhookHandler(options: WebhookHandlerOptions): (request: Request) => Promise<Response> {
  return async (request) => {
    const secret = options.secret ?? process.env.SUNGAKOPAY_WEBHOOK_SECRET;
    if (!secret || (Array.isArray(secret) && secret.length === 0)) {
      return Response.json({ error: "webhook secret not configured" }, { status: 500 });
    }
    // The raw body, exactly as signed: never re-serialised JSON.
    const payload = await request.text();
    let event: WebhookEvent;
    try {
      event = await verifyWebhook(payload, request.headers, secret);
    } catch (e) {
      if (e instanceof WebhookVerificationError) return Response.json({ error: "invalid signature" }, { status: 400 });
      throw e;
    }
    await options.onEvent(event);
    return Response.json({ received: true });
  };
}

export interface StatusHandlerOptions {
  client?: SungakoPay;
  /**
   * Required. Return true only if the person making this request may see this
   * transaction, for example because it belongs to their order. Without this
   * check anyone could read any transaction's status by guessing IDs.
   */
  authorize: (request: Request, transactionId: string) => Promise<boolean> | boolean;
}

/**
 * A GET Route Handler that the React and Vue hooks poll
 * (app/api/sungakopay/status/route.ts). Returns only id, status, amount,
 * currencyCode, reference and failureReason.
 */
export function createStatusHandler(options: StatusHandlerOptions): (request: Request) => Promise<Response> {
  if (typeof options?.authorize !== "function") throw new Error("SungakoPay: createStatusHandler needs an authorize function.");
  let client = options.client;
  return async (request) => {
    const id = new URL(request.url).searchParams.get("id") ?? "";
    if (!id) return Response.json({ error: "id is required" }, { status: 400 });
    if (!(await options.authorize(request, id))) return Response.json({ error: "not found" }, { status: 404 });
    client ??= sungakoPayFromEnv();
    try {
      const t = await client.transactions.get(id);
      return Response.json(
        { id: t.id, status: t.status, amount: t.amount, currencyCode: t.currencyCode, reference: t.reference, failureReason: t.failureReason ?? null },
        { headers: { "Cache-Control": "no-store" } },
      );
    } catch (e) {
      if (e instanceof SungakoPayError && e.status === 404) return Response.json({ error: "not found" }, { status: 404 });
      // Other 4xx (credentials, permissions) are configuration errors: surface them.
      if (e instanceof SungakoPayError && e.status < 500 && e.status !== 429) throw e;
      // 5xx, 429 or no response: temporary. The hooks keep polling on 503.
      return Response.json({ error: "try again" }, { status: 503 });
    }
  };
}
