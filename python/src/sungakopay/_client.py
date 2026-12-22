# Copyright 2026 Sungako Technologies
# SPDX-License-Identifier: Apache-2.0

import json
import platform
import random
import re
import time
import urllib.parse
from typing import Any, Dict, List, Mapping, Optional

from . import _generated as g
from ._core import (
    SungakoPayError,
    TransactionNotFinalError,
    Transport,
    TransportError,
    backoff_seconds,
    encode_body,
    encode_query,
    quote_path,
    signed_headers,
    urllib_transport,
)
from ._version import __version__

ENVIRONMENTS = {
    # Simulated payment rails. No real money moves.
    "sandbox": "https://sandbox.sungakopay.com/v1.0.0",
    # Real money.
    "production": "https://api.sungakopay.com/v1.0.0",
}


def check_key_environment(api_key: str, host: str) -> None:
    """Fails fast when a key is used against another environment's host.

    The API enforces this too (401). Keys start an_prod_ or an_sbox_.
    """
    host_env = {"api.sungakopay.com": "production", "sandbox.sungakopay.com": "sandbox",
                "api-development.sungakopay.com": "development"}.get(host.lower())
    key_env = "production" if api_key.startswith("an_prod_") else "sandbox" if api_key.startswith("an_sbox_") else None
    if host_env is None or key_env is None or (key_env == "production") == (host_env == "production"):
        return
    raise ValueError(f"SungakoPay: this is a {key_env} API key, but the client is set to {host_env} ({host}). "
                     "A key only works in the environment it was created in.")


class SungakoPay:
    """SungakoPay Partner API client. Use it only on a server you control:
    the API secret can move money.

    >>> sungako = SungakoPay(api_key=os.environ["SUNGAKOPAY_API_KEY"],
    ...                      api_secret=os.environ["SUNGAKOPAY_API_SECRET"],
    ...                      environment="sandbox")
    >>> tx = sungako.transactions.collect({"amount": "250.00", "currencyCode": "ZMW",
    ...     "paymentRailId": 3, "partyIdentifier": "260977123456", "reference": "INV-12345"})

    It adds no payment rules of its own: amounts, fees, limits, permissions
    and approvals are decided by the API.
    """

    def __init__(
        self,
        api_key: str,
        api_secret: str,
        environment: str = "sandbox",
        *,
        base_url: Optional[str] = None,
        max_retries: int = 2,
        timeout: float = 30.0,
        app_info: Optional[str] = None,
        transport: Optional[Transport] = None,
    ):
        if not api_key or not api_secret:
            raise ValueError("SungakoPay: api_key and api_secret are required.")
        base = base_url or ENVIRONMENTS.get(environment)
        if not base:
            raise ValueError('SungakoPay: environment must be "sandbox" or "production".')
        self._api_key = api_key
        self._api_secret = api_secret
        self._base = base.rstrip("/")
        check_key_environment(api_key, urllib.parse.urlparse(self._base).hostname or "")
        self._base_path = urllib.parse.urlparse(self._base).path.rstrip("/")
        self._max_retries = max_retries
        self._timeout = timeout
        self._transport: Transport = transport or urllib_transport
        self._user_agent = f"sungakopay-python/{__version__} python/{platform.python_version()}" + (f" {app_info}" if app_info else "")
        self.transactions = Transactions(self)
        self.payment_rails = PaymentRails(self)
        self.reconciliations = Reconciliations(self)
        self.reference = ReferenceData(self)

    def request(
        self,
        operation_id: str,
        path: Optional[Mapping[str, Any]] = None,
        query: Optional[Mapping[str, Any]] = None,
        body: Optional[Mapping[str, Any]] = None,
    ) -> Dict[str, Any]:
        """Calls any operation in the contract by its operationId and returns
        the decoded envelope ({success, code, message, traceId, data, meta})."""
        if operation_id not in g.ROUTES:
            raise ValueError(f"SungakoPay: unknown operation {operation_id}.")
        method, template, _, _, _ = g.ROUTES[operation_id]
        path = path or {}

        def fill(m: "re.Match[str]") -> str:
            value = path.get(m.group(1))
            if value is None or value == "":
                raise ValueError(f'SungakoPay: {operation_id} needs path parameter "{m.group(1)}".')
            return quote_path(value)

        relative = re.sub(r"\{(\w+)\}", fill, template)
        qs = encode_query(query or {})
        url = self._base + relative + (f"?{qs}" if qs else "")
        data = None if body is None else encode_body(body)
        retries = self._max_retries if method == "GET" else 0

        attempt = 0
        while True:
            # Signed per attempt: the API rejects a reused nonce. The query
            # string is not part of the signature.
            headers = signed_headers(self._api_key, self._api_secret, method, self._base_path + relative, data or b"")
            headers.update({"Accept": "application/json", "User-Agent": self._user_agent})
            if data is not None:
                headers["Content-Type"] = "application/json"
            try:
                status, resp_headers, raw = self._transport(method, url, headers, data, self._timeout)
            except TransportError:
                if attempt >= retries:
                    raise
                time.sleep(backoff_seconds(attempt, None))
                attempt += 1
                continue
            if attempt < retries and status in (429, 502, 503, 504):
                time.sleep(backoff_seconds(attempt, resp_headers.get("retry-after")))
                attempt += 1
                continue
            try:
                payload = json.loads(raw) if raw else None
            except ValueError:
                payload = None
            if not 200 <= status < 300:
                e = payload if isinstance(payload, dict) else {}
                raise SungakoPayError(status, str(e.get("code") or f"HTTP_{status}"), str(e.get("message") or f"HTTP {status}"), e.get("traceId"), e.get("data"))
            if not isinstance(payload, dict):
                raise SungakoPayError(status, "INVALID_RESPONSE", "SungakoPay: response was not JSON.")
            return payload


