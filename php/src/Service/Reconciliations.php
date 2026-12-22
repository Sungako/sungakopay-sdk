<?php

// Copyright 2026 Sungako Technologies
// SPDX-License-Identifier: Apache-2.0

declare(strict_types=1);

namespace SungakoPay\Service;

use SungakoPay\Client;

/**
 * @phpstan-import-type Reconciliation from \SungakoPay\Generated\Operations
 * @phpstan-import-type ReconciliationRequest from \SungakoPay\Generated\Operations
 * @phpstan-import-type ReconciliationReportRequest from \SungakoPay\Generated\Operations
 */
final class Reconciliations
{
    public function __construct(private readonly Client $client)
    {
    }

    /**
     * Compares up to 5,000 of your records with SungakoPay's. Never changes money.
     *
     * @param ReconciliationRequest $request
     * @return Reconciliation
     */
    public function create(array $request): array
    {
        return $this->client->request('createReconciliation', body: $request)['data'];
    }

    /** @return array{items: list<Reconciliation>, pagination: array<string, int>} */
    public function list(int $page = 1, int $limit = 20): array
    {
        $r = $this->client->request('listReconciliations', query: ['page' => $page, 'limit' => $limit]);
        return ['items' => $r['data'], 'pagination' => $r['meta']['pagination'] ?? []];
    }

    /** @return Reconciliation */
    public function get(string $id): array
    {
        return $this->client->request('getReconciliation', path: ['id' => $id])['data'];
    }

    /** @return array{items: list<array<string, mixed>>, pagination: array<string, int>} */
    public function items(string $id, ?string $result = null, int $page = 1, int $limit = 100): array
    {
        $r = $this->client->request('listReconciliationItems', path: ['id' => $id], query: ['result' => $result, 'page' => $page, 'limit' => $limit]);
        return ['items' => $r['data'], 'pagination' => $r['meta']['pagination'] ?? []];
    }

    /**
     * @param ReconciliationReportRequest $request
     * @return Reconciliation
     */
    public function report(string $id, array $request): array
    {
        return $this->client->request('reportReconciliation', path: ['id' => $id], body: $request)['data'];
    }
}
