import { test } from "node:test";
import assert from "node:assert/strict";
import { createWebhookHandler, createStatusHandler, signWebhook, SungakoPay } from "../dist/index.js";

const body = JSON.stringify({ id: "evt_1", type: "transaction.succeeded", data: { transaction: { id: "t1" } } });

async function signed(secret, payload = body) {
  const ts = Math.floor(Date.now() / 1000);
  return new Request("https://shop.example/api/sungakopay/webhook", {
    method: "POST",
    body: payload,
    headers: { "SungakoPay-Timestamp": String(ts), "SungakoPay-Signature": await signWebhook(secret, ts, payload) },
  });
}

test("webhook handler verifies the raw body", async () => {
  const events = [];
  const handler = createWebhookHandler({ secret: "whsec", onEvent: (e) => events.push(e.id) });
  assert.equal((await handler(await signed("whsec"))).status, 200);
  assert.equal((await handler(await signed("other"))).status, 400);
  assert.deepEqual(events, ["evt_1"]);
});

test("webhook handler refuses to run without a secret", async () => {
  delete process.env.SUNGAKOPAY_WEBHOOK_SECRET;
  const handler = createWebhookHandler({ onEvent: () => assert.fail() });
  assert.equal((await handler(await signed("whsec"))).status, 500);
});

function client(reply) {
  return new SungakoPay({
    apiKey: "an_sbox_k", apiSecret: "s", environment: "sandbox", maxRetries: 0,
    fetch: async () => new Response(JSON.stringify(reply.body), { status: reply.status }),
  });
}

test("status handler requires authorize and returns a safe subset", async () => {
  assert.throws(() => createStatusHandler({}));
  const tx = { id: "t1", status: "pending", amount: "5.00", currencyCode: "ZMW", reference: "R", partyIdentifier: "260977123456", platformFee: "0.10" };
  const handler = createStatusHandler({ client: client({ status: 200, body: { data: tx } }), authorize: (_r, id) => id === "t1" });
  const ok = await handler(new Request("https://shop.example/api/sungakopay/status?id=t1"));
  assert.equal(ok.status, 200);
  assert.deepEqual(await ok.json(), { id: "t1", status: "pending", amount: "5.00", currencyCode: "ZMW", reference: "R", failureReason: null });
  assert.equal((await handler(new Request("https://shop.example/api/sungakopay/status?id=t2"))).status, 404);
  assert.equal((await handler(new Request("https://shop.example/api/sungakopay/status"))).status, 400);
});

test("status handler maps temporary failures to 503", async () => {
  const handler = createStatusHandler({ client: client({ status: 502, body: {} }), authorize: () => true });
  assert.equal((await handler(new Request("https://shop.example/s?id=t1"))).status, 503);
});