def _normalize_reference(reference: str) -> str:
    """The API's uniqueness rule for references: lower(trim(reference))."""
    return reference.strip(" ").lower()


class Transactions:
    def __init__(self, client: SungakoPay):
        self._c = client

    def collect(self, request: g.CollectionRequest) -> g.TransactionResponse:
        """Requests a payment from a customer. Usually returns status "pending":
        wait for a webhook or poll ``get``. If ``paymentAction`` is set, redirect
        the customer to ``paymentAction["url"]`` (card) or show the bank-transfer
        instructions. Never retried automatically: after a timeout use
        ``find_by_reference`` before sending again with the same reference."""
        return self._c.request("createCollection", body=request)["data"]

    def disburse(self, request: g.DisburseOrCollectRequest) -> g.TransactionResponse:
        """Sends money from your merchant balance. Never retried automatically."""
        return self._c.request("createDisbursement", body=request)["data"]

    def refund(self, request: g.RefundRequest) -> g.TransactionResponse:
        """Refunds all (omit amount) or part of a successful collection."""
        return self._c.request("createRefund", body=request)["data"]

    def refund_summary(self, source_transaction_id: str) -> g.RefundSummary:
        return self._c.request("getRefundSummary", path={"sourceId": source_transaction_id})["data"]

    def get(self, transaction_id: str) -> g.TransactionResponse:
        """Current, authoritative state of a transaction."""
        return self._c.request("getTransaction", path={"id": transaction_id})["data"]

    def list(self, **query: Any) -> Dict[str, Any]:
        """``{"items": [...], "pagination": {...}}``. Query: page, limit, sortBy, order, reference."""
        r = self._c.request("listTransactions", query=query)
        return {"items": r["data"], "pagination": (r.get("meta") or {}).get("pagination", {})}

    def find_by_reference(self, reference: str) -> Optional[g.TransactionResponse]:
        """The transaction created with ``reference``, or None if none exists (the
        payment was not created). Use it after an ambiguous outcome instead of
        sending a new payment::

            try:
                tx = sungako.transactions.collect(request)
            except SungakoPayError as e:
                if not e.is_retryable:
                    raise
                # Outcome unknown: the API may have accepted the payment.
                tx = sungako.transactions.find_by_reference(request["reference"]) \\
                    or sungako.transactions.collect(request)  # same reference

        References match as SungakoPay's duplicate check does: ignoring letter
        case and surrounding spaces, within your own account. If the lookup
        itself fails, retry the lookup; do not resend the payment until a lookup
        succeeds.
        """
        if not reference.strip():
            raise ValueError("SungakoPay: reference is required.")
        want = _normalize_reference(reference)
        for tx in self.list(reference=reference, limit=10)["items"]:
            if _normalize_reference(str(tx.get("reference", ""))) == want:
                return tx
        return None

    def wait_for_final(self, transaction_id: str, *, interval: float = 2.0, max_interval: float = 30.0, timeout: float = 600.0) -> g.TransactionResponse:
        """Polls ``get`` until the transaction is successful or failed, with
        exponential backoff and jitter, for at most ``timeout`` seconds (default
        10 minutes). Raises TransactionNotFinalError carrying the last state when
        time runs out: the payment is still in progress, not failed. Prefer
        webhooks in production."""
        deadline = time.monotonic() + timeout
        last: Optional[g.TransactionResponse] = None
        while True:
            try:
                last = self.get(transaction_id)
                if last.get("status") in ("successful", "failed"):
                    return last
            except SungakoPayError as e:
                # A rejected request (bad ID, permissions) will not improve by waiting.
                if not e.is_retryable:
                    raise
            pause = min(interval * (0.75 + random.random() * 0.25), deadline - time.monotonic())
            if pause <= 0:
                raise TransactionNotFinalError(last)
            time.sleep(pause)
            interval = min(interval * 2, max_interval)


