// Copyright 2026 Sungako Technologies
// SPDX-License-Identifier: Apache-2.0

import 'dart:async';
import 'dart:convert';
import 'dart:math';

import 'package:http/http.dart' as http;

import 'core.dart';
import 'generated/contract.dart';
import 'platform_guard.dart' if (dart.library.ui) 'platform_guard_client.dart' if (dart.library.js_interop) 'platform_guard_client.dart';
import 'version.dart';

/// SungakoPay environments.
enum Environment {
  /// Simulated payment rails. No real money moves.
  sandbox('https://sandbox.sungakopay.com/v1.0.0'),

  /// Real money.
  production('https://api.sungakopay.com/v1.0.0');

  const Environment(this.baseUrl);
  final String baseUrl;
}

/// SungakoPay Partner API client for server-side Dart (for example a Dart
/// Frog, Shelf or Serverpod backend). It refuses to run inside a Flutter or
/// web app: an API secret shipped in an app can be extracted and can move
/// money. Flutter apps call your backend; your backend calls SungakoPay.
///
/// It adds no payment rules of its own: amounts, fees, limits, permissions
/// and approvals are decided by the API.
///
/// [SungakoPay.terminal] is the one exception to server-side only: it is for
/// credentials that SungakoPay issues to a POS terminal at pairing, which are
/// bound to one device and verified against its fingerprint on every request.
/// A merchant API key used there is rejected by the API.
class SungakoPay {
  /// A client for a merchant API key. Server-side only.
  factory SungakoPay({
    required String apiKey,
    required String apiSecret,
    Environment environment = Environment.sandbox,
    String? baseUrl,
    int maxRetries = 2,
    Duration timeout = const Duration(seconds: 30),
    String? appInfo,
    http.Client? httpClient,
  }) {
    ensureServerSide();
    return SungakoPay._(apiKey, apiSecret, null, environment, baseUrl, maxRetries, timeout, appInfo, httpClient);
  }

  /// A client for a SungakoPay POS terminal, signed with the terminal binding
  /// (terminal ID and device fingerprint) as the API requires for terminal
  /// credentials. Works in Flutter.
  factory SungakoPay.terminal({
    required TerminalCredentials credentials,
    Environment environment = Environment.sandbox,
    String? baseUrl,
    int maxRetries = 2,
    Duration timeout = const Duration(seconds: 30),
    String? appInfo,
    http.Client? httpClient,
  }) {
    if (credentials.terminalId.isEmpty || credentials.deviceFingerprint.isEmpty) {
      throw ArgumentError('SungakoPay: terminalId and deviceFingerprint are required for a terminal client.');
    }
    return SungakoPay._(
        credentials.apiKey, credentials.apiSecret, credentials, environment, baseUrl, maxRetries, timeout, appInfo, httpClient);
  }

  SungakoPay._(
    String apiKey,
    String apiSecret,
    this._terminal,
    Environment environment,
    String? baseUrl,
    this.maxRetries,
    this.timeout,
    String? appInfo,
    http.Client? httpClient,
  )   : _apiKey = apiKey,
        _apiSecret = apiSecret,
        _http = httpClient ?? http.Client(),
        _base = Uri.parse((baseUrl ?? environment.baseUrl).replaceFirst(RegExp(r'/+$'), '')),
        _userAgent = 'sungakopay-dart/$sdkVersion${appInfo == null ? '' : ' $appInfo'}' {
    if (apiKey.isEmpty || apiSecret.isEmpty) throw ArgumentError('SungakoPay: apiKey and apiSecret are required.');
    checkKeyEnvironment(apiKey, _base.host);
    transactions = Transactions._(this);
    paymentRails = PaymentRails._(this);
    reconciliations = Reconciliations._(this);
  }

  final String _apiKey;
  final String _apiSecret;
  final TerminalCredentials? _terminal;
  final http.Client _http;
  final Uri _base;
  final String _userAgent;
  final int maxRetries;
  final Duration timeout;

  late final Transactions transactions;
  late final PaymentRails paymentRails;
  late final Reconciliations reconciliations;

  /// Calls any operation in the contract by its operationId and returns the
  /// decoded envelope ({success, code, message, traceId, data, meta}).
  Future<Map<String, dynamic>> request(
    String operationId, {
    Map<String, Object> path = const {},
    Map<String, Object?> query = const {},
    Map<String, Object?>? body,
  }) async {
    final op = operations[operationId] ?? (throw ArgumentError('SungakoPay: unknown operation $operationId.'));
    final relative = op.path.replaceAllMapped(RegExp(r'\{(\w+)\}'), (m) {
      final value = path[m[1]];
      if (value == null || '$value'.isEmpty) throw ArgumentError('SungakoPay: $operationId needs path parameter "${m[1]}".');
      return Uri.encodeComponent('$value');
    });
    return _send(op.method, relative, query, body);
  }

