<?php

// Copyright 2026 Sungako Technologies
// SPDX-License-Identifier: Apache-2.0

declare(strict_types=1);

namespace SungakoPay;

use SungakoPay\Exception\WebhookVerificationException;

/**
 * Webhook verification.
 *
 * SungakoPay-Signature is v1=hex(HMAC-SHA256(secret, timestamp + "." + raw body)).
 * A valid signature proves SungakoPay sent the event, not that it is new:
 * deduplicate by the event id (a unique constraint) and confirm the
 * transaction with Transactions::get() before fulfilling an order.
 */
final class Webhook
{
    public const HEADER_EVENT_ID = 'SungakoPay-Event-Id';
    public const HEADER_EVENT = 'SungakoPay-Event';
    public const HEADER_TIMESTAMP = 'SungakoPay-Timestamp';
    public const HEADER_SIGNATURE = 'SungakoPay-Signature';
    public const DEFAULT_TOLERANCE_SECONDS = 300;

    /** The SungakoPay-Signature value for a payload. Useful for testing your handler. */
    public static function sign(string $secret, int $timestamp, string $payload): string
    {
        return 'v1=' . hash_hmac('sha256', $timestamp . '.' . $payload, $secret);
    }

    /**
     * Verifies a delivery and returns the decoded event. Pass the raw request
     * body exactly as received (Laravel: $request->getContent()). During a
     * secret rotation pass both secrets.
     *
     * @param array<string, string|list<string>> $headers request headers, any letter case
     * @param string|list<string> $secrets
     * @return array<string, mixed>
     * @throws WebhookVerificationException
     */
    public static function verify(string $payload, array $headers, string|array $secrets, int $toleranceSeconds = self::DEFAULT_TOLERANCE_SECONDS, ?int $now = null): array
    {
        $timestamp = self::header($headers, self::HEADER_TIMESTAMP);
        $signature = self::header($headers, self::HEADER_SIGNATURE);
        if ($timestamp === null || $signature === null) {
            throw new WebhookVerificationException('Missing SungakoPay-Timestamp or SungakoPay-Signature header.');
        }
        if (!preg_match('/^\d+$/', $timestamp)) {
            throw new WebhookVerificationException('Invalid SungakoPay-Timestamp header.');
        }
        $ts = (int) $timestamp;
        if ($toleranceSeconds > 0 && abs(($now ?? time()) - $ts) > $toleranceSeconds) {
            throw new WebhookVerificationException('Webhook timestamp is outside the tolerance.');
        }
        $candidates = array_map('trim', explode(',', $signature));
        foreach ((array) $secrets as $secret) {
            if ($secret === '') {
                continue;
            }
            $expected = self::sign($secret, $ts, $payload);
            foreach ($candidates as $candidate) {
                if (hash_equals($expected, $candidate)) {
                    $event = json_decode($payload, true);
                    if (!is_array($event)) {
                        throw new WebhookVerificationException('Webhook body is not JSON.');
                    }
                    return $event;
                }
            }
        }
        throw new WebhookVerificationException('Webhook signature does not match.');
    }

    /** @param array<string, string|list<string>> $headers */
    private static function header(array $headers, string $name): ?string
    {
        foreach ($headers as $key => $value) {
            if (strcasecmp((string) $key, $name) === 0) {
                $value = is_array($value) ? ($value[0] ?? null) : $value;
                return $value === null ? null : (string) $value;
            }
        }
        return null;
    }
}
