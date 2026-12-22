// Copyright 2026 Sungako Technologies
// SPDX-License-Identifier: Apache-2.0

import type { components } from "./generated/schema.js";
import { WebhookVerificationError } from "./errors.js";
import { _concat, _encoder, hmacSha256Hex, timingSafeEqual } from "./signing.js";

export type TransactionWebhookEvent = components["schemas"]["TransactionWebhookEvent"];
export type TestWebhookEvent = components["schemas"]["TestWebhookEvent"];
export type WebhookEvent = TransactionWebhookEvent | TestWebhookEvent;

export const WEBHOOK_HEADERS = {
  eventId: "sungakopay-event-id",
  event: "sungakopay-event",
  timestamp: "sungakopay-timestamp",
  signature: "sungakopay-signature",
} as const;

type HeaderBag = Headers | Record<string, string | string[] | undefined>;

function header(headers: HeaderBag, name: string): string | undefined {
  if (typeof (headers as Headers).get === "function") return (headers as Headers).get(name) ?? undefined;
  const bag = headers as Record<string, string | string[] | undefined>;
  const key = Object.keys(bag).find((k) => k.toLowerCase() === name);
  const value = key ? bag[key] : undefined;
  return Array.isArray(value) ? value[0] : value;
}

/** The SungakoPay-Signature value for a payload. Useful for testing your handler. */
export async function signWebhook(secret: string, timestamp: number, payload: string | Uint8Array): Promise<string> {
  const body = typeof payload === "string" ? _encoder.encode(payload) : payload;
  return `v1=${await hmacSha256Hex(secret, _concat(_encoder.encode(`${timestamp}.`), body))}`;
}

/**
 * Verifies a delivery and returns the parsed event. Pass the raw body exactly
 * as received (Express: `express.raw({ type: "application/json" })`). During
 * secret rotation pass both secrets.
 */
export async function verifyWebhook(
  payload: string | Uint8Array,
  headers: HeaderBag,
  secret: string | string[],
  opts: { toleranceSeconds?: number; now?: number } = {},
): Promise<WebhookEvent> {
  const timestamp = header(headers, WEBHOOK_HEADERS.timestamp);
  const signature = header(headers, WEBHOOK_HEADERS.signature);
  if (!timestamp || !signature) throw new WebhookVerificationError("Missing SungakoPay-Timestamp or SungakoPay-Signature header.");
  const ts = Number(timestamp);
  if (!Number.isInteger(ts)) throw new WebhookVerificationError("Invalid SungakoPay-Timestamp header.");
  const tolerance = opts.toleranceSeconds ?? 300;
  const now = opts.now ?? Math.floor(Date.now() / 1000);
  if (tolerance > 0 && Math.abs(now - ts) > tolerance) throw new WebhookVerificationError("Webhook timestamp is outside the tolerance.");

  const candidates = signature.split(",").map((s) => s.trim());
  for (const s of Array.isArray(secret) ? secret : [secret]) {
    if (!s) continue;
    const expected = await signWebhook(s, ts, payload);
    if (candidates.some((c) => timingSafeEqual(c, expected))) {
      const text = typeof payload === "string" ? payload : new TextDecoder().decode(payload);
      return JSON.parse(text) as WebhookEvent;
    }
  }
  throw new WebhookVerificationError("Webhook signature does not match.");
}
