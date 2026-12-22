<?php

// Copyright 2026 Sungako Technologies
// SPDX-License-Identifier: Apache-2.0

declare(strict_types=1);

namespace SungakoPay\Tests;

use PHPUnit\Framework\TestCase;
use SungakoPay\Client;
use SungakoPay\Exception\SungakoPayException;
use SungakoPay\Exception\TransactionNotFinalException;
use SungakoPay\Exception\TransportException;
use SungakoPay\Generated\Operations;
use SungakoPay\Signing;
use SungakoPay\Transport;
use SungakoPay\Webhook;

/** A fake API that verifies every signature independently, as the server does. */
final class FakeApi implements Transport
{
    /** @var list<array{method: string, url: string, headers: array<string, string>, body: ?string}> */
    public array $requests = [];
    /** @var list<array{status: int, body: string}|\Throwable> */
    public array $responses = [];

    public function send(string $method, string $url, array $headers, ?string $body, float $timeoutSeconds): array
    {
        $this->requests[] = compact('method', 'url', 'headers', 'body');
        $path = (string) parse_url($url, PHP_URL_PATH);
        $canonical = Signing::canonicalRequest($method, $path, $headers['X-Timestamp'], $headers['X-Nonce'], $body ?? '');
        if (!hash_equals(hash_hmac('sha256', $canonical, 'secret'), $headers['X-Signature'])) {
            return ['status' => 401, 'headers' => [], 'body' => '{"code":"AUTHENTICATION_FAILED","message":"bad signature"}'];
        }
        $next = array_shift($this->responses) ?? ['status' => 500, 'body' => '{}'];
        if ($next instanceof \Throwable) {
            throw $next;
        }
        return ['status' => $next['status'], 'headers' => ['retry-after' => '0'], 'body' => $next['body']];
    }
}

final class ClientTest extends TestCase
{
    private FakeApi $api;
    private Client $client;

    protected function setUp(): void
    {
        $this->api = new FakeApi();
        $this->client = new Client('key', 'secret', baseUrl: 'https://sandbox.example/v1.0.0', transport: $this->api);
    }

    private static function tx(string $status, string $reference = 'INV-1'): array
    {
        return ['id' => 'tx_1', 'reference' => $reference, 'status' => $status, 'amount' => '250.00', 'currencyCode' => 'ZMW'];
    }

    private static function ok(mixed $data, array $extra = []): array
    {
        return ['status' => 200, 'body' => json_encode(['success' => true, 'code' => 'SUCCESS', 'data' => $data] + $extra)];
    }

    public function testCollectSignsTheExactBodyAndUnwrapsTheEnvelope(): void
    {
        $this->api->responses[] = self::ok(self::tx('pending'));
        $tx = $this->client->transactions->collect([
            'amount' => '250.00', 'currencyCode' => 'ZMW', 'paymentRailId' => 3,
            'partyIdentifier' => '260977123456', 'reference' => 'INV-1', 'description' => 'Malipilo — Chipata ✓',
        ]);
        self::assertSame('pending', $tx['status']);
        $r = $this->api->requests[0];
        self::assertSame('POST', $r['method']);
        self::assertSame('https://sandbox.example/v1.0.0/transactions/collection', $r['url']);
        self::assertStringContainsString('Malipilo — Chipata ✓', (string) $r['body'], 'UTF-8 is sent unescaped, as signed');
        self::assertMatchesRegularExpression('/^[0-9a-f-]{36}$/', $r['headers']['X-Nonce']);
    }

    public function testAmountMustBeADecimalString(): void
    {
        $this->expectException(\InvalidArgumentException::class);
        $this->client->transactions->collect(['amount' => 250.0, 'currencyCode' => 'ZMW', 'paymentRailId' => 3, 'reference' => 'X']);
    }

    public function testErrorsCarryCodeAndTraceId(): void
    {
        $this->api->responses[] = ['status' => 409, 'body' => '{"success":false,"code":"DUPLICATE_TRANSACTION","message":"duplicate","traceId":"trace-1"}'];
        try {
            $this->client->transactions->collect(['amount' => '1.00', 'currencyCode' => 'ZMW', 'paymentRailId' => 3, 'reference' => 'X']);
            self::fail('expected an exception');
        } catch (SungakoPayException $e) {
            self::assertSame(409, $e->status);
            self::assertTrue($e->isDuplicate());
            self::assertSame('trace-1', $e->traceId);
            self::assertFalse($e->isRetryable());
        }
    }

