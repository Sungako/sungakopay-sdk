// Copyright 2026 Sungako Technologies
// SPDX-License-Identifier: Apache-2.0

import 'dart:convert';
import 'dart:math';

import 'package:crypto/crypto.dart';

// ── Request signing ──────────────────────────────────────────────────────────

/// `METHOD \n PATH \n TIMESTAMP \n NONCE \n BODY`. PATH includes /v1.0.0 and
/// excludes the query string.
List<int> canonicalRequest(String method, String path, String timestamp, String nonce, List<int> body) =>
    [...utf8.encode('${method.toUpperCase()}\n$path\n$timestamp\n$nonce\n'), ...body];

/// Lowercase hex HMAC-SHA256 of the canonical request.
String sign(String secret, List<int> canonical) => Hmac(sha256, utf8.encode(secret)).convert(canonical).toString();

/// Headers for one request. Never reuse them: the API rejects a reused nonce.
Map<String, String> signedHeaders({
  required String apiKey,
  required String apiSecret,
  required String method,
  required String path,
  required List<int> body,
  int? timestamp,
  String? nonce,
}) {
  final ts = (timestamp ?? DateTime.now().millisecondsSinceEpoch ~/ 1000).toString();
  final n = nonce ?? uuid4();
  return {
    'X-Api-Key': apiKey,
    'X-Timestamp': ts,
    'X-Nonce': n,
    'X-Signature': sign(apiSecret, canonicalRequest(method, path, ts, n, body)),
  };
}

/// Credentials SungakoPay issues to a POS terminal at pairing.
class TerminalCredentials {
  const TerminalCredentials({
    required this.apiKey,
    required this.apiSecret,
    required this.terminalId,
    required this.deviceFingerprint,
  });

  final String apiKey;
  final String apiSecret;
  final String terminalId;
  final String deviceFingerprint;

  @override
  String toString() => 'TerminalCredentials(terminalId: $terminalId)'; // never the secret
}

/// Terminal canonical request: the API-client form followed by
/// `\nTERMINAL_ID\nDEVICE_FINGERPRINT`.
List<int> terminalCanonicalRequest(
        String method, String path, String timestamp, String nonce, List<int> body, String terminalId, String deviceFingerprint) =>
    [...canonicalRequest(method, path, timestamp, nonce, body), ...utf8.encode('\n$terminalId\n$deviceFingerprint')];

/// Headers for one terminal request. Never reuse them.
Map<String, String> terminalSignedHeaders({
  required TerminalCredentials credentials,
  required String method,
  required String path,
  required List<int> body,
  int? timestamp,
  String? nonce,
}) {
  final ts = (timestamp ?? DateTime.now().millisecondsSinceEpoch ~/ 1000).toString();
  final n = nonce ?? uuid4();
  return {
    'X-Api-Key': credentials.apiKey,
    'X-Terminal-Id': credentials.terminalId,
    'X-Device-Fingerprint': credentials.deviceFingerprint,
    'X-Timestamp': ts,
    'X-Nonce': n,
    'X-Signature': sign(
        credentials.apiSecret, terminalCanonicalRequest(method, path, ts, n, body, credentials.terminalId, credentials.deviceFingerprint)),
  };
}

final _random = Random.secure();

String uuid4() {
  final b = List<int>.generate(16, (_) => _random.nextInt(256));
  b[6] = (b[6] & 0x0f) | 0x40;
  b[8] = (b[8] & 0x3f) | 0x80;
  final h = b.map((x) => x.toRadixString(16).padLeft(2, '0')).join();
  return '${h.substring(0, 8)}-${h.substring(8, 12)}-${h.substring(12, 16)}-${h.substring(16, 20)}-${h.substring(20)}';
}

// ── Errors ───────────────────────────────────────────────────────────────────

/// An error response from the API. Handle by [code]; log [traceId].
class SungakoPayException implements Exception {
  SungakoPayException(this.status, this.code, this.message, {this.traceId, this.data});

  final int status;
  final String code;
  final String message;
  final String? traceId;
  final Object? data;

  /// The reference was already used: look up the original payment instead of paying again.
  bool get isDuplicate => code == 'DUPLICATE_TRANSACTION';
  bool get isAuthentication => status == 401;

  /// 5xx, 429 or no response: the outcome of a payment POST is unknown.
  bool get isRetryable => status == 0 || status == 429 || status >= 500;

  @override
  String toString() => 'SungakoPayException($status $code): $message${traceId == null ? '' : ' (trace $traceId)'}';
}

