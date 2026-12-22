# SungakoPay Dart SDK (server-side)

Official Dart client for the [SungakoPay](https://sungakopay.com) Partner API,
for Dart backends such as Shelf, Dart Frog or Serverpod.

**Not for Flutter apps.** An API secret shipped in an app can be extracted and
can move money, so this package throws `UnsupportedError` in Flutter and on the
web. Your Flutter app calls your own backend; your backend calls SungakoPay.
See [Flutter and mobile apps](https://sungakopay.com/developers/integration-guide.md#flutter-and-mobile-apps).

- Signs every request (HMAC-SHA256, fresh nonce per attempt).
- Amounts are decimal strings. A `double` or `int` amount is rejected, never converted.
- Payment POSTs are never retried. GETs retry on network errors, 429, 502, 503 and 504.

> **Pre-release (0.x).** The API may change in a minor version until 1.0.

## Install

```bash
dart pub add sungakopay
```

## Collect a payment

```dart
import 'dart:io';
import 'package:sungakopay/sungakopay.dart';

final sungako = SungakoPay(
  apiKey: Platform.environment['SUNGAKOPAY_API_KEY']!,
  apiSecret: Platform.environment['SUNGAKOPAY_API_SECRET']!,
  environment: Environment.sandbox,
);

final rail = (await sungako.paymentRails.list(category: 'mobile_money')).first;
TransactionResponse? tx;
try {
  tx = await sungako.transactions.collect({
    'amount': '250.00', // decimal string, never a double
    'currencyCode': 'ZMW',
    'paymentRailId': rail.id,
    'partyIdentifier': '260977123456',
    'reference': 'ORDER-10042', // unique; it is the idempotency key
  });
} on SungakoPayException catch (e) {
  // isRetryable: no response or 5xx, so the outcome is unknown.
  // isDuplicate: the reference was already used.
  if (!e.isRetryable && !e.isDuplicate) rethrow;
  tx = await sungako.transactions.findByReference('ORDER-10042');
}
```

`waitForFinal(id)` polls with backoff for at most 10 minutes and throws
`TransactionNotFinalException` when time runs out: the payment is still in
progress, not failed.

## SungakoPay POS terminals

`SungakoPay.terminal(credentials: TerminalCredentials(...))` is for the
credentials SungakoPay issues to a POS terminal when it is paired. They are
bound to one device: every request is signed with the terminal ID and device
fingerprint, and the API verifies both. This mode works in Flutter and is what
the SungakoPay POS app uses. A merchant API key used this way is rejected by
the API.

```dart
final sdk = SungakoPay.terminal(
  credentials: TerminalCredentials(apiKey: k, apiSecret: s, terminalId: id, deviceFingerprint: fp),
  environment: Environment.sandbox,
);
await sdk.rawRequest('POST', '/terminals/heartbeat');
```

## Webhooks

```dart
final event = verifyWebhook(rawBodyBytes, headers, [webhookSecret]);
// Throws WebhookVerificationException: respond 400.
// Deduplicate by event['id'] and confirm with transactions.get before fulfilling.
```

## Licence

Apache License 2.0. See [LICENSE](LICENSE) and [NOTICE](NOTICE).
