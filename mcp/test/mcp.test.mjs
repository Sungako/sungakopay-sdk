// Copyright 2026 Sungako Technologies
// SPDX-License-Identifier: Apache-2.0
import { test } from "node:test";
import assert from "node:assert/strict";
import { createHmac } from "node:crypto";
import { Client } from "@modelcontextprotocol/sdk/client/index.js";
import { InMemoryTransport } from "@modelcontextprotocol/sdk/inMemory.js";
import { createServer, checkBaseUrl, configFromEnv } from "../dist/server.js";

const KEY = "sandbox-key-for-tests", SECRET = "sandbox-secret-for-tests", WH = "whsec_test_do_not_use";

/** Fake API: checks the HMAC signature on every request, records calls. */
function fakeApi(responses) {
  const calls = [];
  const fetch = async (url, init) => {
    const u = new URL(url), body = init.body ? Buffer.from(init.body).toString() : "";
    const h = new Headers(init.headers);
    const canon = `${init.method}\n${u.pathname}\n${h.get("X-Timestamp")}\n${h.get("X-Nonce")}\n${body}`;
    assert.equal(h.get("X-Signature"), createHmac("sha256", SECRET).update(canon).digest("hex"));
    calls.push({ method: init.method, path: u.pathname, query: u.search, body });
    const [status, data, meta] = responses.shift() ?? [500, { code: "INTERNAL_ERROR", message: "no response queued" }];
    const payload = status < 300 ? { success: true, code: "SUCCESS", data, meta } : data;
    return new Response(JSON.stringify(payload), { status, headers: { "content-type": "application/json" } });
  };
  return { fetch, calls };
}

async function connect(config) {
  const server = createServer(config);
  const [a, b] = InMemoryTransport.createLinkedPair();
  const client = new Client({ name: "test", version: "1" });
  await Promise.all([server.connect(a), client.connect(b)]);
  return client;
}
const call = async (c, name, args = {}) => {
  const r = await c.callTool({ name, arguments: args });
  return { text: r.content.map((x) => x.text).join(""), isError: !!r.isError };
};
const tx = (o = {}) => ({ id: "tx_1", reference: "INV-1", status: "pending", amount: "250.00", currencyCode: "ZMW", transactionType: "collection", createdAt: "2026-12-22T10:00:00Z", ...o });

test("without credentials only docs and webhook tools exist", async () => {
  const c = await connect({});
  const names = (await c.listTools()).tools.map((t) => t.name).sort();
  assert.deepEqual(names, ["sungakopay_api_reference", "sungakopay_docs_search", "sungakopay_docs_section", "sungakopay_webhook_build_test_event", "sungakopay_webhook_verify"]);
});

test("payment tools need the explicit opt-in", async () => {
  const ro = (await (await connect({ apiKey: KEY, apiSecret: SECRET })).listTools()).tools.map((t) => t.name);
  assert.ok(ro.includes("sungakopay_get_transaction"));
  assert.ok(!ro.some((n) => n.includes("collect") || n.includes("disburse")));
  const rw = await (await connect({ apiKey: KEY, apiSecret: SECRET, allowSandboxPayments: true })).listTools();
  const collect = rw.tools.find((t) => t.name === "sungakopay_sandbox_collect");
  assert.equal(collect.annotations.readOnlyHint, false);
  assert.equal(collect.inputSchema.properties.amount.type, "string");
});

test("the base URL can only be sandbox or a local mock", () => {
  assert.equal(checkBaseUrl("https://sandbox.sungakopay.com/v1.0.0"), "https://sandbox.sungakopay.com/v1.0.0");
  assert.equal(checkBaseUrl("http://127.0.0.1:9999/v1.0.0"), "http://127.0.0.1:9999/v1.0.0");
  for (const bad of ["https://api.sungakopay.com/v1.0.0", "http://sandbox.sungakopay.com/v1.0.0", "https://sandbox.sungakopay.com.evil.example/v1.0.0", "http://10.0.0.5/v1.0.0"]) {
    assert.throws(() => checkBaseUrl(bad), /never talks to production|only point/);
  }
  assert.throws(() => createServer({ apiKey: KEY, apiSecret: SECRET, baseUrl: "https://api.sungakopay.com/v1.0.0" }));
});

test("configuration comes from sandbox-named variables; payments off unless exactly true", () => {
  const c = configFromEnv({ SUNGAKOPAY_SANDBOX_API_KEY: "k", SUNGAKOPAY_SANDBOX_API_SECRET: "s", SUNGAKOPAY_MCP_ALLOW_SANDBOX_PAYMENTS: "1" });
  assert.equal(c.apiKey, "k");
  assert.equal(c.allowSandboxPayments, false);
  assert.equal(configFromEnv({ SUNGAKOPAY_API_KEY: "prod" }).apiKey, undefined);
});

