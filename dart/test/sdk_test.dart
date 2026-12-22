// Copyright 2026 Sungako Technologies
// SPDX-License-Identifier: Apache-2.0

import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:sungakopay/sungakopay.dart';
import 'package:test/test.dart';

final vectors = jsonDecode(File('../openapi/sdk-conformance.json').readAsStringSync()) as Map<String, dynamic>;

Map<String, dynamic> tx(String status, [String reference = 'INV-1']) =>
    {'id': 'tx_1', 'reference': reference, 'status': status, 'amount': '250.00', 'currencyCode': 'ZMW', 'createdAt': 'x'};

http.Response ok(Object data, [Map<String, dynamic> extra = const {}]) =>
    http.Response(jsonEncode({'success': true, 'code': 'SUCCESS', 'data': data, ...extra}), 200, headers: {'retry-after': '0'});

/// Verifies every signature independently, as the server does.
class FakeApi {
  final requests = <http.Request>[];
  final responses = <Object>[];
  late final client = MockClient((req) async {
    requests.add(req);
    final canon = utf8.encode('${req.method}\n${req.url.path}\n${req.headers['X-Timestamp']}\n${req.headers['X-Nonce']}\n') + req.bodyBytes;
    if (Hmac(sha256, utf8.encode('secret')).convert(canon).toString() != req.headers['X-Signature']) {
      return http.Response('{"code":"AUTHENTICATION_FAILED","message":"bad signature"}', 401);
    }
    final next = responses.isEmpty ? http.Response('{}', 500) : responses.removeAt(0);
    if (next is Exception) throw next;
    return next as http.Response;
  });
}