  /// Sends a signed request to a path under the API base that is not an
  /// operation in the public contract, for example a terminal's
  /// `/terminals/heartbeat`. Same signing, retry and error rules as [request].
  Future<Map<String, dynamic>> rawRequest(
    String method,
    String path, {
    Map<String, Object?> query = const {},
    Map<String, Object?>? body,
  }) {
    if (!path.startsWith('/') || path.contains('..') || path.contains('://')) {
      throw ArgumentError('SungakoPay: path must be relative to the API base, for example /terminals/heartbeat.');
    }
    return _send(method.toUpperCase(), path, query, body);
  }

  Future<Map<String, dynamic>> _send(String method, String relative, Map<String, Object?> query, Map<String, Object?>? body) async {
    final q = {
      for (final e in query.entries)
        if (e.value != null) e.key: '${e.value}'
    };
    final uri = _base.replace(path: '${_base.path}$relative', queryParameters: q.isEmpty ? null : q);
    final bytes = body == null ? null : _encode(body);
    final retries = method == 'GET' ? maxRetries : 0;

    for (var attempt = 0;; attempt++) {
      // Signed per attempt: the API rejects a reused nonce. The query string
      // is not part of the signature.
      final terminal = _terminal;
      final headers = (terminal == null
          ? signedHeaders(apiKey: _apiKey, apiSecret: _apiSecret, method: method, path: uri.path, body: bytes ?? const [])
          : terminalSignedHeaders(credentials: terminal, method: method, path: uri.path, body: bytes ?? const []))
        ..addAll({'Accept': 'application/json', 'User-Agent': _userAgent});
      if (bytes != null) headers['Content-Type'] = 'application/json';
      final req = http.Request(method, uri)
        ..headers.addAll(headers)
        ..followRedirects = false;
      if (bytes != null) req.bodyBytes = bytes;
      http.Response res;
      try {
        res = await http.Response.fromStream(await _http.send(req).timeout(timeout)).timeout(timeout);
      } on Exception catch (e) {
        if (attempt >= retries) throw SungakoPayTransportException('SungakoPay: request failed: $e');
        await Future<void>.delayed(_backoff(attempt, null));
        continue;
      }
      if (attempt < retries && const [429, 502, 503, 504].contains(res.statusCode)) {
        await Future<void>.delayed(_backoff(attempt, res.headers['retry-after']));
        continue;
      }
      Object? json;
      try {
        json = res.bodyBytes.isEmpty ? null : jsonDecode(utf8.decode(res.bodyBytes));
      } on FormatException {
        json = null;
      }
      if (res.statusCode < 200 || res.statusCode >= 300) {
        final e = json is Map<String, dynamic> ? json : const <String, dynamic>{};
        throw SungakoPayException(res.statusCode, '${e['code'] ?? 'HTTP_${res.statusCode}'}', '${e['message'] ?? 'HTTP ${res.statusCode}'}',
            traceId: e['traceId'] as String?, data: e['data']);
      }
      if (json is! Map<String, dynamic>) {
        throw SungakoPayException(res.statusCode, 'INVALID_RESPONSE', 'SungakoPay: response was not JSON.');
      }
      return json;
    }
  }

  /// Closes the underlying HTTP client.
  void close() => _http.close();

  /// JSON exactly as signed and sent. Amounts must be decimal strings: a
  /// double or int amount is rejected rather than converted, so binary
  /// floating point never touches money.
  static List<int> _encode(Map<String, Object?> body) {
    if (body.containsKey('amount') && body['amount'] is! String) {
      throw ArgumentError('SungakoPay: amount must be a decimal string such as "250.00", not ${body['amount'].runtimeType}.');
    }
    return utf8.encode(jsonEncode(body));
  }

  static final _random = Random();

  static Duration _backoff(int attempt, String? retryAfter) {
    final s = double.tryParse(retryAfter ?? '');
    if (s != null && s >= 0 && s <= 60) return Duration(milliseconds: (s * 1000).round());
    final base = min(500 * pow(2, attempt), 8000).toDouble();
    return Duration(milliseconds: (base / 2 + _random.nextDouble() * base / 2).round());
  }
}

/// Transactions: collect, disburse, refund and look up payments.
class Transactions {
  Transactions._(this._c);
  final SungakoPay _c;

  /// Requests a payment from a customer. Usually returns status "pending":
  /// wait for a webhook or poll [get]. Never retried automatically: after a
  /// timeout use [findByReference] before sending again with the same reference.
  Future<TransactionResponse> collect(Map<String, Object?> request) async =>
      TransactionResponse((await _c.request('createCollection', body: request))['data'] as Map<String, dynamic>);

