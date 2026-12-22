<?php

// Copyright 2026 Sungako Technologies
// SPDX-License-Identifier: Apache-2.0

declare(strict_types=1);

namespace SungakoPay\Laravel\Facades;

use Illuminate\Support\Facades\Facade;

/**
 * @property-read \SungakoPay\Service\Transactions $transactions
 * @property-read \SungakoPay\Service\PaymentRails $paymentRails
 * @property-read \SungakoPay\Service\Reconciliations $reconciliations
 * @property-read \SungakoPay\Service\ReferenceData $reference
 * @method static array request(string $operationId, array $path = [], array $query = [], ?array $body = null)
 * @method static \SungakoPay\Service\Transactions transactions()
 * @method static \SungakoPay\Service\PaymentRails paymentRails()
 *
 * Prefer injecting \SungakoPay\Client in constructors; the facade is for
 * quick scripts: SungakoPay::transactions()->get($id).
 */
final class SungakoPay extends Facade
{
    protected static function getFacadeAccessor(): string
    {
        return \SungakoPay\Client::class;
    }

    /** @param array<int, mixed> $args */
    public static function __callStatic($method, $args)
    {
        $client = static::getFacadeRoot();
        if (in_array($method, ['transactions', 'paymentRails', 'reconciliations', 'reference'], true) && $args === []) {
            return $client->{$method};
        }
        return $client->{$method}(...$args);
    }
}
