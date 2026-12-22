# Copyright 2026 Sungako Technologies
# SPDX-License-Identifier: Apache-2.0

import hashlib
import hmac
import json
import pathlib
import unittest
import urllib.parse

import sungakopay
from sungakopay import (
    SungakoPay,
    SungakoPayError,
    TransactionNotFinalError,
    TransportError,
    WebhookVerificationError,
    canonical_request,
    sign,
    sign_webhook,
    signed_headers,
    verify_webhook,
)
from sungakopay._generated import ROUTES

VECTORS = json.loads((pathlib.Path(__file__).resolve().parents[2] / "openapi/sdk-conformance.json").read_text())


class FakeApi:
    """Verifies every signature independently, as the server does."""

    def __init__(self):
        self.requests = []
        self.responses = []

    def __call__(self, method, url, headers, body, timeout):
        self.requests.append({"method": method, "url": url, "headers": dict(headers), "body": body})
        path = urllib.parse.urlparse(url).path
        canon = f"{method}\n{path}\n{headers['X-Timestamp']}\n{headers['X-Nonce']}\n".encode() + (body or b"")
        if not hmac.compare_digest(hmac.new(b"secret", canon, hashlib.sha256).hexdigest(), headers["X-Signature"]):
            return 401, {}, b'{"code":"AUTHENTICATION_FAILED","message":"bad signature"}'
        nxt = self.responses.pop(0) if self.responses else (500, b"{}")
        if isinstance(nxt, Exception):
            raise nxt
        return nxt[0], {"retry-after": "0"}, nxt[1]


def ok(data, **extra):
    return 200, json.dumps({"success": True, "code": "SUCCESS", "data": data, **extra}).encode()


def tx(status, reference="INV-1"):
    return {"id": "tx_1", "reference": reference, "status": status, "amount": "250.00", "currencyCode": "ZMW"}


class Conformance(unittest.TestCase):
    def test_request_signing(self):
        for v in VECTORS["requestSigning"]:
            canon = canonical_request(v["method"], v["path"], v["timestamp"], v["nonce"], v["body"])
            self.assertEqual(v["canonicalRequest"].encode(), canon, v["name"])
            self.assertEqual(v["expectedSignature"], sign(v["secret"], canon), v["name"])
            h = signed_headers("k", v["secret"], v["method"], v["path"], v["body"].encode(), int(v["timestamp"]), v["nonce"])
            self.assertEqual(v["expectedSignature"], h["X-Signature"], v["name"])

    def test_webhook_signatures(self):
        for v in VECTORS["webhookSignature"]:
            if v["valid"]:
                self.assertEqual(v["expectedSignature"], sign_webhook(v["secret"], int(v["timestamp"]), v["body"]), v["name"])
            headers = {"SungakoPay-Timestamp": str(v["timestamp"]), "SungakoPay-Signature": v["signatureHeader"]}
            try:
                verify_webhook(v["body"].encode(), headers, v["secret"], now=int(v["timestamp"]))
                self.assertTrue(v["valid"], v["name"] + " should be rejected")
            except WebhookVerificationError:
                self.assertFalse(v["valid"], v["name"] + " should be accepted")


