# SungakoPay PHP SDK

Official PHP client for the [SungakoPay](https://sungakopay.com) Partner API,
with a Laravel service provider, facade and webhook middleware.

- PHP 8.1+ with `ext-curl` and `ext-json`. No other runtime dependencies.
- Signs every request (HMAC-SHA256, fresh nonce per attempt).
- Amounts are decimal strings. A float or int amount is rejected, never converted.
- Payment POSTs are never retried. GETs retry on network errors, 429, 502, 503 and 504.
- Server-side only: the API secret can move money.

> **Pre-release (0.x).** The API may change in a minor version until 1.0.

## Install

```bash
composer require sungakopay/sungakopay-php
```

## Plain PHP

```php
use SungakoPay\Client;
use SungakoPay\Exception\SungakoPayException;
use SungakoPay\Exception\TransportException;

$sungako = new Client(
    apiKey: getenv('SUNGAKOPAY_API_KEY'),
    apiSecret: getenv('SUNGAKOPAY_API_SECRET'),
    environment: 'sandbox', // or 'production'
);

$rails = $sungako->paymentRails->list(category: 'mobile_money');

try {
    $tx = $sungako->transactions->collect([
        'amount' => '250.00',              // decimal string, never a float
        'currencyCode' => 'ZMW',
        'paymentRailId' => $rails[0]['id'],
        'partyIdentifier' => '260977123456',
        'reference' => 'ORDER-10042',      // unique; it is the idempotency key
    ]);
} catch (TransportException $e) {
    // No response: the outcome is unknown. Look it up; do not pay again.
    $tx = $sungako->transactions->findByReference('ORDER-10042');
} catch (SungakoPayException $e) {
    if ($e->isDuplicate()) {
        $tx = $sungako->transactions->findByReference('ORDER-10042');
    } else {
        throw $e; // handle by $e->code; log $e->traceId
    }
}
```

`$tx['status']` is usually `pending`. Wait for a webhook, or poll with
`$sungako->transactions->waitForFinal($tx['id'])`, which is bounded (10 minutes
by default) and throws `TransactionNotFinalException` when time runs out: the
payment is still in progress, not failed.

## Laravel

The service provider is auto-discovered. Add to `.env`:

```dotenv
SUNGAKOPAY_API_KEY=...
SUNGAKOPAY_API_SECRET=...
SUNGAKOPAY_ENVIRONMENT=sandbox
SUNGAKOPAY_WEBHOOK_SECRET=whsec_...
```

Optionally publish the config: `php artisan vendor:publish --tag=sungakopay-config`.

```php
use SungakoPay\Laravel\Facades\SungakoPay;

$tx = SungakoPay::transactions()->collect([...]);
// or inject SungakoPay\Client into a controller or job.
```

### Webhooks

Put the route in `routes/api.php` (no session or CSRF middleware) and use the
`sungakopay.webhook` middleware, which verifies the signature on the raw body
and rejects stale timestamps with 400:

```php
Route::post('/webhooks/sungakopay', function (Request $request) {
    $event = $request->attributes->get('sungakopay_event');

    // A valid signature does not mean the event is new: deduplicate by id.
    if (! ProcessedEvent::firstOrCreate(['id' => $event['id']])->wasRecentlyCreated) {
        return response()->noContent();
    }
    if ($event['type'] === 'transaction.succeeded') {
        // Confirm before fulfilling: GET /transactions/{id} is authoritative.
        $tx = SungakoPay::transactions()->get($event['data']['transaction']['id']);
        // ... fulfil the order matching $tx['reference'] if $tx['status'] === 'successful'
    }
    return response()->noContent();
})->middleware('sungakopay.webhook');
```

During a secret rotation set `SUNGAKOPAY_WEBHOOK_SECRET_PREVIOUS` as well.

## Documentation

- [Integration guide](https://sungakopay.com/developers/integration-guide.md)
- [API reference](https://sungakopay.com/docs.html)

## Licence

Apache License 2.0. See [LICENSE](LICENSE) and [NOTICE](NOTICE).
