# SungakoPay Go SDK

> **Pre-release (0.x).** The API may change in a minor version until 1.0.

```bash
go get github.com/Sungako/sungakopay-sdk/go
```

Requires Go 1.22+. Use it on your server only: the API secret can move money.

```go
client, err := sungakopay.NewClient(sungakopay.Config{
	APIKey:      os.Getenv("SUNGAKOPAY_API_KEY"),
	APISecret:   os.Getenv("SUNGAKOPAY_API_SECRET"),
	Environment: sungakopay.Sandbox, // or sungakopay.Production
})

tx, err := client.Transactions.Collect(ctx, sungakopay.CollectionRequest{
	Amount:          "250.00", // decimal string in kwacha, never minor units
	CurrencyCode:    "ZMW",
	PaymentRailId:   3,        // from client.PaymentRails.List
	PartyIdentifier: sungakopay.String("260977123456"),
	Reference:       "ORDER-10042", // unique; reuse it when retrying
})
switch {
case sungakopay.IsDuplicate(err):
	// this reference was already accepted: use the original payment
	tx, err = client.Transactions.FindByReference(ctx, "ORDER-10042")
case err != nil:
	var apiErr *sungakopay.Error
	if errors.As(err, &apiErr) { log.Printf("%s (trace %s)", apiErr.Code, apiErr.TraceID) }
}
// tx.Status is usually "pending". Wait for the webhook, or:
final, err := client.Transactions.WaitForFinal(ctx, tx.Id, sungakopay.WaitOptions{})
```

## Ambiguous outcomes

If `Collect` or `Disburse` times out or the connection drops, you do not know
whether SungakoPay accepted the payment. Do not create another one.

1. Keep the same `Reference`. It is your idempotency key: SungakoPay accepts
   each reference once per account and answers a repeat with
   `DUPLICATE_TRANSACTION`.
2. Look the payment up: `client.Transactions.FindByReference(ctx, ref)`.
3. If it returns `sungakopay.ErrTransactionNotFound`, the request never
   arrived. Submit it again with the same reference.
4. Otherwise follow that transaction to a final state with a webhook or
   `WaitForFinal`, and reconcile from it.

`WaitForFinal` polls with exponential backoff and jitter (2 s, doubling to at
most 30 s) for at most 10 minutes by default, and stops when `ctx` is
cancelled. If time runs out it returns the last state it saw with
`sungakopay.ErrNotFinal`: the payment is still in progress, so keep its ID and
rely on the webhook. It stops at once on a 4xx error other than 429.

## Webhooks

```go
import "github.com/Sungako/sungakopay-sdk/go/webhook"

http.HandleFunc("/webhooks/sungakopay", func(w http.ResponseWriter, r *http.Request) {
	payload, _ := io.ReadAll(io.LimitReader(r.Body, 1<<20))
	event, err := webhook.ConstructEvent(payload, r.Header, os.Getenv("SUNGAKOPAY_WEBHOOK_SECRET"))
	if err != nil {
		http.Error(w, "invalid signature", http.StatusBadRequest)
		return
	}
	// A valid signature proves SungakoPay sent it, not that it is new.
	// Deduplicate by event.ID, confirm with client.Transactions.Get, then fulfil.
	w.WriteHeader(http.StatusNoContent)
})
```

## Behaviour

- Every request is signed with a fresh nonce and timestamp.
- GET requests are retried (2 times by default) on network errors, 429, 502,
  503 and 504. Payment POSTs are never retried automatically.
- `client.API` is the generated low-level client for anything not wrapped.
- Types are aliases of the generated `api` package, which is regenerated from
  the OpenAPI contract.

See `examples/collect` and the [integration guide](https://sungakopay.com/developers/integration-guide.md).

## Licence

Apache License 2.0. See [LICENSE](LICENSE) and [NOTICE](NOTICE).
