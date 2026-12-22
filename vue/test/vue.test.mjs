import { test } from "node:test";
import assert from "node:assert/strict";
import { effectScope, nextTick, ref } from "vue";
import { usePaymentStatus } from "../dist/index.js";

test("composable follows the payment and restarts when the id changes", async () => {
  const replies = { a: [{ id: "a", status: "pending" }, { id: "a", status: "successful" }], b: [{ id: "b", status: "failed" }] };
  const fetch = async (url) => {
    const id = new URL(url, "http://x").searchParams.get("id");
    return new Response(JSON.stringify(replies[id].shift()), { status: 200 });
  };
  const id = ref("a");
  const scope = effectScope();
  const s = scope.run(() => usePaymentStatus(id, { fetch, intervalMs: 1 }));
  for (let i = 0; i < 50 && !s.isFinal.value; i++) await new Promise((r) => setTimeout(r, 5));
  assert.equal(s.status.value, "successful");
  assert.equal(s.isPolling.value, false);
  id.value = "b";
  await nextTick();
  for (let i = 0; i < 50 && s.status.value !== "failed"; i++) await new Promise((r) => setTimeout(r, 5));
  assert.equal(s.status.value, "failed");
  scope.stop();
});

test("no id means no polling", () => {
  const scope = effectScope();
  const s = scope.run(() => usePaymentStatus(null, { fetch: () => assert.fail("fetched") }));
  assert.equal(s.isPolling.value, false);
  scope.stop();
});
