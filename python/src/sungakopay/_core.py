# Copyright 2026 Sungako Technologies
# SPDX-License-Identifier: Apache-2.0
"""Signing, errors, transport and webhooks. Hand-written; the contract lives in _generated."""

import hashlib
import hmac
import json
import random
import time
import urllib.error
import urllib.parse
import urllib.request
import uuid
from typing import Any, Dict, Iterable, Mapping, Optional, Protocol, Tuple, Union

# ── Request signing ────────────────────────────────────────────────────────


def canonical_request(method: str, path: str, timestamp: str, nonce: str, body: Union[str, bytes]) -> bytes:
    """METHOD \\n PATH \\n TIMESTAMP \\n NONCE \\n BODY. PATH includes /v1.0.0, no query string."""
    raw = body.encode() if isinstance(body, str) else body
    return f"{method.upper()}\n{path}\n{timestamp}\n{nonce}\n".encode() + raw


def sign(secret: str, canonical: bytes) -> str:
    """Lowercase hex HMAC-SHA256 of the canonical request."""
    return hmac.new(secret.encode(), canonical, hashlib.sha256).hexdigest()


def signed_headers(
    api_key: str, api_secret: str, method: str, path: str, body: bytes,
    timestamp: Optional[int] = None, nonce: Optional[str] = None,
) -> Dict[str, str]:
    """Headers for one request. Never reuse them: the API rejects a reused nonce."""
    ts = str(timestamp if timestamp is not None else int(time.time()))
    n = nonce or str(uuid.uuid4())
    return {
        "X-Api-Key": api_key,
        "X-Timestamp": ts,
        "X-Nonce": n,
        "X-Signature": sign(api_secret, canonical_request(method, path, ts, n, body)),
    }


# ── Errors ─────────────────────────────────────────────────────────────────


class SungakoPayError(Exception):
    """An error response from the API. Handle by ``code``; log ``trace_id``."""

    def __init__(self, status: int, code: str, message: str, trace_id: Optional[str] = None, data: Any = None):
        super().__init__(f"{message} (trace {trace_id})" if trace_id else message)
        self.status = status
        self.code = code
        self.message = message
        self.trace_id = trace_id
        self.data = data

    @property
    def is_duplicate(self) -> bool:
        """The reference was already used: look up the original payment instead of paying again."""
        return self.code == "DUPLICATE_TRANSACTION"

    @property
    def is_authentication(self) -> bool:
        return self.status == 401

    @property
    def is_retryable(self) -> bool:
        """5xx, 429 or no response: the outcome of a payment POST is unknown."""
        return self.status == 0 or self.status == 429 or self.status >= 500


class TransportError(SungakoPayError):
    """No response was received. For a payment POST the outcome is unknown:
    look the payment up by reference before sending it again."""

    def __init__(self, message: str):
        super().__init__(0, "TRANSPORT_ERROR", message)


class WebhookVerificationError(Exception):
    """The webhook is missing headers, too old, or not signed with your secret. Respond 400."""


class TransactionNotFinalError(Exception):
    """wait_for_final ran out of time. The payment is still in progress, not failed."""

    def __init__(self, last_transaction: Optional[Mapping[str, Any]]):
        self.last_transaction = last_transaction
        if last_transaction:
            msg = f"SungakoPay: transaction {last_transaction.get('id')} is still {last_transaction.get('status')}."
        else:
            msg = "SungakoPay: transaction is not final yet."
        super().__init__(msg)


# ── Transport ──────────────────────────────────────────────────────────────


class Transport(Protocol):
    """Sends one HTTP request. Replace it in tests or to use your own HTTP client.
    Returns (status, lower-cased headers, body). Raises TransportError when no
    response was received."""

    def __call__(self, method: str, url: str, headers: Mapping[str, str], body: Optional[bytes], timeout: float) -> Tuple[int, Dict[str, str], bytes]: ...


class _NoRedirect(urllib.request.HTTPRedirectHandler):
    def redirect_request(self, req, fp, code, msg, headers, newurl):  # noqa: D401
        return None


_opener = urllib.request.build_opener(_NoRedirect)


