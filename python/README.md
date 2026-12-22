# SungakoPay Python SDK

Official Python client for the [SungakoPay](https://sungakopay.com) Partner API.

- Python 3.10+, standard library only (no runtime dependencies). Typed (`py.typed`).
- Signs every request (HMAC-SHA256, fresh nonce per attempt).
- Amounts are decimal strings. A float, int or `Decimal` amount is rejected, never converted.
- Payment POSTs are never retried. GETs retry on network errors, 429, 502, 503 and 504.
- Server-side only: the API secret can move money.

> **Pre-release (0.x).** The API may change in a minor version until 1.0.

## Install

```bash
pip install sungakopay
```

## Collect a payment

```python
import os
from sungakopay import SungakoPay, SungakoPayError, TransportError

sungako = SungakoPay(os.environ["SUNGAKOPAY_API_KEY"], os.environ["SUNGAKOPAY_API_SECRET"], "sandbox")

rail = sungako.payment_rails.list(category="mobile_money")[0]
try:
    tx = sungako.transactions.collect({
        "amount": "250.00",            # decimal string, never a float
        "currencyCode": "ZMW",
        "paymentRailId": rail["id"],
        "partyIdentifier": "260977123456",
        "reference": "ORDER-10042",    # unique; it is the idempotency key
    })
except TransportError:
    # No response: the outcome is unknown. Look it up; do not pay again.
    tx = sungako.transactions.find_by_reference("ORDER-10042")
except SungakoPayError as e:
    if not e.is_duplicate:
        raise  # handle by e.code; log e.trace_id
    tx = sungako.transactions.find_by_reference("ORDER-10042")
```

`tx["status"]` is usually `pending`. Wait for a webhook, or poll with
`sungako.transactions.wait_for_final(tx["id"])`, which is bounded (10 minutes by
default) and raises `TransactionNotFinalError` when time runs out: the payment
is still in progress, not failed.

## Webhooks

Verify the raw body (Django `request.body`, Flask `request.get_data()`, FastAPI
`await request.body()`):

```python
from sungakopay import verify_webhook, WebhookVerificationError

@app.post("/webhooks/sungakopay")            # Flask
def sungakopay_webhook():
    try:
        event = verify_webhook(request.get_data(), request.headers, os.environ["SUNGAKOPAY_WEBHOOK_SECRET"])
    except WebhookVerificationError:
        return "", 400
    # A valid signature does not mean the event is new: deduplicate by event["id"].
    # Confirm with sungako.transactions.get(...) before fulfilling an order.
    return "", 204
```

During a secret rotation pass a list of both secrets.

## Documentation

- [Integration guide](https://sungakopay.com/developers/integration-guide.md)
- [API reference](https://sungakopay.com/docs.html)

## Licence

Apache License 2.0. See [LICENSE](LICENSE) and [NOTICE](NOTICE).
