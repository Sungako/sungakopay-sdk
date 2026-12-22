<?php

// Copyright 2026 Sungako Technologies
// SPDX-License-Identifier: Apache-2.0

declare(strict_types=1);

namespace SungakoPay;

/** Sends one HTTP request. Replace it in tests or to use your own HTTP client. */
interface Transport
{
    /**
     * @param array<string, string> $headers
     * @return array{status: int, headers: array<string, string>, body: string}
     * @throws Exception\TransportException when no response was received
     */
    public function send(string $method, string $url, array $headers, ?string $body, float $timeoutSeconds): array;
}