def urllib_transport(method: str, url: str, headers: Mapping[str, str], body: Optional[bytes], timeout: float) -> Tuple[int, Dict[str, str], bytes]:
    if not url.startswith(("https://", "http://")):
        raise ValueError("SungakoPay: base URL must be http(s)")
    req = urllib.request.Request(url, data=body, method=method, headers=dict(headers))
    try:
        with _opener.open(req, timeout=timeout) as r:  # noqa: S310 - scheme checked above
            return r.status, {k.lower(): v for k, v in r.headers.items()}, r.read()
    except urllib.error.HTTPError as e:
        return e.code, {k.lower(): v for k, v in (e.headers or {}).items()}, e.read() or b""
    except (urllib.error.URLError, TimeoutError, OSError) as e:
        raise TransportError(f"SungakoPay: request failed: {e}") from e


# ── Webhooks ───────────────────────────────────────────────────────────────

HEADER_EVENT_ID = "SungakoPay-Event-Id"
HEADER_EVENT = "SungakoPay-Event"
HEADER_TIMESTAMP = "SungakoPay-Timestamp"
HEADER_SIGNATURE = "SungakoPay-Signature"


def sign_webhook(secret: str, timestamp: int, payload: Union[str, bytes]) -> str:
    """The SungakoPay-Signature value for a payload. Useful for testing your handler."""
    raw = payload.encode() if isinstance(payload, str) else payload
    return "v1=" + hmac.new(secret.encode(), f"{timestamp}.".encode() + raw, hashlib.sha256).hexdigest()


def _header(headers: Mapping[str, Any], name: str) -> Optional[str]:
    for k, v in headers.items():
        if k.lower() == name.lower():
            if isinstance(v, (list, tuple)):
                v = v[0] if v else None
            return None if v is None else str(v)
    return None


def verify_webhook(
    payload: Union[str, bytes], headers: Mapping[str, Any], secrets: Union[str, Iterable[str]],
    tolerance_seconds: int = 300, now: Optional[int] = None,
) -> Dict[str, Any]:
    """Verifies a delivery and returns the decoded event.

    Pass the raw body exactly as received (Django: ``request.body``; Flask:
    ``request.get_data()``; FastAPI: ``await request.body()``). During a secret
    rotation pass both secrets. A valid signature proves SungakoPay sent the
    event, not that it is new: deduplicate by event id and confirm the
    transaction with ``transactions.get`` before fulfilling an order.
    """
    ts_raw = _header(headers, HEADER_TIMESTAMP)
    signature = _header(headers, HEADER_SIGNATURE)
    if not ts_raw or not signature:
        raise WebhookVerificationError("Missing SungakoPay-Timestamp or SungakoPay-Signature header.")
    if not ts_raw.isdigit():
        raise WebhookVerificationError("Invalid SungakoPay-Timestamp header.")
    ts = int(ts_raw)
    current = int(time.time()) if now is None else now
    if tolerance_seconds > 0 and abs(current - ts) > tolerance_seconds:
        raise WebhookVerificationError("Webhook timestamp is outside the tolerance.")
    candidates = [c.strip() for c in signature.split(",")]
    for secret in [secrets] if isinstance(secrets, str) else list(secrets):
        if not secret:
            continue
        expected = sign_webhook(secret, ts, payload)
        if any(hmac.compare_digest(expected, c) for c in candidates):
            try:
                event = json.loads(payload)
            except ValueError as e:
                raise WebhookVerificationError("Webhook body is not JSON.") from e
            if not isinstance(event, dict):
                raise WebhookVerificationError("Webhook body is not a JSON object.")
            return event
    raise WebhookVerificationError("Webhook signature does not match.")


def backoff_seconds(attempt: int, retry_after: Optional[str]) -> float:
    if retry_after:
        try:
            s = float(retry_after)
            if 0 <= s <= 60:
                return s
        except ValueError:
            pass
    base = min(0.5 * 2**attempt, 8.0)
    return base / 2 + random.random() * base / 2


def encode_body(body: Mapping[str, Any]) -> bytes:
    """JSON exactly as signed and sent. Amounts must be decimal strings: a
    float or int amount is rejected rather than converted, so binary floating
    point never touches money."""
    for field in ("amount",):
        if field in body and not isinstance(body[field], str):
            raise TypeError(f'SungakoPay: {field} must be a decimal string such as "250.00", not {type(body[field]).__name__}.')
    return json.dumps(body, separators=(",", ":"), ensure_ascii=False).encode()


def quote_path(value: Any) -> str:
    return urllib.parse.quote(str(value), safe="")


def encode_query(query: Mapping[str, Any]) -> str:
    items = [(k, str(v).lower() if isinstance(v, bool) else str(v)) for k, v in query.items() if v is not None]
    return urllib.parse.urlencode(items, quote_via=urllib.parse.quote) if items else ""
