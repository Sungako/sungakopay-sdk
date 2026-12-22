<?php

// Copyright 2026 Sungako Technologies
// SPDX-License-Identifier: Apache-2.0

declare(strict_types=1);

namespace SungakoPay\Exception;

/**
 * An error response from the API. Handle errors by $errorCode, and log
 * $traceId when contacting SungakoPay.
 */
class SungakoPayException extends \RuntimeException
{
    public function __construct(
        public readonly int $status,
        public readonly string $errorCode,
        string $message,
        public readonly ?string $traceId = null,
        public readonly mixed $data = null,
    ) {
        parent::__construct($message . ($traceId ? " (trace {$traceId})" : ''), $status);
    }

    /** The reference was already used: look up the original payment instead of paying again. */
    public function isDuplicate(): bool
    {
        return $this->errorCode === 'DUPLICATE_TRANSACTION';
    }

    public function isAuthentication(): bool
    {
        return $this->status === 401;
    }

    /** 5xx, 429 or no response: the outcome of a payment POST is unknown. */
    public function isRetryable(): bool
    {
        return $this->status === 0 || $this->status === 429 || $this->status >= 500;
    }
}
