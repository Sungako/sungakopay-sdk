<?php

// Copyright 2026 Sungako Technologies
// SPDX-License-Identifier: Apache-2.0

declare(strict_types=1);

namespace SungakoPay\Exception;

/**
 * waitForFinal() ran out of time. The payment is still in progress, not
 * failed: keep its ID and rely on the webhook.
 */
final class TransactionNotFinalException extends \RuntimeException
{
    /** @param array<string, mixed>|null $lastTransaction */
    public function __construct(public readonly ?array $lastTransaction)
    {
        parent::__construct($lastTransaction
            ? "SungakoPay: transaction {$lastTransaction['id']} is still {$lastTransaction['status']}."
            : 'SungakoPay: transaction is not final yet.');
    }
}