test("docs search, sections and API reference come from the bundled contract", async () => {
  const c = await connect({});
  assert.match((await call(c, "sungakopay_docs_search", { query: "webhook signature" })).text, /SungakoPay-Signature/);
  assert.match((await call(c, "sungakopay_docs_section", {})).text, /Request signing/);
  assert.match((await call(c, "sungakopay_docs_section", { heading: "ambiguous" })).text, /Ambiguous outcomes/);
  const list = JSON.parse((await call(c, "sungakopay_api_reference", {})).text);
  assert.ok(list.operations.some((o) => o.operationId === "createCollection" && o.path === "/v1.0.0/transactions/collection"));
  const op = JSON.parse((await call(c, "sungakopay_api_reference", { operationId: "createCollection" })).text);
  assert.equal(op.requestBody.content["application/json"].schema.properties.amount.type, "string");
  assert.ok((await call(c, "sungakopay_api_reference", { operationId: "nope" })).isError);
});

test("test webhooks verify, are marked local, and never echo the secret", async () => {
  const c = await connect({ webhookSecret: WH });
  for (const eventType of ["webhook.test", "transaction.succeeded", "transaction.failed"]) {
    const { text } = await call(c, "sungakopay_webhook_build_test_event", { eventType });
    assert.ok(!text.includes(WH));
    const headers = JSON.parse(text.split("Headers:\n")[1].split("\n\nBody:")[0]);
    const body = text.split("Body:\n")[1].split("\n\ncurl:")[0];
    const event = JSON.parse(body);
    assert.match(event.id, /^evt_local_/);
    assert.equal(event.environment, "development");
    const v = await call(c, "sungakopay_webhook_verify", { rawBody: body, timestamp: headers["SungakoPay-Timestamp"], signature: headers["SungakoPay-Signature"] });
    assert.ok(!v.isError, v.text);
    const tampered = await call(c, "sungakopay_webhook_verify", { rawBody: body.replace("ZMW", "USD").replace("true", "false"), timestamp: headers["SungakoPay-Timestamp"], signature: headers["SungakoPay-Signature"] });
    assert.ok(tampered.isError);
  }
  assert.ok((await call(await connect({}), "sungakopay_webhook_build_test_event", {})).isError);
});

test("read-only API tools sign requests and normalise reference lookup", async () => {
  const api = fakeApi([[200, [tx({ reference: "INV-1" })], { pagination: {} }], [200, [], { pagination: {} }], [200, tx({ status: "successful" })]]);
  const c = await connect({ apiKey: KEY, apiSecret: SECRET, baseUrl: "http://127.0.0.1:9/v1.0.0", fetch: api.fetch });
  assert.match((await call(c, "sungakopay_find_transaction_by_reference", { reference: " inv-1 " })).text, /"tx_1"/);
  assert.equal((await call(c, "sungakopay_find_transaction_by_reference", { reference: "NEVER-SENT" })).text, "null");
  assert.match((await call(c, "sungakopay_get_transaction", { id: "tx_1" })).text, /successful/);
  assert.deepEqual(api.calls.map((x) => `${x.method} ${x.path}`), ["GET /v1.0.0/transactions", "GET /v1.0.0/transactions", "GET /v1.0.0/transactions/tx_1"]);
});

test("payments: string amounts only, never retried, errors guide recovery without leaking secrets", async () => {
  const api = fakeApi([
    [200, tx()],
    [503, { code: "SERVICE_UNAVAILABLE", message: `upstream echoed ${SECRET}` }],
    [409, { code: "DUPLICATE_TRANSACTION", message: "Duplicate reference" }],
  ]);
  const c = await connect({ apiKey: KEY, apiSecret: SECRET, allowSandboxPayments: true, baseUrl: "http://127.0.0.1:9/v1.0.0", fetch: api.fetch });
  const args = { amount: "250.00", currencyCode: "ZMW", paymentRailId: 3, partyIdentifier: "260977123456", reference: "INV-1" };
  assert.match((await call(c, "sungakopay_sandbox_collect", args)).text, /pending/);
  const bad = await c.callTool({ name: "sungakopay_sandbox_collect", arguments: { ...args, amount: 250 } });
  assert.ok(bad.isError);
  const unknown = await call(c, "sungakopay_sandbox_disburse", args);
  assert.ok(unknown.isError && /outcome is unknown/.test(unknown.text) && !unknown.text.includes(SECRET));
  const dup = await call(c, "sungakopay_sandbox_collect", args);
  assert.match(dup.text, /do not create another/);
  assert.equal(api.calls.filter((x) => x.method === "POST").length, 3, "each POST sent exactly once");
  assert.equal(JSON.parse(api.calls[0].body).amount, "250.00");
});

test("production keys are refused outright", () => {
  assert.throws(() => createServer({ apiKey: "an_prod_x", apiSecret: "ak_prod_y" }), /only accepts sandbox keys/);
  assert.throws(() => createServer({ apiKey: "custom", apiSecret: "ak_prod_y" }), /only accepts sandbox keys/);
});
