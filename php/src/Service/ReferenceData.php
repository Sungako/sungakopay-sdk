<?php

// Copyright 2026 Sungako Technologies
// SPDX-License-Identifier: Apache-2.0

declare(strict_types=1);

namespace SungakoPay\Service;

use SungakoPay\Client;

/** Countries, currencies, statuses and transaction types. */
final class ReferenceData
{
    public function __construct(private readonly Client $client)
    {
    }

    /** @return list<array<string, mixed>> */
    public function countries(): array
    {
        return $this->client->request('listCountries')['data'];
    }

    /** @return array<string, mixed> */
    public function currency(string $code): array
    {
        return $this->client->request('getCurrency', path: ['id' => $code])['data'];
    }

    /** @return list<string> */
    public function currencyCodes(): array
    {
        return $this->client->request('listCurrencyCodes')['data'];
    }

    /** @return list<array<string, mixed>> */
    public function statuses(): array
    {
        return $this->client->request('listStatuses')['data'];
    }

    /** @return list<array<string, mixed>> */
    public function transactionTypes(): array
    {
        return $this->client->request('listTransactionTypes')['data'];
    }
}