/// No response was received. For a payment POST the outcome is unknown: look
/// the payment up by reference before sending it again.
class SungakoPayTransportException extends SungakoPayException {
  SungakoPayTransportException(String message) : super(0, 'TRANSPORT_ERROR', message);
}

/// The webhook is missing headers, too old, or not signed with your secret. Respond 400.
class WebhookVerificationException implements Exception {
  WebhookVerificationException(this.message);
  final String message;
  @override
  String toString() => 'WebhookVerificationException: $message';
}

/// `waitForFinal` ran out of time. The payment is still in progress, not failed.
class TransactionNotFinalException implements Exception {
  TransactionNotFinalException(this.lastTransaction);
  final Map<String, dynamic>? lastTransaction;
  @override
  String toString() => lastTransaction == null
      ? 'SungakoPay: transaction is not final yet.'
      : 'SungakoPay: transaction ${lastTransaction!['id']} is still ${lastTransaction!['status']}.';
}

// ── Webhooks ─────────────────────────────────────────────────────────────────

const headerEventId = 'SungakoPay-Event-Id';
const headerEvent = 'SungakoPay-Event';
const headerTimestamp = 'SungakoPay-Timestamp';
const headerSignature = 'SungakoPay-Signature';

/// The SungakoPay-Signature value for a payload. Useful for testing your handler.
String signWebhook(String secret, int timestamp, List<int> payload) =>
    'v1=${Hmac(sha256, utf8.encode(secret)).convert([...utf8.encode('$timestamp.'), ...payload])}';

/// Verifies a delivery and returns the decoded event. Pass the raw body bytes
/// exactly as received. During a secret rotation pass both secrets.
///
/// A valid signature proves SungakoPay sent the event, not that it is new:
/// deduplicate by event id and confirm the transaction with
/// `transactions.get` before fulfilling an order.
Map<String, dynamic> verifyWebhook(
  List<int> payload,
  Map<String, String> headers,
  List<String> secrets, {
  int toleranceSeconds = 300,
  int? now,
}) {
  String? header(String name) {
    for (final e in headers.entries) {
      if (e.key.toLowerCase() == name.toLowerCase()) return e.value;
    }
    return null;
  }

  final tsRaw = header(headerTimestamp);
  final signature = header(headerSignature);
  if (tsRaw == null || signature == null) {
    throw WebhookVerificationException('Missing SungakoPay-Timestamp or SungakoPay-Signature header.');
  }
  final ts = int.tryParse(tsRaw);
  if (ts == null || !RegExp(r'^\d+$').hasMatch(tsRaw)) {
    throw WebhookVerificationException('Invalid SungakoPay-Timestamp header.');
  }
  final current = now ?? DateTime.now().millisecondsSinceEpoch ~/ 1000;
  if (toleranceSeconds > 0 && (current - ts).abs() > toleranceSeconds) {
    throw WebhookVerificationException('Webhook timestamp is outside the tolerance.');
  }
  final candidates = signature.split(',').map((s) => s.trim()).toList();
  for (final secret in secrets) {
    if (secret.isEmpty) continue;
    final expected = signWebhook(secret, ts, payload);
    if (candidates.any((c) => _constantTimeEquals(c, expected))) {
      final event = jsonDecode(utf8.decode(payload));
      if (event is! Map<String, dynamic>) throw WebhookVerificationException('Webhook body is not a JSON object.');
      return event;
    }
  }
  throw WebhookVerificationException('Webhook signature does not match.');
}

bool _constantTimeEquals(String a, String b) {
  if (a.length != b.length) return false;
  var diff = 0;
  for (var i = 0; i < a.length; i++) {
    diff |= a.codeUnitAt(i) ^ b.codeUnitAt(i);
  }
  return diff == 0;
}

// ── Environment ──────────────────────────────────────────────────────────────

/// Fails fast when a key is used against another environment's host. The API
/// enforces this too (401). Keys start an_prod_ or an_sbox_.
void checkKeyEnvironment(String apiKey, String host) {
  const hosts = {
    'api.sungakopay.com': 'production',
    'sandbox.sungakopay.com': 'sandbox',
    'api-development.sungakopay.com': 'development',
  };
  final hostEnv = hosts[host.toLowerCase()];
  final keyEnv = apiKey.startsWith('an_prod_')
      ? 'production'
      : apiKey.startsWith('an_sbox_')
          ? 'sandbox'
          : null;
  if (hostEnv == null || keyEnv == null || (keyEnv == 'production') == (hostEnv == 'production')) return;
  throw ArgumentError('SungakoPay: this is a $keyEnv API key, but the client is set to $hostEnv ($host). '
      'A key only works in the environment it was created in.');
}
