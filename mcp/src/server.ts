// Copyright 2026 Sungako Technologies
// SPDX-License-Identifier: Apache-2.0

import { randomUUID } from "node:crypto";

import { McpServer } from "@modelcontextprotocol/sdk/server/mcp.js";
import type { CallToolResult } from "@modelcontextprotocol/sdk/types.js";
import { SungakoPay, SungakoPayError, signWebhook, verifyWebhook, WebhookVerificationError } from "@sungakopay/sdk";
import { z } from "zod";

import { Docs } from "./docs.js";

export const VERSION = "0.2.0";
export const SANDBOX_BASE_URL = "https://sandbox.sungakopay.com/v1.0.0";

/**
 * Server configuration. Everything is optional: without credentials the
 * documentation and webhook tools still work.
 *
 * Safety model:
 * - The API client is pinned to the sandbox host. A base URL override is
 *   accepted only for the sandbox host or a local mock on localhost.
 * - Tools that create payments are not registered unless
 *   `allowSandboxPayments` is true. The public API has no field that proves a
 *   credential is a sandbox credential, so creating payments is an explicit,
 *   separate opt-in: use sandbox credentials only.
 * - Secrets are read from the environment, never returned in tool output,
 *   and never accepted from the model for API calls.
 * - Payment requests are never retried (the SDK guarantees this). After an
 *   ambiguous outcome the assistant is told to look the reference up first.
 */
export interface ServerConfig {
  apiKey?: string;
  apiSecret?: string;
  webhookSecret?: string;
  allowSandboxPayments?: boolean;
  baseUrl?: string;
  fetch?: typeof fetch;
}

export function configFromEnv(env: NodeJS.ProcessEnv = process.env): ServerConfig {
  return {
    apiKey: env.SUNGAKOPAY_SANDBOX_API_KEY || undefined,
    apiSecret: env.SUNGAKOPAY_SANDBOX_API_SECRET || undefined,
    webhookSecret: env.SUNGAKOPAY_WEBHOOK_SECRET || undefined,
    allowSandboxPayments: env.SUNGAKOPAY_MCP_ALLOW_SANDBOX_PAYMENTS === "true",
    baseUrl: env.SUNGAKOPAY_MCP_BASE_URL || undefined,
  };
}

export function checkBaseUrl(baseUrl: string): string {
  const u = new URL(baseUrl);
  const local = u.protocol === "http:" && (u.hostname === "localhost" || u.hostname === "127.0.0.1");
  const sandbox = u.protocol === "https:" && u.hostname === "sandbox.sungakopay.com";
  if (!local && !sandbox) {
    throw new Error("SungakoPay MCP: SUNGAKOPAY_MCP_BASE_URL may only point at sandbox.sungakopay.com or a local mock. This server never talks to production.");
  }
  return baseUrl;
}

const text = (value: unknown): CallToolResult => ({
  content: [{ type: "text", text: typeof value === "string" ? value : JSON.stringify(value, null, 2) }],
});

const failure = (message: string): CallToolResult => ({ content: [{ type: "text", text: message }], isError: true });

function apiFailure(err: unknown, secrets: (string | undefined)[]): CallToolResult {
  let message = err instanceof SungakoPayError
    ? `SungakoPay returned ${err.status} ${err.code}: ${err.message}${err.traceId ? ` (trace ${err.traceId})` : ""}`
    : `Request failed: ${err instanceof Error ? err.message : String(err)}`;
  for (const s of secrets) if (s) message = message.split(s).join("[redacted]");
  if (err instanceof SungakoPayError && err.isDuplicate) {
    message += "\nThe reference was already used: the original payment exists. Look it up with sungakopay_find_transaction_by_reference; do not create another.";
  } else if (!(err instanceof SungakoPayError) || err.status === 0 || err.status >= 500 || err.status === 429) {
    message += "\nThe outcome is unknown. Before sending this payment again, look the reference up with sungakopay_find_transaction_by_reference.";
  } else if (err.status === 401) {
    message += "\nCheck the sandbox API key and secret, and the computer's clock.";
  }
  return failure(message);
}

const normalizeReference = (r: string) => r.replace(/^ +| +$/g, "").toLowerCase();

const amount = z
  .string()
  .regex(/^\d{1,15}(\.\d{1,4})?$/, "a decimal string in major units, for example \"250.00\"")
  .describe('Decimal string in major currency units, for example "250.00". Never a number.');

