// Copyright 2026 Sungako Technologies
// SPDX-License-Identifier: Apache-2.0

import { test, before, after } from "node:test";
import assert from "node:assert/strict";
import { createServer } from "node:http";
import { createHmac } from "node:crypto";
import { createRequire } from "node:module";
import { SungakoPay, SungakoPayError, signWebhook, verifyWebhook } from "../dist/esm/index.js";

const KEY = "ak_test", SECRET = "sk_test";
const tx = (status) => ({ id: "t1", reference: "INV-1", status, statusId: 3, transactionType: "collection", amount: "250.00", currencyCode: "ZMW", paymentRail: { id: 3, code: "airtel", name: "Airtel" }, platformFee: "2.50", createdAt: "2026-08-20T10:30:00Z" });
const ok = (data, extra = {}) => ({ success: true, code: "SUCCESS", message: "ok", traceId: "t", timestamp: "x", data, ...extra });

let server, base, handlers = {}, seen = [];
before(async () => {
  // Verifies signatures independently, as auth/middleware/hmacHandler.go does.
  server = createServer((req, res) => {
    const chunks = [];
    req.on("data", (c) => chunks.push(c));
    req.on("end", () => {
      const body = Buffer.concat(chunks).toString("utf8");
      const path = new URL(req.url, "http://x").pathname;
      const h = req.headers;
      const expected = createHmac("sha256", SECRET).update(`${req.method}\n${path}\n${h["x-timestamp"]}\n${h["x-nonce"]}\n${body}`).digest("hex");
      const send = (status, json) => { res.writeHead(status, { "content-type": "application/json" }); res.end(JSON.stringify(json)); };
      if (seen.includes(h["x-nonce"])) return send(401, { code: "AUTHENTICATION_FAILED", message: "replay", traceId: "r" });
      seen.push(h["x-nonce"]);
      if (h["x-api-key"] !== KEY || h["x-signature"] !== expected) return send(401, { code: "AUTHENTICATION_FAILED", message: "bad signature", traceId: "a" });
      const handler = handlers[`${req.method} ${path}`];
      if (!handler) return send(404, { code: "NOT_FOUND", message: "nope", traceId: "n" });
      handler({ req, body, query: new URL(req.url, "http://x").searchParams, send });
    });
  });
  await new Promise((r) => server.listen(0, "127.0.0.1", r));
  base = `http://127.0.0.1:${server.address().port}/v1.0.0`;
});
after(() => server.close());
const client = () => new SungakoPay({ apiKey: KEY, apiSecret: SECRET, environment: "sandbox", baseUrl: base });

