<?php

// Copyright 2026 Sungako Technologies
// SPDX-License-Identifier: Apache-2.0

declare(strict_types=1);

namespace SungakoPay;

use SungakoPay\Exception\SungakoPayException;
use SungakoPay\Exception\TransportException;
use SungakoPay\Generated\Operations;
use SungakoPay\Service\PaymentRails;
use SungakoPay\Service\Reconciliations;
use SungakoPay\Service\ReferenceData;
use SungakoPay\Service\Transactions;

/**
 * SungakoPay Partner API client. Use it only on a server you control: the
 * API secret can move money.
 *
 *     $sungako = new \SungakoPay\Client(
 *         apiKey: getenv('SUNGAKOPAY_API_KEY'),
 *         apiSecret: getenv('SUNGAKOPAY_API_SECRET'),
 *         environment: 'sandbox',
 *     );
 *     $tx = $sungako->transactions->collect([
 *         'amount' => '250.00', 'currencyCode' => 'ZMW', 'paymentRailId' => 3,
 *         'partyIdentifier' => '260977123456', 'reference' => 'INV-12345',
 *     ]);
 *
 * It adds no payment rules of its own: amounts, fees, limits, permissions and
 * approvals are decided by the API.
 */
final class Client
{
    public const ENVIRONMENTS = [
        // Simulated payment rails. No real money moves.
        'sandbox' => 'https://sandbox.sungakopay.com/v1.0.0',
        // Real money.
        'production' => 'https://api.sungakopay.com/v1.0.0',
    ];

    public readonly Transactions $transactions;
    public readonly PaymentRails $paymentRails;
    public readonly Reconciliations $reconciliations;
    public readonly ReferenceData $reference;

    private readonly string $baseUrl;
    private readonly string $basePath;
    private readonly Transport $transport;
    private readonly string $userAgent;

    /**
     * @param string $environment 'sandbox' or 'production'
     * @param string|null $baseUrl overrides $environment, for example a local mock; must include /v1.0.0
     * @param int $maxRetries retries for GET requests on network errors, 429, 502, 503 and 504
     * @param float $timeoutSeconds per-request timeout
     * @param string|null $appInfo appended to the User-Agent, for example "my-shop/1.4"
     */
    public function __construct(
        private readonly string $apiKey,
        private readonly string $apiSecret,
        string $environment = 'sandbox',
        ?string $baseUrl = null,
        private readonly int $maxRetries = 2,
        private readonly float $timeoutSeconds = 30.0,
        ?string $appInfo = null,
        ?Transport $transport = null,
    ) {
        if ($apiKey === '' || $apiSecret === '') {
            throw new \InvalidArgumentException('SungakoPay: apiKey and apiSecret are required.');
        }
        $base = $baseUrl ?? (self::ENVIRONMENTS[$environment] ?? null);
        if ($base === null) {
            throw new \InvalidArgumentException('SungakoPay: environment must be "sandbox" or "production".');
        }
        $this->baseUrl = rtrim($base, '/');
        self::checkKeyEnvironment($apiKey, (string) parse_url($this->baseUrl, PHP_URL_HOST));
        $this->basePath = rtrim((string) parse_url($this->baseUrl, PHP_URL_PATH), '/');
        $this->transport = $transport ?? new CurlTransport();
        $this->userAgent = 'sungakopay-php/' . Version::SDK . ' php/' . PHP_VERSION . ($appInfo ? ' ' . $appInfo : '');
        $this->transactions = new Transactions($this);
        $this->paymentRails = new PaymentRails($this);
        $this->reconciliations = new Reconciliations($this);
        $this->reference = new ReferenceData($this);
    }