const paymentInput = {
  amount,
  currencyCode: z.string().length(3).describe("ISO 4217 code, for example ZMW."),
  paymentRailId: z.number().int().positive().describe("An id from sungakopay_list_payment_rails."),
  partyIdentifier: z.string().min(1).max(64).describe("Customer phone number for mobile money, for example 260977123456."),
  reference: z.string().min(1).max(100).describe("Your unique reference; it is also the idempotency key. Reuse it only to look the payment up."),
  description: z.string().max(255).optional(),
};

export function createServer(config: ServerConfig = {}, docs: Docs = new Docs()): McpServer {
  const server = new McpServer(
    { name: "sungakopay", version: VERSION },
    {
      instructions: [
        "Tools for integrating SungakoPay, a Zambian payments API.",
        "Read the integration guide (sungakopay_docs_search, sungakopay_docs_section) before writing integration code.",
        "Rules: call SungakoPay only from a server, never a browser or mobile app; send amounts as decimal strings; use a unique reference per payment and never retry a payment POST automatically; after a timeout look the reference up; verify webhook signatures on the raw body, deduplicate by event id, and confirm with GET /transactions/{id} before fulfilling an order.",
        "API tools use the sandbox only. Never ask the user for production credentials or paste secrets into code.",
      ].join("\n"),
    },
  );

  // ── Documentation ─────────────────────────────────────────────────────────

  server.registerTool(
    "sungakopay_docs_search",
    {
      title: "Search the SungakoPay integration guide",
      description: "Returns the sections of the SungakoPay integration guide that best match a question, for example \"webhook signature\" or \"timeout duplicate\".",
      inputSchema: { query: z.string().min(1).max(200) },
      annotations: { readOnlyHint: true, openWorldHint: false },
    },
    async ({ query }) => {
      const hits = docs.search(query);
      if (hits.length === 0) return text(`No section matched. Sections:\n${docs.tableOfContents()}`);
      return text(hits.map((s) => `${"#".repeat(s.level)} ${s.heading}\n${s.body.trim()}`).join("\n\n---\n\n"));
    },
  );

  server.registerTool(
    "sungakopay_docs_section",
    {
      title: "Read the SungakoPay integration guide",
      description: "Returns one section of the integration guide by heading, or the table of contents when no heading is given.",
      inputSchema: { heading: z.string().max(120).optional() },
      annotations: { readOnlyHint: true, openWorldHint: false },
    },
    async ({ heading }) => {
      if (!heading) return text(`SungakoPay integration guide (API ${docs.apiVersion}). Sections:\n${docs.tableOfContents()}`);
      return text(docs.section(heading) ?? `No section named "${heading}". Sections:\n${docs.tableOfContents()}`);
    },
  );

  server.registerTool(
    "sungakopay_api_reference",
    {
      title: "SungakoPay API reference",
      description: "Without arguments, lists every Partner API operation. With operationId (for example createCollection), returns its parameters, request body, responses and errors from the OpenAPI contract. With schema (for example TransactionResponse), returns that model.",
      inputSchema: {
        operationId: z.string().max(80).optional(),
        schema: z.string().max(80).optional(),
      },
      annotations: { readOnlyHint: true, openWorldHint: false },
    },
    async ({ operationId, schema }) => {
      if (schema) return docs.schema(schema) ? text(docs.schema(schema)) : failure(`No schema named ${schema}.`);
      if (operationId) {
        const op = docs.operation(operationId);
        return op ? text(op) : failure(`No operation ${operationId}. Call without arguments to list them.`);
      }
      return text({
        apiVersion: docs.apiVersion,
        servers: docs.spec.servers,
        authentication: "HMAC-SHA256 request signing: see sungakopay_docs_section with heading \"Request signing\".",
        operations: docs.operations(),
      });
    },
  );

  // ── Webhook testing ───────────────────────────────────────────────────────

  const webhookSecretInput = z
    .string()
    .min(8)
    .optional()
    .describe("The endpoint's sandbox signing secret (whsec_...). Defaults to SUNGAKOPAY_WEBHOOK_SECRET. Never pass a production secret.");

  server.registerTool(
    "sungakopay_webhook_build_test_event",
    {
      title: "Build a signed test webhook",
      description: "Builds a webhook body and its SungakoPay-* headers, signed like a real delivery, so you can test a webhook handler locally. Events are marked as local tests: the id starts with evt_local_ and environment is \"development\". A production handler should ignore events whose environment is not \"production\". Returns a curl command for the handler URL.",
      inputSchema: {
        eventType: z.enum(["webhook.test", "transaction.succeeded", "transaction.failed"]).default("webhook.test"),
        handlerUrl: z.string().url().default("http://localhost:3000/webhooks/sungakopay"),
        transaction: z
          .object({
            id: z.string().optional(),
            reference: z.string().optional(),
            transactionType: z.enum(["collection", "disbursement", "refund"]).optional(),
            amount: amount.optional(),
            currencyCode: z.string().length(3).optional(),
          })
          .optional()
          .describe("Overrides for transaction events."),
        secret: webhookSecretInput,
      },
      annotations: { readOnlyHint: true, openWorldHint: false },
    },
    async ({ eventType, handlerUrl, transaction, secret }) => {
      const key = secret ?? config.webhookSecret;
      if (!key) return failure("No webhook secret: pass `secret` or set SUNGAKOPAY_WEBHOOK_SECRET to the sandbox endpoint's secret.");
      const now = new Date();
      const base = { id: `evt_local_${randomUUID().replace(/-/g, "")}`, type: eventType, apiVersion: docs.apiVersion, createdAt: now.toISOString(), environment: "development" };
      const event = eventType === "webhook.test"
        ? { ...base, test: true }
        : {
            ...base,
            data: {
              transaction: {
                id: transaction?.id ?? randomUUID(),
                reference: transaction?.reference ?? "ORDER-10042",
                transactionType: transaction?.transactionType ?? "collection",
                status: eventType === "transaction.succeeded" ? "successful" : "failed",
                amount: transaction?.amount ?? "250.00",
                currencyCode: transaction?.currencyCode ?? "ZMW",
                platformFee: "0.00",
                paymentRail: { id: 3, code: "airtel", name: "Airtel Money", category: "mobile_money" },
                ...(eventType === "transaction.failed" ? { failureReason: "Customer declined the request" } : {}),
                createdAt: now.toISOString(),
                updatedAt: now.toISOString(),
              },
            },
          };
      const body = JSON.stringify(event);
      const timestamp = Math.floor(now.getTime() / 1000);
      const headers = {
        "Content-Type": "application/json",
        "SungakoPay-Event-Id": event.id,
        "SungakoPay-Event": eventType,
        "SungakoPay-Timestamp": String(timestamp),
        "SungakoPay-Signature": await signWebhook(key, timestamp, body),
      };
      const quote = (s: string) => `'${s.replace(/'/g, "'\\''")}'`;
      const curl = ["curl -i -X POST", quote(handlerUrl), ...Object.entries(headers).map(([k, v]) => `-H ${quote(`${k}: ${v}`)}`), `--data-binary ${quote(body)}`].join(" \\\n  ");
      return text(
        `Signed test event (valid for 300 seconds from ${now.toISOString()}). Send the body byte for byte: re-serialising the JSON breaks the signature.\n\n` +
          `Headers:\n${JSON.stringify(headers, null, 2)}\n\nBody:\n${body}\n\ncurl:\n${curl}\n\n` +
          "A correct handler: verifies the signature on the raw body, rejects timestamps older than 5 minutes, returns 2xx quickly, ignores an event id it has already processed, and confirms the transaction with GET /transactions/{id} before fulfilling an order.",
      );
    },
  );

  server.registerTool(
    "sungakopay_webhook_verify",
    {
      title: "Check a webhook signature",
      description: "Checks whether a raw webhook body and its SungakoPay-Timestamp and SungakoPay-Signature headers verify with a secret. Use it to debug a handler that rejects deliveries.",
      inputSchema: {
        rawBody: z.string().min(2).describe("The request body exactly as received."),
        timestamp: z.string().regex(/^\d+$/),
        signature: z.string().min(3),
        secret: webhookSecretInput,
        ignoreTimestampAge: z.boolean().default(false).describe("Skip the 5-minute age check, for debugging an old capture."),
      },
      annotations: { readOnlyHint: true, openWorldHint: false },
    },
    async ({ rawBody, timestamp, signature, secret, ignoreTimestampAge }) => {
      const key = secret ?? config.webhookSecret;
      if (!key) return failure("No webhook secret: pass `secret` or set SUNGAKOPAY_WEBHOOK_SECRET.");
      try {
        const event = await verifyWebhook(rawBody, { "SungakoPay-Timestamp": timestamp, "SungakoPay-Signature": signature }, key, ignoreTimestampAge ? { toleranceSeconds: 0 } : {});
        return text(`Valid. Event ${(event as { id?: string }).id ?? "(no id)"} of type ${(event as { type?: string }).type ?? "(no type)"}. A valid signature proves SungakoPay sent it, not that it is new: deduplicate by event id.`);
      } catch (err) {
        if (!(err instanceof WebhookVerificationError)) throw err;
        const age = Math.floor(Date.now() / 1000) - Number(timestamp);
        const hints = [
          "the body was parsed and re-serialised before verification (use the raw bytes)",
          "the secret belongs to a different endpoint or environment",
          "the signed string must be timestamp + \".\" + body",
        ];
        if (Math.abs(age) > 300) hints.unshift(`the timestamp is ${age} seconds old (limit 300)`);
        return failure(`Invalid: ${err.message}\nCommon causes: ${hints.join("; ")}.`);
      }
    },
  );

  // ── Sandbox API ───────────────────────────────────────────────────────────

  if (!config.apiKey || !config.apiSecret) return server;
  if (config.apiKey.startsWith("an_prod_") || config.apiSecret.startsWith("ak_prod_")) {
    throw new Error("SungakoPay MCP: that is a production API key. This server only accepts sandbox keys (an_sbox_...). Remove it from the MCP configuration.");
  }

  const client = new SungakoPay({
    apiKey: config.apiKey,
    apiSecret: config.apiSecret,
    environment: "sandbox",
    baseUrl: checkBaseUrl(config.baseUrl ?? SANDBOX_BASE_URL),
    appInfo: `sungakopay-mcp/${VERSION}`,
    fetch: config.fetch,
  });
  const secrets = [config.apiKey, config.apiSecret, config.webhookSecret];
  const call = async (fn: () => Promise<unknown>): Promise<CallToolResult> => {
    try {
      return text(await fn());
    } catch (err) {
      return apiFailure(err, secrets);
    }
  };

  server.registerTool(
    "sungakopay_list_payment_rails",
    {
      title: "List sandbox payment rails",
      description: "Lists the payment channels the sandbox credentials may use. Pass a returned id as paymentRailId.",
      inputSchema: { category: z.enum(["mobile_money", "card", "wallet", "bank"]).optional() },
      annotations: { readOnlyHint: true, openWorldHint: true },
    },
    async ({ category }) => call(() => client.paymentRails.list(category ? { category } : undefined)),
  );

  server.registerTool(
    "sungakopay_get_transaction",
    {
      title: "Get a sandbox transaction",
      description: "The current, authoritative state of a sandbox transaction by id.",
      inputSchema: { id: z.string().min(1).max(64) },
      annotations: { readOnlyHint: true, openWorldHint: true },
    },
    async ({ id }) => call(() => client.transactions.get(id)),
  );

  server.registerTool(
    "sungakopay_find_transaction_by_reference",
    {
      title: "Find a sandbox transaction by reference",
      description: "Finds the transaction created with a reference, matching as the duplicate check does (letter case and surrounding spaces ignored). Use it after a timeout instead of sending the payment again. Returns null when no payment was created.",
      inputSchema: { reference: z.string().min(1).max(100) },
      annotations: { readOnlyHint: true, openWorldHint: true },
    },
    async ({ reference }) =>
      call(async () => {
        const page = await client.transactions.list({ reference, limit: 10 });
        return page.items.find((t) => normalizeReference(t.reference) === normalizeReference(reference)) ?? null;
      }),
  );

  server.registerTool(
    "sungakopay_list_transactions",
    {
      title: "List sandbox transactions",
      description: "Lists sandbox transactions, newest first.",
      inputSchema: { page: z.number().int().positive().default(1), limit: z.number().int().min(1).max(50).default(10) },
      annotations: { readOnlyHint: true, openWorldHint: true },
    },
    async ({ page, limit }) => call(() => client.transactions.list({ page, limit })),
  );

  if (!config.allowSandboxPayments) return server;

  server.registerTool(
    "sungakopay_sandbox_collect",
    {
      title: "Create a sandbox collection",
      description: "Requests a simulated payment from a customer in the sandbox. Not retried automatically: if the result is unknown, use sungakopay_find_transaction_by_reference with the same reference before trying again. The result is usually \"pending\"; poll sungakopay_get_transaction or wait for a webhook.",
      inputSchema: paymentInput,
      annotations: { readOnlyHint: false, destructiveHint: false, idempotentHint: false, openWorldHint: true },
    },
    async (input) => call(() => client.transactions.collect(input)),
  );

  server.registerTool(
    "sungakopay_sandbox_disburse",
    {
      title: "Create a sandbox payout",
      description: "Sends a simulated payout from the sandbox merchant balance. Not retried automatically: if the result is unknown, use sungakopay_find_transaction_by_reference with the same reference before trying again.",
      inputSchema: paymentInput,
      annotations: { readOnlyHint: false, destructiveHint: false, idempotentHint: false, openWorldHint: true },
    },
    async (input) => call(() => client.transactions.disburse(input)),
  );

  return server;
}