class PaymentRails:
    def __init__(self, client: SungakoPay):
        self._c = client

    def list(self, category: Optional[str] = None) -> List[g.PaymentRail]:
        """Channels your credentials may use. Pass the returned id as paymentRailId.
        category: "mobile_money", "card", "wallet" or "bank"."""
        return self._c.request("listPaymentRails", query={"category": category})["data"]

    def get(self, rail_id: Any) -> g.PaymentRail:
        return self._c.request("getPaymentRail", path={"id": rail_id})["data"]


class Reconciliations:
    def __init__(self, client: SungakoPay):
        self._c = client

    def create(self, request: g.ReconciliationRequest) -> g.Reconciliation:
        """Compares up to 5,000 of your records with SungakoPay's. Never changes money."""
        return self._c.request("createReconciliation", body=request)["data"]

    def list(self, page: int = 1, limit: int = 20) -> Dict[str, Any]:
        r = self._c.request("listReconciliations", query={"page": page, "limit": limit})
        return {"items": r["data"], "pagination": (r.get("meta") or {}).get("pagination", {})}

    def get(self, reconciliation_id: str) -> g.Reconciliation:
        return self._c.request("getReconciliation", path={"id": reconciliation_id})["data"]

    def items(self, reconciliation_id: str, result: Optional[str] = None, page: int = 1, limit: int = 100) -> Dict[str, Any]:
        r = self._c.request("listReconciliationItems", path={"id": reconciliation_id}, query={"result": result, "page": page, "limit": limit})
        return {"items": r["data"], "pagination": (r.get("meta") or {}).get("pagination", {})}

    def report(self, reconciliation_id: str, request: g.ReconciliationReportRequest) -> g.Reconciliation:
        return self._c.request("reportReconciliation", path={"id": reconciliation_id}, body=request)["data"]


class ReferenceData:
    """Countries, currencies, statuses and transaction types."""

    def __init__(self, client: SungakoPay):
        self._c = client

    def countries(self) -> List[Dict[str, Any]]:
        return self._c.request("listCountries")["data"]

    def currency(self, code: str) -> Dict[str, Any]:
        return self._c.request("getCurrency", path={"id": code})["data"]

    def currency_codes(self) -> List[str]:
        return self._c.request("listCurrencyCodes")["data"]

    def statuses(self) -> List[Dict[str, Any]]:
        return self._c.request("listStatuses")["data"]

    def transaction_types(self) -> List[Dict[str, Any]]:
        return self._c.request("listTransactionTypes")["data"]
