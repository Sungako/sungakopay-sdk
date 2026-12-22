import { test } from "node:test";
import assert from "node:assert/strict";
import { pollPaymentStatus, PaymentStatusError, PaymentStatusTimeoutError, isFinalStatus, usePaymentStatus } from "../dist/index.js";

function fakeFetch(replies) {
  const calls = [];
  const f = async (url, init) => {
    calls.push({ url, init });
    const r = replies.shift();
    if (r instanceof Error) throw r;
    return new Response(JSON.stringify(r.body ?? {}), { status: r.status ?? 200 });
  };
  return { f, calls };
}

test("polls until final, tolerating network errors and 5xx", async () => {
  const { f, calls } = fakeFetch([{ body: { id: "t", status: "pending" } }, new TypeError("offline"), { status: 503 }, { body: { id: "t", status: "successful" } }]);
  const seen = [];
  const t = await pollPaymentStatus("t 1", { fetch: f, intervalMs: 1, endpoint: "/api/pay/status" }, (s) => seen.push(s.status));
  assert.equal(t.status, "successful");
  assert.deepEqual(seen, ["pending", "successful"]);
  assert.equal(calls[0].url, "/api/pay/status?id=t%201");
  assert.equal(calls[0].init.credentials, "same-origin");
});

test("stops on 4xx", async () => {
  const { f } = fakeFetch([{ status: 404 }]);
  await assert.rejects(pollPaymentStatus("t", { fetch: f, intervalMs: 1 }), PaymentStatusError);
});

test("times out with the last state", async () => {
  const { f } = fakeFetch(Array.from({ length: 50 }, () => ({ body: { id: "t", status: "pending" } })));
  const err = await pollPaymentStatus("t", { fetch: f, intervalMs: 5, timeoutMs: 20 }).catch((e) => e);
  assert.ok(err instanceof PaymentStatusTimeoutError);
  assert.equal(err.last.status, "pending");
});

test("abort stops polling", async () => {
  const { f } = fakeFetch(Array.from({ length: 50 }, () => ({ body: { id: "t", status: "pending" } })));
  const c = new AbortController();
  const p = pollPaymentStatus("t", { fetch: f, intervalMs: 1000 }, () => c.abort(), c.signal);
  await assert.rejects(p);
});

test("exports", () => {
  assert.equal(typeof usePaymentStatus, "function");
  assert.ok(isFinalStatus("failed") && !isFinalStatus("pending"));
});
