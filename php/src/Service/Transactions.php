<?php

// Copyright 2026 Sungako Technologies
// SPDX-License-Identifier: Apache-2.0

declare(strict_types=1);

namespace SungakoPay\Service;

use SungakoPay\Client;
use SungakoPay\Exception\SungakoPayException;
use SungakoPay\Exception\TransactionNotFinalException;

/**
 * @phpstan-import-type TransactionResponse from \SungakoPay\Generated\Operations
 * @phpstan-import-type CollectionRequest from \SungakoPay\Generated\Operations
 * @phpstan-import-type DisburseOrCollectRequest from \SungakoPay\Generated\Operations
 * @phpstan-import-type RefundRequest from \SungakoPay\Generated\Operations
 * @phpstan-import-type RefundSummary from \SungakoPay\Generated\Operations
 * @phpstan-import-type Pagination from \SungakoPay\Generated\Operations
 */
final class Transactions
{
    public function __construct(private readonly Client $client)
    {
    }

    /**
     * Requests a payment from a customer. Usually returns status "pending":
     * wait for a webhook or poll get(). If paymentAction is set, redirect the
     * customer to paymentAction.url (card) or show the bank-transfer
     * instructions. Never retried automatically: after a timeout use
     * findByReference() before sending again with the same reference.
     *
     * @param CollectionRequest $request
     * @return TransactionResponse
     */
    public function collect(array $request): array
    {
        return $this->client->request('createCollection', body: $request)['data'];
    }

    /**
     * Sends money from your merchant balance. Never retried automatically.
     *
     * @param DisburseOrCollectRequest $request
     * @return TransactionResponse
     */
    public function disburse(array $request): array
    {
        return $this->client->request('createDisbursement', body: $request)['data'];
    }

    /**
     * Refunds all (omit amount) or part of a successful collection.
     *
     * @param RefundRequest $request
     * @return TransactionResponse
     */
    public function refund(array $request): array
    {
        return $this->client->request('createRefund', body: $request)['data'];
    }

    /** @return RefundSummary */
    public function refundSummary(string $sourceTransactionId): array
    {
        return $this->client->request('getRefundSummary', path: ['sourceId' => $sourceTransactionId])['data'];
    }

    /**
     * Current, authoritative state of a transaction.
     *
     * @return TransactionResponse
     */
    public function get(string $id): array
    {
        return $this->client->request('getTransaction', path: ['id' => $id])['data'];
    }

    /**
     * @param array{page?: int, limit?: int, sortBy?: string, order?: 'ASC'|'DESC', reference?: string} $query
     * @return array{items: list<TransactionResponse>, pagination: Pagination}
     */
    public function list(array $query = []): array
    {
        $r = $this->client->request('listTransactions', query: $query);
        return ['items' => $r['data'], 'pagination' => $r['meta']['pagination'] ?? []];
    }

    /**
     * The transaction created with $reference, or null if none exists (the
     * payment was not created). Use it after an ambiguous outcome instead of
     * sending a new payment:
     *
     *     try {
     *         $tx = $sungako->transactions->collect($request);
     *     } catch (SungakoPayException $e) {
     *         if (!$e->isRetryable()) throw $e;
     *         // Outcome unknown: the API may have accepted the payment.
     *         $tx = $sungako->transactions->findByReference($request['reference'])
     *             ?? $sungako->transactions->collect($request); // same reference
     *     }
     *
     * References match as SungakoPay's duplicate check does: ignoring letter
     * case and surrounding spaces, within your own account. If the lookup
     * itself fails, retry the lookup; do not resend the payment until a
     * lookup succeeds.
     *
     * @return TransactionResponse|null
     */
    public function findByReference(string $reference): ?array
    {
        if (trim($reference) === '') {
            throw new \InvalidArgumentException('SungakoPay: reference is required.');
        }
        $want = self::normalizeReference($reference);
        foreach ($this->list(['reference' => $reference, 'limit' => 10])['items'] as $tx) {
            if (self::normalizeReference((string) $tx['reference']) === $want) {
                return $tx;
            }
        }
        return null;
    }

    /**
     * Polls get() until the transaction is successful or failed, with
     * exponential backoff and jitter, for at most $timeoutSeconds (default 10
     * minutes). Throws TransactionNotFinalException carrying the last state
     * when time runs out: the payment is still in progress, not failed.
     * Prefer webhooks in production.
     *
     * @return TransactionResponse
     */
    public function waitForFinal(string $id, float $intervalSeconds = 2.0, float $maxIntervalSeconds = 30.0, float $timeoutSeconds = 600.0): array
    {
        $deadline = microtime(true) + $timeoutSeconds;
        $interval = $intervalSeconds;
        $last = null;
        while (true) {
            try {
                $last = $this->get($id);
                if (in_array($last['status'], ['successful', 'failed'], true)) {
                    return $last;
                }
            } catch (SungakoPayException $e) {
                // A rejected request (bad ID, permissions) will not improve by
                // waiting. Network errors, 429 and 5xx are transient.
                if (!$e->isRetryable()) {
                    throw $e;
                }
            }
            $sleep = min($interval * (0.75 + mt_rand() / mt_getrandmax() * 0.25), $deadline - microtime(true));
            if ($sleep <= 0) {
                throw new TransactionNotFinalException($last);
            }
            usleep((int) ($sleep * 1_000_000));
            $interval = min($interval * 2, $maxIntervalSeconds);
        }
    }

    /** The API's uniqueness rule for references: lower(trim(reference)). */
    private static function normalizeReference(string $reference): string
    {
        return strtolower(trim($reference, ' '));
    }
}
