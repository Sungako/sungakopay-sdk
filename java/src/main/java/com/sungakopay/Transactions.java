// Copyright 2026 Sungako Technologies
// SPDX-License-Identifier: Apache-2.0
package com.sungakopay;

import com.sungakopay.generated.CollectionRequest;
import com.sungakopay.generated.DisburseOrCollectRequest;
import com.sungakopay.generated.RefundRequest;
import com.sungakopay.generated.RefundSummary;
import com.sungakopay.generated.TransactionResponse;
import java.time.Duration;
import java.time.Instant;
import java.util.LinkedHashMap;
import java.util.Locale;
import java.util.Map;
import java.util.Optional;
import java.util.concurrent.ThreadLocalRandom;

/** Collections, disbursements, refunds and lookups. */
public final class Transactions {
    private final SungakoPay c;

    Transactions(SungakoPay c) { this.c = c; }

    /**
     * Requests a payment from a customer. Usually returns status "pending":
     * wait for a webhook or poll {@link #get}. Never retried automatically:
     * after a timeout use {@link #findByReference} before sending again with
     * the same reference.
     */
    public TransactionResponse collect(CollectionRequest request) {
        return c.data("createCollection", null, null, request, TransactionResponse.class);
    }

    /** Sends money from your merchant balance. Never retried automatically. */
    public TransactionResponse disburse(DisburseOrCollectRequest request) {
        return c.data("createDisbursement", null, null, request, TransactionResponse.class);
    }

    /** Refunds all (omit amount) or part of a successful collection. */
    public TransactionResponse refund(RefundRequest request) {
        return c.data("createRefund", null, null, request, TransactionResponse.class);
    }

    public RefundSummary refundSummary(String sourceTransactionId) {
        return c.data("getRefundSummary", Map.of("sourceId", sourceTransactionId), null, null, RefundSummary.class);
    }

    /** Current, authoritative state of a transaction. */
    public TransactionResponse get(String transactionId) {
        return c.data("getTransaction", Map.of("id", transactionId), null, null, TransactionResponse.class);
    }

    /** Query: page, limit, sortBy, order, reference. Null values are not sent. */
    public Page<TransactionResponse> list(Map<String, ?> query) {
        return c.page("listTransactions", null, query, TransactionResponse.class);
    }

    private static String normalize(String reference) {
        return reference.replaceAll("^ +| +$", "").toLowerCase(Locale.ROOT);
    }

    /**
     * The transaction created with {@code reference}, or empty if none exists
     * (the payment was not created). Use it after an ambiguous outcome instead
     * of sending a new payment. If the lookup itself fails, retry the lookup;
     * do not resend the payment until a lookup succeeds.
     */
    public Optional<TransactionResponse> findByReference(String reference) {
        if (reference == null || reference.trim().isEmpty()) {
            throw new IllegalArgumentException("SungakoPay: reference is required.");
        }
        String want = normalize(reference);
        Map<String, Object> q = new LinkedHashMap<>();
        q.put("reference", reference);
        q.put("limit", 10);
        return list(q).items().stream()
                .filter(t -> t.getReference() != null && normalize(t.getReference()).equals(want))
                .findFirst();
    }

    /** {@link #waitForFinal(String, Duration)} with a 10-minute limit. */
    public TransactionResponse waitForFinal(String transactionId) {
        return waitForFinal(transactionId, Duration.ofMinutes(10));
    }

    /**
     * Polls {@link #get} until the transaction is successful or failed, with
     * exponential backoff and jitter. Throws {@link SungakoPayException.NotFinal}
     * carrying the last state when time runs out: the payment is still in
     * progress, not failed. Prefer webhooks in production.
     */
    public TransactionResponse waitForFinal(String transactionId, Duration timeout) {
        Instant deadline = Instant.now().plus(timeout);
        long interval = 2000;
        TransactionResponse last = null;
        while (true) {
            try {
                last = get(transactionId);
                if ("successful".equals(last.getStatus()) || "failed".equals(last.getStatus())) return last;
            } catch (SungakoPayException e) {
                // A rejected request (bad ID, permissions) will not improve by waiting.
                if (!e.isRetryable()) throw e;
            }
            long remaining = Duration.between(Instant.now(), deadline).toMillis();
            long pause = Math.min((long) (interval * (0.75 + ThreadLocalRandom.current().nextDouble() * 0.25)), remaining);
            if (pause <= 0) throw new SungakoPayException.NotFinal(last);
            SungakoPay.sleep(Duration.ofMillis(pause));
            interval = Math.min(interval * 2, 30000);
        }
    }
}