    /**
     * Calls any operation in the contract by its operationId and returns the
     * decoded response envelope ({success, code, message, traceId, data, meta}).
     *
     * @param array<string, string|int> $path
     * @param array<string, scalar|null> $query
     * @param array<string, mixed>|null $body
     * @return array<string, mixed>
     */
    public function request(string $operationId, array $path = [], array $query = [], ?array $body = null): array
    {
        $op = Operations::ALL[$operationId] ?? throw new \InvalidArgumentException("SungakoPay: unknown operation {$operationId}.");
        $relative = preg_replace_callback('/\{(\w+)\}/', static function (array $m) use ($path, $operationId): string {
            $value = $path[$m[1]] ?? null;
            if ($value === null || $value === '') {
                throw new \InvalidArgumentException("SungakoPay: {$operationId} needs path parameter \"{$m[1]}\".");
            }
            return rawurlencode((string) $value);
        }, $op['path']);
        $query = array_filter($query, static fn ($v) => $v !== null);
        $url = $this->baseUrl . $relative . ($query ? '?' . http_build_query($query, '', '&', PHP_QUERY_RFC3986) : '');
        $bytes = $body === null ? null : self::encode($body);
        $retries = $op['method'] === 'GET' ? $this->maxRetries : 0;

        for ($attempt = 0; ; $attempt++) {
            // Signed per attempt: the API rejects a reused nonce. The query
            // string is not part of the signature.
            $headers = Signing::headers($this->apiKey, $this->apiSecret, $op['method'], $this->basePath . $relative, $bytes ?? '');
            $headers += ['Accept' => 'application/json', 'User-Agent' => $this->userAgent];
            if ($bytes !== null) {
                $headers['Content-Type'] = 'application/json';
            }
            try {
                $response = $this->transport->send($op['method'], $url, $headers, $bytes, $this->timeoutSeconds);
            } catch (TransportException $e) {
                if ($attempt >= $retries) {
                    throw $e;
                }
                usleep(self::backoffMicros($attempt, null));
                continue;
            }
            if ($attempt < $retries && in_array($response['status'], [429, 502, 503, 504], true)) {
                usleep(self::backoffMicros($attempt, $response['headers']['retry-after'] ?? null));
                continue;
            }
            $json = $response['body'] === '' ? null : json_decode($response['body'], true);
            if ($response['status'] < 200 || $response['status'] >= 300) {
                $e = is_array($json) ? $json : [];
                throw new SungakoPayException(
                    $response['status'],
                    (string) ($e['code'] ?? 'HTTP_' . $response['status']),
                    (string) ($e['message'] ?? 'HTTP ' . $response['status']),
                    isset($e['traceId']) ? (string) $e['traceId'] : null,
                    $e['data'] ?? null,
                );
            }
            if (!is_array($json)) {
                throw new SungakoPayException($response['status'], 'INVALID_RESPONSE', 'SungakoPay: response was not JSON.');
            }
            return $json;
        }
    }

    /**
     * JSON exactly as signed and sent. Amounts must be decimal strings
     * ("250.00"): a float or integer amount is rejected rather than converted,
     * so binary floating point never touches money.
     *
     * @param array<string, mixed> $body
     */
    private static function encode(array $body): string
    {
        foreach (['amount', 'transactionLimitMajor'] as $field) {
            if (array_key_exists($field, $body) && !is_string($body[$field])) {
                throw new \InvalidArgumentException("SungakoPay: {$field} must be a decimal string such as \"250.00\", not a number.");
            }
        }
        return json_encode($body, JSON_UNESCAPED_SLASHES | JSON_UNESCAPED_UNICODE | JSON_THROW_ON_ERROR);
    }

    private static function backoffMicros(int $attempt, ?string $retryAfter): int
    {
        if ($retryAfter !== null && is_numeric($retryAfter) && (float) $retryAfter >= 0 && (float) $retryAfter <= 60) {
            return (int) ((float) $retryAfter * 1_000_000);
        }
        $base = min(500 * 2 ** $attempt, 8000);
        return (int) (($base / 2 + random_int(0, (int) ($base / 2))) * 1000);
    }

    /**
     * Fails fast when a key is used against another environment's host. The
     * API enforces this too (401). Keys start an_prod_ or an_sbox_.
     */
    private static function checkKeyEnvironment(string $apiKey, string $host): void
    {
        $hostEnv = [
            'api.sungakopay.com' => 'production',
            'sandbox.sungakopay.com' => 'sandbox',
            'api-development.sungakopay.com' => 'development',
        ][strtolower($host)] ?? null;
        $keyEnv = str_starts_with($apiKey, 'an_prod_') ? 'production' : (str_starts_with($apiKey, 'an_sbox_') ? 'sandbox' : null);
        if ($hostEnv === null || $keyEnv === null || (($keyEnv === 'production') === ($hostEnv === 'production'))) {
            return;
        }
        throw new \InvalidArgumentException(sprintf(
            'SungakoPay: this is a %s API key, but the client is set to %s (%s). A key only works in the environment it was created in.',
            $keyEnv, $hostEnv, $host,
        ));
    }
}