    public function testGetIsRetriedWithAFreshNonceAndTheQueryIsNotSigned(): void
    {
        $this->api->responses[] = ['status' => 503, 'body' => '{}'];
        $this->api->responses[] = self::ok([self::tx('pending')], ['meta' => ['pagination' => ['page' => 2]]]);
        $page = $this->client->transactions->list(['page' => 2, 'limit' => 50]);
        self::assertSame(2, $page['pagination']['page']);
        self::assertCount(2, $this->api->requests);
        self::assertNotSame($this->api->requests[0]['headers']['X-Nonce'], $this->api->requests[1]['headers']['X-Nonce']);
        self::assertStringEndsWith('/transactions?page=2&limit=50', $this->api->requests[1]['url']);
    }

    public function testAPaymentPostIsNeverRetried(): void
    {
        $this->api->responses[] = new TransportException('connection reset');
        try {
            $this->client->transactions->disburse(['amount' => '1.00', 'currencyCode' => 'ZMW', 'paymentRailId' => 3, 'reference' => 'X', 'partyIdentifier' => '260977123456']);
            self::fail('expected an exception');
        } catch (TransportException $e) {
            self::assertTrue($e->isRetryable(), 'outcome unknown');
        }
        self::assertCount(1, $this->api->requests);
    }

    public function testFindByReferenceMatchesLikeTheDuplicateCheck(): void
    {
        $this->api->responses[] = self::ok([self::tx('pending', 'INV-1')], ['meta' => ['pagination' => []]]);
        self::assertSame('tx_1', $this->client->transactions->findByReference(' inv-1 ')['id']);
        $this->api->responses[] = self::ok([], ['meta' => ['pagination' => []]]);
        self::assertNull($this->client->transactions->findByReference('NEVER-SENT'));
        $this->api->responses[] = self::ok([self::tx('pending', 'INV-1')], ['meta' => ['pagination' => []]]);
        self::assertNull($this->client->transactions->findByReference('INV-1,OTHER'), 'only an exact match counts');
    }

    public function testWaitForFinalPollsUntilFinal(): void
    {
        $this->api->responses[] = self::ok(self::tx('pending'));
        $this->api->responses[] = ['status' => 503, 'body' => '{}'];
        $this->api->responses[] = ['status' => 503, 'body' => '{}'];
        $this->api->responses[] = ['status' => 503, 'body' => '{}'];
        $this->api->responses[] = self::ok(self::tx('successful'));
        $tx = $this->client->transactions->waitForFinal('tx_1', intervalSeconds: 0.01, timeoutSeconds: 5);
        self::assertSame('successful', $tx['status']);
    }

    public function testWaitForFinalIsBoundedAndReportsTheLastState(): void
    {
        for ($i = 0; $i < 50; $i++) {
            $this->api->responses[] = self::ok(self::tx('processing'));
        }
        try {
            $this->client->transactions->waitForFinal('tx_1', intervalSeconds: 0.01, maxIntervalSeconds: 0.02, timeoutSeconds: 0.1);
            self::fail('expected TransactionNotFinalException');
        } catch (TransactionNotFinalException $e) {
            self::assertSame('processing', $e->lastTransaction['status']);
        }
    }

    public function testWaitForFinalStopsOnAClientError(): void
    {
        $this->api->responses[] = ['status' => 404, 'body' => '{"code":"NOT_FOUND","message":"no"}'];
        $this->expectException(SungakoPayException::class);
        $this->client->transactions->waitForFinal('missing', intervalSeconds: 0.01, timeoutSeconds: 5);
    }

    public function testEveryContractOperationIsCallable(): void
    {
        foreach (Operations::ALL as $id => $op) {
            $path = array_fill_keys($op['pathParams'], 'x');
            $this->api->responses[] = self::ok([]);
            $this->client->request($id, $path, body: $op['body'] ? ['reference' => 'r'] : null);
            self::assertSame($op['method'], end($this->api->requests)['method'], $id);
        }
    }

    public function testWebhookRoundTripAndTolerance(): void
    {
        $body = '{"id":"evt_1","type":"webhook.test","test":true}';
        $headers = ['sungakopay-timestamp' => '1000', 'sungakopay-signature' => Webhook::sign('whsec', 1000, $body)];
        self::assertSame('evt_1', Webhook::verify($body, $headers, ['old', 'whsec'], now: 1000)['id']);
        $this->expectException(\SungakoPay\Exception\WebhookVerificationException::class);
        Webhook::verify($body, $headers, 'whsec', now: 1000 + 301);
    }

    public function testKeyMustMatchEnvironment(): void
    {
        new Client('an_sbox_x', 's', 'sandbox');
        new Client('an_prod_x', 's', 'production');
        new Client('an_prod_x', 's', 'sandbox', 'http://127.0.0.1:9/v1.0.0');
        foreach ([['an_prod_x', 'sandbox'], ['an_sbox_x', 'production']] as [$key, $env]) {
            try {
                new Client($key, 's', $env);
                self::fail("$key accepted for $env");
            } catch (\InvalidArgumentException $e) {
                self::assertStringContainsString('only works in the environment it was created in', $e->getMessage());
            }
        }
    }
}