  /// Sends money from your merchant balance. Never retried automatically.
  Future<TransactionResponse> disburse(Map<String, Object?> request) async =>
      TransactionResponse((await _c.request('createDisbursement', body: request))['data'] as Map<String, dynamic>);

  /// Refunds all (omit amount) or part of a successful collection.
  Future<TransactionResponse> refund(Map<String, Object?> request) async =>
      TransactionResponse((await _c.request('createRefund', body: request))['data'] as Map<String, dynamic>);

  Future<RefundSummary> refundSummary(String sourceTransactionId) async =>
      RefundSummary((await _c.request('getRefundSummary', path: {'sourceId': sourceTransactionId}))['data'] as Map<String, dynamic>);

  /// Current, authoritative state of a transaction.
  Future<TransactionResponse> get(String id) async =>
      TransactionResponse((await _c.request('getTransaction', path: {'id': id}))['data'] as Map<String, dynamic>);

  Future<({List<TransactionResponse> items, Map<String, dynamic> pagination})> list({
    int? page,
    int? limit,
    String? reference,
    String? sortBy,
    String? order,
  }) async {
    final r = await _c
        .request('listTransactions', query: {'page': page, 'limit': limit, 'reference': reference, 'sortBy': sortBy, 'order': order});
    final meta = r['meta'] as Map<String, dynamic>?;
    return (
      items: (r['data'] as List).map((e) => TransactionResponse(e as Map<String, dynamic>)).toList(),
      pagination: (meta?['pagination'] as Map<String, dynamic>?) ?? const {},
    );
  }

  /// The transaction created with [reference], or null if none exists (the
  /// payment was not created). Use it after an ambiguous outcome instead of
  /// sending a new payment. References match as SungakoPay's duplicate check
  /// does: ignoring letter case and surrounding spaces, within your own
  /// account. If the lookup itself fails, retry the lookup, not the payment.
  Future<TransactionResponse?> findByReference(String reference) async {
    if (reference.trim().isEmpty) throw ArgumentError('SungakoPay: reference is required.');
    final want = _normalize(reference);
    for (final tx in (await list(reference: reference, limit: 10)).items) {
      if (_normalize(tx.reference) == want) return tx;
    }
    return null;
  }

  /// Polls [get] until the transaction is successful or failed, with
  /// exponential backoff and jitter, for at most [timeout] (default 10
  /// minutes). Throws [TransactionNotFinalException] carrying the last state
  /// when time runs out: the payment is still in progress, not failed.
  Future<TransactionResponse> waitForFinal(
    String id, {
    Duration interval = const Duration(seconds: 2),
    Duration maxInterval = const Duration(seconds: 30),
    Duration timeout = const Duration(minutes: 10),
  }) async {
    final deadline = DateTime.now().add(timeout);
    var wait = interval;
    TransactionResponse? last;
    final random = Random();
    while (true) {
      try {
        last = await get(id);
        if (last.status == 'successful' || last.status == 'failed') return last;
      } on SungakoPayException catch (e) {
        // A rejected request (bad ID, permissions) will not improve by waiting.
        if (!e.isRetryable) rethrow;
      }
      final remaining = deadline.difference(DateTime.now());
      final jittered = Duration(microseconds: (wait.inMicroseconds * (0.75 + random.nextDouble() * 0.25)).round());
      final pause = jittered < remaining ? jittered : remaining;
      if (pause <= Duration.zero) throw TransactionNotFinalException(last?.json);
      await Future<void>.delayed(pause);
      wait = wait * 2 > maxInterval ? maxInterval : wait * 2;
    }
  }

  static String _normalize(String reference) => reference.replaceAll(RegExp(r'^ +| +$'), '').toLowerCase();
}

class PaymentRails {
  PaymentRails._(this._c);
  final SungakoPay _c;

  /// Channels your credentials may use. Pass the returned id as paymentRailId.
  /// [category]: "mobile_money", "card", "wallet" or "bank".
  Future<List<PaymentRail>> list({String? category}) async =>
      ((await _c.request('listPaymentRails', query: {'category': category}))['data'] as List)
          .map((e) => PaymentRail(e as Map<String, dynamic>))
          .toList();
}

class Reconciliations {
  Reconciliations._(this._c);
  final SungakoPay _c;

  /// Compares up to 5,000 of your records with SungakoPay's. Never changes money.
  Future<Reconciliation> create(Map<String, Object?> request) async =>
      Reconciliation((await _c.request('createReconciliation', body: request))['data'] as Map<String, dynamic>);

  Future<Reconciliation> get(String id) async =>
      Reconciliation((await _c.request('getReconciliation', path: {'id': id}))['data'] as Map<String, dynamic>);
}