class Client(unittest.TestCase):
    def setUp(self):
        self.api = FakeApi()
        self.c = SungakoPay("key", "secret", base_url="https://sandbox.example/v1.0.0", transport=self.api)

    def test_collect_signs_exact_utf8_body(self):
        self.api.responses.append(ok(tx("pending")))
        r = self.c.transactions.collect({"amount": "250.00", "currencyCode": "ZMW", "paymentRailId": 3,
                                         "partyIdentifier": "260977123456", "reference": "INV-1", "description": "Malipilo — Chipata ✓"})
        self.assertEqual("pending", r["status"])
        req = self.api.requests[0]
        self.assertEqual("https://sandbox.example/v1.0.0/transactions/collection", req["url"])
        self.assertIn("Malipilo — Chipata ✓".encode(), req["body"])

    def test_amount_must_be_a_decimal_string(self):
        with self.assertRaises(TypeError):
            self.c.transactions.collect({"amount": 250.0, "currencyCode": "ZMW", "paymentRailId": 3, "reference": "X"})

    def test_errors_carry_code_and_trace(self):
        self.api.responses.append((409, b'{"code":"DUPLICATE_TRANSACTION","message":"dup","traceId":"t-1"}'))
        with self.assertRaises(SungakoPayError) as cm:
            self.c.transactions.collect({"amount": "1.00", "currencyCode": "ZMW", "paymentRailId": 3, "reference": "X"})
        self.assertTrue(cm.exception.is_duplicate)
        self.assertEqual("t-1", cm.exception.trace_id)
        self.assertFalse(cm.exception.is_retryable)

    def test_get_retried_with_fresh_nonce_and_query_not_signed(self):
        self.api.responses += [(503, b"{}"), ok([tx("pending")], meta={"pagination": {"page": 2}})]
        page = self.c.transactions.list(page=2, limit=50)
        self.assertEqual(2, page["pagination"]["page"])
        self.assertEqual(2, len(self.api.requests))
        self.assertNotEqual(self.api.requests[0]["headers"]["X-Nonce"], self.api.requests[1]["headers"]["X-Nonce"])
        self.assertTrue(self.api.requests[1]["url"].endswith("/transactions?page=2&limit=50"))

    def test_payment_post_never_retried(self):
        self.api.responses.append(TransportError("reset"))
        with self.assertRaises(TransportError) as cm:
            self.c.transactions.disburse({"amount": "1.00", "currencyCode": "ZMW", "paymentRailId": 3, "reference": "X", "partyIdentifier": "260977123456"})
        self.assertTrue(cm.exception.is_retryable)
        self.assertEqual(1, len(self.api.requests))

    def test_find_by_reference(self):
        self.api.responses.append(ok([tx("pending")], meta={"pagination": {}}))
        self.assertEqual("tx_1", self.c.transactions.find_by_reference(" inv-1 ")["id"])
        self.api.responses.append(ok([], meta={"pagination": {}}))
        self.assertIsNone(self.c.transactions.find_by_reference("NEVER-SENT"))
        self.api.responses.append(ok([tx("pending")], meta={"pagination": {}}))
        self.assertIsNone(self.c.transactions.find_by_reference("INV-1,OTHER"))

    def test_wait_for_final(self):
        self.api.responses += [ok(tx("pending")), (503, b"{}"), (503, b"{}"), (503, b"{}"), ok(tx("successful"))]
        self.assertEqual("successful", self.c.transactions.wait_for_final("tx_1", interval=0.01, timeout=5)["status"])

    def test_wait_for_final_is_bounded(self):
        self.api.responses += [ok(tx("processing")) for _ in range(50)]
        with self.assertRaises(TransactionNotFinalError) as cm:
            self.c.transactions.wait_for_final("tx_1", interval=0.01, max_interval=0.02, timeout=0.1)
        self.assertEqual("processing", cm.exception.last_transaction["status"])

    def test_wait_for_final_stops_on_client_error(self):
        self.api.responses.append((404, b'{"code":"NOT_FOUND","message":"no"}'))
        with self.assertRaises(SungakoPayError):
            self.c.transactions.wait_for_final("missing", interval=0.01, timeout=5)

    def test_every_contract_operation_is_callable(self):
        for op, (method, _, path_params, _, body) in ROUTES.items():
            self.api.responses.append(ok([]))
            self.c.request(op, path={p: "x" for p in path_params}, body={"reference": "r"} if body else None)
            self.assertEqual(method, self.api.requests[-1]["method"], op)

    def test_webhook_round_trip_and_tolerance(self):
        body = b'{"id":"evt_1","type":"webhook.test","test":true}'
        headers = {"sungakopay-timestamp": "1000", "sungakopay-signature": sign_webhook("whsec", 1000, body)}
        self.assertEqual("evt_1", verify_webhook(body, headers, ["old", "whsec"], now=1000)["id"])
        with self.assertRaises(WebhookVerificationError):
            verify_webhook(body, headers, "whsec", now=1301)

    def test_requires_credentials_and_known_environment(self):
        with self.assertRaises(ValueError):
            SungakoPay("", "s")
        with self.assertRaises(ValueError):
            SungakoPay("k", "s", environment="live")
        self.assertEqual(sungakopay.API_VERSION, "1.0.0")


if __name__ == "__main__":
    unittest.main()


class KeyEnvironmentTest(unittest.TestCase):
    def test_key_must_match_environment(self):
        SungakoPay("an_sbox_x", "s", "sandbox")
        SungakoPay("an_prod_x", "s", "production")
        SungakoPay("an_prod_x", "s", "sandbox", base_url="http://127.0.0.1:9/v1.0.0")
        for key, env in (("an_prod_x", "sandbox"), ("an_sbox_x", "production")):
            with self.assertRaisesRegex(ValueError, "only works in the environment it was created in"):
                SungakoPay(key, "s", env)