void main() {
  group('conformance', () {
    test('request signing', () {
      for (final v in (vectors['requestSigning'] as List).cast<Map<String, dynamic>>()) {
        final canon = canonicalRequest(v['method'], v['path'], v['timestamp'], v['nonce'], utf8.encode(v['body']));
        expect(utf8.decode(canon), v['canonicalRequest'], reason: v['name']);
        expect(sign(v['secret'], canon), v['expectedSignature'], reason: v['name']);
      }
    });
    test('terminal request signing', () {
      for (final v in (vectors['terminalSigning'] as List).cast<Map<String, dynamic>>()) {
        final canon = terminalCanonicalRequest(
            v['method'], v['path'], v['timestamp'], v['nonce'], utf8.encode(v['body']), v['terminalId'], v['deviceFingerprint']);
        expect(utf8.decode(canon), v['canonicalRequest'], reason: v['name']);
        expect(sign(v['secret'], canon), v['expectedSignature'], reason: v['name']);
        final headers = terminalSignedHeaders(
          credentials: TerminalCredentials(
              apiKey: 'k', apiSecret: v['secret'], terminalId: v['terminalId'], deviceFingerprint: v['deviceFingerprint']),
          method: v['method'],
          path: v['path'],
          body: utf8.encode(v['body']),
          timestamp: int.parse(v['timestamp']),
          nonce: v['nonce'],
        );
        expect(headers['X-Signature'], v['expectedSignature'], reason: v['name']);
        expect(headers['X-Terminal-Id'], v['terminalId']);
      }
    });
    test('webhook signatures', () {
      for (final v in (vectors['webhookSignature'] as List).cast<Map<String, dynamic>>()) {
        final ts = int.parse('${v['timestamp']}');
        final headers = {'SungakoPay-Timestamp': '$ts', 'SungakoPay-Signature': v['signatureHeader'] as String};
        if (v['valid'] == true) expect(signWebhook(v['secret'], ts, utf8.encode(v['body'])), v['expectedSignature']);
        bool accepted;
        try {
          verifyWebhook(utf8.encode(v['body']), headers, [v['secret']], now: ts);
          accepted = true;
        } on WebhookVerificationException {
          accepted = false;
        }
        expect(accepted, v['valid'], reason: v['name']);
      }
    });
  });

  group('client', () {
    late FakeApi api;
    late SungakoPay c;
    setUp(() {
      api = FakeApi();
      c = SungakoPay(apiKey: 'key', apiSecret: 'secret', baseUrl: 'https://sandbox.example/v1.0.0', httpClient: api.client);
    });

    test('collect signs the exact UTF-8 body', () async {
      api.responses.add(ok(tx('pending')));
      final r = await c.transactions.collect(
          {'amount': '250.00', 'currencyCode': 'ZMW', 'paymentRailId': 3, 'reference': 'INV-1', 'description': 'Malipilo — Chipata ✓'});
      expect(r.status, 'pending');
      expect(api.requests.single.url.toString(), 'https://sandbox.example/v1.0.0/transactions/collection');
      expect(utf8.decode(api.requests.single.bodyBytes), contains('Malipilo — Chipata ✓'));
    });

    test('amount must be a decimal string', () {
      expect(() => c.transactions.collect({'amount': 250.0, 'currencyCode': 'ZMW', 'paymentRailId': 3, 'reference': 'X'}),
          throwsArgumentError);
    });

    test('errors carry code and trace id', () async {
      api.responses.add(http.Response('{"code":"DUPLICATE_TRANSACTION","message":"dup","traceId":"t-1"}', 409));
      await expectLater(c.transactions.collect({'amount': '1.00', 'currencyCode': 'ZMW', 'paymentRailId': 3, 'reference': 'X'}),
          throwsA(isA<SungakoPayException>().having((e) => e.isDuplicate, 'isDuplicate', true).having((e) => e.traceId, 'traceId', 't-1')));
    });

    test('GET retried with a fresh nonce; query not signed', () async {
      api.responses
        ..add(http.Response('{}', 503, headers: {'retry-after': '0'}))
        ..add(ok([
          tx('pending')
        ], {
          'meta': {
            'pagination': {'page': 2}
          }
        }));
      final page = await c.transactions.list(page: 2, limit: 50);
      expect(page.pagination['page'], 2);
      expect(api.requests, hasLength(2));
      expect(api.requests[0].headers['X-Nonce'], isNot(api.requests[1].headers['X-Nonce']));
      expect(api.requests[1].url.query, 'page=2&limit=50');
    });

    test('a payment POST is never retried', () async {
      api.responses.add(const SocketException('reset'));
      await expectLater(
          c.transactions
              .disburse({'amount': '1.00', 'currencyCode': 'ZMW', 'paymentRailId': 3, 'reference': 'X', 'partyIdentifier': '260977123456'}),
          throwsA(isA<SungakoPayTransportException>().having((e) => e.isRetryable, 'isRetryable', true)));
      expect(api.requests, hasLength(1));
    });

    test('findByReference matches like the duplicate check', () async {
      api.responses.add(ok([
        tx('pending')
      ], {
        'meta': {'pagination': {}}
      }));
      expect((await c.transactions.findByReference(' inv-1 '))!.id, 'tx_1');
      api.responses.add(ok([], {
        'meta': {'pagination': {}}
      }));
      expect(await c.transactions.findByReference('NEVER-SENT'), isNull);
      api.responses.add(ok([
        tx('pending')
      ], {
        'meta': {'pagination': {}}
      }));
      expect(await c.transactions.findByReference('INV-1,OTHER'), isNull);
    });

    test('waitForFinal polls until final and is bounded', () async {
      api.responses
        ..add(ok(tx('pending')))
        ..add(http.Response('{}', 503))
        ..add(http.Response('{}', 503))
        ..add(http.Response('{}', 503))
        ..add(ok(tx('successful')));
      expect((await c.transactions.waitForFinal('tx_1', interval: const Duration(milliseconds: 5))).status, 'successful');
      for (var i = 0; i < 50; i++) {
        api.responses.add(ok(tx('processing')));
      }
      await expectLater(
          c.transactions.waitForFinal('tx_1',
              interval: const Duration(milliseconds: 5),
              maxInterval: const Duration(milliseconds: 10),
              timeout: const Duration(milliseconds: 80)),
          throwsA(isA<TransactionNotFinalException>().having((e) => e.lastTransaction!['status'], 'status', 'processing')));
    });

    test('every contract operation is callable', () async {
      for (final e in operations.entries) {
        api.responses.add(ok([]));
        await c.request(e.key, path: {for (final p in e.value.pathParams) p: 'x'}, body: e.value.body == null ? null : {'reference': 'r'});
        expect(api.requests.last.method, e.value.method, reason: e.key);
      }
    });
  });

  test('a key only works against its own environment', () {
    SungakoPay(apiKey: 'an_sbox_x', apiSecret: 's');
    SungakoPay(apiKey: 'an_prod_x', apiSecret: 's', environment: Environment.production);
    SungakoPay(apiKey: 'an_prod_x', apiSecret: 's', baseUrl: 'http://127.0.0.1:9/v1.0.0');
    expect(() => SungakoPay(apiKey: 'an_prod_x', apiSecret: 's'), throwsArgumentError);
    expect(() => SungakoPay(apiKey: 'an_sbox_x', apiSecret: 's', environment: Environment.production), throwsArgumentError);
  });

  group('terminal client', () {
    const creds = TerminalCredentials(apiKey: 'an_sbox_t', apiSecret: 'secret', terminalId: 'term-1', deviceFingerprint: 'fp-1');
    late List<http.Request> seen;
    late SungakoPay c;
    setUp(() {
      seen = [];
      c = SungakoPay.terminal(
        credentials: creds,
        baseUrl: 'https://sandbox.example/v1.0.0',
        httpClient: MockClient((req) async {
          seen.add(req);
          final canon = utf8.encode('${req.method}\n${req.url.path}\n${req.headers['X-Timestamp']}\n${req.headers['X-Nonce']}\n') +
              req.bodyBytes +
              utf8.encode('\n${req.headers['X-Terminal-Id']}\n${req.headers['X-Device-Fingerprint']}');
          if (Hmac(sha256, utf8.encode('secret')).convert(canon).toString() != req.headers['X-Signature']) {
            return http.Response('{"code":"AUTHENTICATION_FAILED","message":"bad"}', 401);
          }
          return ok({'intervalSeconds': 20});
        }),
      );
    });

    test('signs contract operations with the terminal binding', () async {
      await c.request('getTransaction', path: {'id': 'tx_1'});
      expect(seen.single.headers['X-Terminal-Id'], 'term-1');
      expect(seen.single.headers['X-Device-Fingerprint'], 'fp-1');
    });

    test('rawRequest reaches non-contract terminal paths, signed', () async {
      final r = await c.rawRequest('POST', '/terminals/heartbeat');
      expect(r['data'], {'intervalSeconds': 20});
      expect(seen.single.url.path, '/v1.0.0/terminals/heartbeat');
      for (final bad in ['terminals/x', '/../admin', 'https://evil.example/x']) {
        expect(() => c.rawRequest('GET', bad), throwsArgumentError);
      }
    });

    test('a terminal client needs the terminal binding', () {
      expect(
          () => SungakoPay.terminal(
              credentials: const TerminalCredentials(apiKey: 'k', apiSecret: 's', terminalId: '', deviceFingerprint: 'f')),
          throwsArgumentError);
    });

    test('a terminal credential cannot be used against another environment', () {
      expect(
          () => SungakoPay.terminal(
              credentials: const TerminalCredentials(apiKey: 'an_sbox_t', apiSecret: 's', terminalId: 't', deviceFingerprint: 'f'),
              environment: Environment.production),
          throwsArgumentError);
    });
  });
}
