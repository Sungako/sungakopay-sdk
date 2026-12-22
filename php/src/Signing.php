<?php

// Copyright 2026 Sungako Technologies
// SPDX-License-Identifier: Apache-2.0

declare(strict_types=1);

namespace SungakoPay;

/**
 * HMAC request signing, as the API verifies it:
 *
 *     METHOD \n PATH \n TIMESTAMP \n NONCE \n BODY
 *
 * PATH includes /v1.0.0 and excludes the query string. The signature is the
 * lowercase hex HMAC-SHA256 of that string with the API secret. Every SDK
 * checks itself against openapi/sdk-conformance.json.
 */
final class Signing
{
    public static function canonicalRequest(string $method, string $path, string $timestamp, string $nonce, string $body): string
    {
        return strtoupper($method) . "\n" . $path . "\n" . $timestamp . "\n" . $nonce . "\n" . $body;
    }

    public static function sign(string $secret, string $canonicalRequest): string
    {
        return hash_hmac('sha256', $canonicalRequest, $secret);
    }

    /**
     * Headers for one request. A fresh nonce and timestamp are generated each
     * time: the API rejects a reused nonce, so never reuse these headers.
     *
     * @return array<string, string>
     */
    public static function headers(string $apiKey, string $apiSecret, string $method, string $path, string $body, ?int $timestamp = null, ?string $nonce = null): array
    {
        $timestamp = (string) ($timestamp ?? time());
        $nonce ??= self::uuid4();
        return [
            'X-Api-Key' => $apiKey,
            'X-Timestamp' => $timestamp,
            'X-Nonce' => $nonce,
            'X-Signature' => self::sign($apiSecret, self::canonicalRequest($method, $path, $timestamp, $nonce, $body)),
        ];
    }

    public static function uuid4(): string
    {
        $b = random_bytes(16);
        $b[6] = chr((ord($b[6]) & 0x0f) | 0x40);
        $b[8] = chr((ord($b[8]) & 0x3f) | 0x80);
        return vsprintf('%s%s-%s-%s-%s-%s%s%s', str_split(bin2hex($b), 4));
    }
}