test("collect signs the request and unwraps the envelope", async () => {
  handlers = { "POST /v1.0.0/transactions/collection": ({ body, req, send }) => {
    assert.match(req.headers["user-agent"], /^sungakopay-node\//);
    assert.equal(JSON.parse(body).amount, "250.00");
    send(200, ok(tx("pending")));
  } };
  const t = await client().transactions.collect({ amount: "250.00", currencyCode: "ZMW", paymentRailId: 3, partyIdentifier: "260977123456", reference: "INV-1" });
  assert.equal(t.status, "pending");
  assert.equal(t.amount, "250.00");
});

test("errors carry code and trace id", async () => {
  handlers = { "POST /v1.0.0/transactions/collection": ({ send }) => send(409, { success: false, code: "DUPLICATE_TRANSACTION", message: "exists", traceId: "dup-1" }) };
  await assert.rejects(client().transactions.collect({ amount: "1.00", currencyCode: "ZMW", paymentRailId: 3, reference: "INV-1" }),
    (e) => e instanceof SungakoPayError && e.isDuplicate && e.traceId === "dup-1");
});

test("GET is retried with a fresh nonce; query string is not signed", async () => {
  let calls = 0;
  handlers = { "GET /v1.0.0/transactions": ({ query, send }) => {
    assert.equal(query.get("page"), "2");
    if (++calls === 1) return send(503, { code: "SERVICE_UNAVAILABLE", message: "later", traceId: "s" });
    send(200, ok([tx("successful")], { meta: { pagination: { page: 2, perPage: 50, total: 1, totalPages: 1 } } }));
  } };
  const c = new SungakoPay({ apiKey: KEY, apiSecret: SECRET, environment: "sandbox", baseUrl: base });
  const page = await c.transactions.list({ page: 2, limit: 50 });
  assert.equal(calls, 2);
  assert.equal(page.pagination.page, 2);
});

test("a payment POST is never retried", async () => {
  let calls = 0;
  handlers = { "POST /v1.0.0/transactions/disbursement": ({ send }) => { calls++; send(503, { code: "SERVICE_UNAVAILABLE", message: "later", traceId: "s" }); } };
  await assert.rejects(client().transactions.disburse({ amount: "5.00", currencyCode: "ZMW", paymentRailId: 3, partyIdentifier: "260961234567", reference: "P-1" }));
  assert.equal(calls, 1);
});

test("waitForFinal polls until terminal", async () => {
  let calls = 0;
  handlers = { "GET /v1.0.0/transactions/t1": ({ send }) => send(200, ok(tx(++calls < 3 ? "processing" : "successful"))) };
  const t = await client().transactions.waitForFinal("t1", { intervalMs: 1, maxIntervalMs: 1 });
  assert.equal(t.status, "successful");
  assert.equal(calls, 3);
});

test("refuses to run in a browser", () => {
  globalThis.window = {}; globalThis.document = {};
  try {
    assert.throws(() => client(), /must run on your server/);
  } finally {
    delete globalThis.window; delete globalThis.document;
  }
});

test("webhook round trip and tolerance", async () => {
  const body = JSON.stringify({ id: "evt_1", type: "webhook.test", apiVersion: "2026-08-25", createdAt: "2026-08-20T10:30:00Z", environment: "sandbox", test: true });
  const ts = Math.floor(Date.now() / 1000);
  const headers = new Headers({ "SungakoPay-Timestamp": String(ts), "SungakoPay-Signature": await signWebhook("whsec_a", ts, body) });
  assert.equal((await verifyWebhook(body, headers, ["whsec_new", "whsec_a"])).type, "webhook.test");
  await assert.rejects(verifyWebhook(body, headers, "whsec_a", { now: ts + 600 }), /tolerance/);
});

test("CommonJS build loads", () => {
  const require = createRequire(import.meta.url);
  assert.equal(typeof require("../dist/cjs/index.js").SungakoPay, "function");
});

test("findByReference matches like the duplicate check, or returns null", async () => {
  handlers = { "GET /v1.0.0/transactions": ({ query, send }) => {
    const ref = query.get("reference");
    const data = ref === "INV-1" || ref === " inv-1 " || ref === "INV-1,OTHER" ? [tx("pending")] : [];
    send(200, ok(data, { meta: { pagination: { page: 1, perPage: 10, total: data.length, totalPages: 1 } } }));
  } };
  const c = client();
  assert.equal((await c.transactions.findByReference("INV-1")).reference, "INV-1");
  assert.equal((await c.transactions.findByReference(" inv-1 ")).reference, "INV-1");
  assert.equal(await c.transactions.findByReference("NEVER-SENT"), null);
  assert.equal(await c.transactions.findByReference("INV-1,OTHER"), null);
});

test("waitForFinal is bounded and reports the last state", async () => {
  handlers = { "GET /v1.0.0/transactions/t1": ({ send }) => send(200, ok(tx("processing"))) };
  const started = Date.now();
  await assert.rejects(client().transactions.waitForFinal("t1", { intervalMs: 5, maxIntervalMs: 10, timeoutMs: 80 }),
    (e) => e.name === "TransactionNotFinalError" && e.lastTransaction?.status === "processing");
  assert.ok(Date.now() - started < 2000);
});

test("waitForFinal stops on a client error and honours abort", async () => {
  let calls = 0;
  handlers = { "GET /v1.0.0/transactions/gone": ({ send }) => { calls++; send(404, { code: "NOT_FOUND", message: "nope", traceId: "n" }); } };
  await assert.rejects(client().transactions.waitForFinal("gone", { intervalMs: 1 }), (e) => e instanceof SungakoPayError && e.code === "NOT_FOUND");
  assert.equal(calls, 1);
  handlers = { "GET /v1.0.0/transactions/t1": ({ send }) => send(200, ok(tx("pending"))) };
  const controller = new AbortController();
  setTimeout(() => controller.abort(), 30);
  await assert.rejects(client().transactions.waitForFinal("t1", { intervalMs: 5, signal: controller.signal }), { name: "TransactionNotFinalError" });
});

test("a key only works against its own environment", () => {
  const make = (apiKey, environment, baseUrl) => () => new SungakoPay({ apiKey, apiSecret: "s", environment, baseUrl });
  assert.doesNotThrow(make("an_sbox_x", "sandbox"));
  assert.doesNotThrow(make("an_prod_x", "production"));
  assert.throws(make("an_prod_x", "sandbox"), /production API key, but the client is set to sandbox/);
  assert.throws(make("an_sbox_x", "production"), /sandbox API key, but the client is set to production/);
  assert.doesNotThrow(make("an_prod_x", "sandbox", "http://127.0.0.1:9/v1.0.0"));
  assert.doesNotThrow(make("legacy", "production"));
});
