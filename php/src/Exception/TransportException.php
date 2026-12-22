<?php

// Copyright 2026 Sungako Technologies
// SPDX-License-Identifier: Apache-2.0

declare(strict_types=1);

namespace SungakoPay\Exception;

/**
 * No response was received (DNS, TLS, timeout, connection reset). For a
 * payment POST the outcome is unknown: look the payment up by reference
 * before sending it again.
 */
final class TransportException extends SungakoPayException
{
    public function __construct(string $message)
    {
        parent::__construct(0, 'TRANSPORT_ERROR', $message);
    }
}
