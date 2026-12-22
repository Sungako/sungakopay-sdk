<?php

// Copyright 2026 Sungako Technologies
// SPDX-License-Identifier: Apache-2.0

declare(strict_types=1);

namespace SungakoPay\Service;

use SungakoPay\Client;

/** @phpstan-import-type PaymentRail from \SungakoPay\Generated\Operations */
final class PaymentRails
{
    public function __construct(private readonly Client $client)
    {
    }

    /**
     * Channels your credentials may use. Pass the returned id as paymentRailId.
     *
     * @param 'mobile_money'|'card'|'bank'|'wallet'|null $category
     * @return list<PaymentRail>
     */
    public function list(?string $category = null): array
    {
        return $this->client->request('listPaymentRails', query: ['category' => $category])['data'];
    }

    /** @return PaymentRail */
    public function get(int|string $id): array
    {
        return $this->client->request('getPaymentRail', path: ['id' => $id])['data'];
    }
}
