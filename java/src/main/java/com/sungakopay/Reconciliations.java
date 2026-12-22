// Copyright 2026 Sungako Technologies
// SPDX-License-Identifier: Apache-2.0
package com.sungakopay;

import com.sungakopay.generated.Reconciliation;
import com.sungakopay.generated.ReconciliationItem;
import com.sungakopay.generated.ReconciliationReportRequest;
import com.sungakopay.generated.ReconciliationRequest;
import java.util.LinkedHashMap;
import java.util.Map;

/** Compares your records with SungakoPay's. Never changes money. */
public final class Reconciliations {
    private final SungakoPay c;

    Reconciliations(SungakoPay c) { this.c = c; }

    /** Compares up to 5,000 of your records with SungakoPay's. */
    public Reconciliation create(ReconciliationRequest request) {
        return c.data("createReconciliation", null, null, request, Reconciliation.class);
    }

    public Page<Reconciliation> list(int page, int limit) {
        return c.page("listReconciliations", null, Map.of("page", page, "limit", limit), Reconciliation.class);
    }

    public Reconciliation get(String id) {
        return c.data("getReconciliation", Map.of("id", id), null, null, Reconciliation.class);
    }

    /** result filter (for example "mismatched"), or null for all. */
    public Page<ReconciliationItem> items(String id, String result, int page, int limit) {
        Map<String, Object> q = new LinkedHashMap<>();
        q.put("result", result);
        q.put("page", page);
        q.put("limit", limit);
        return c.page("listReconciliationItems", Map.of("id", id), q, ReconciliationItem.class);
    }

    public Reconciliation report(String id, ReconciliationReportRequest request) {
        return c.data("reportReconciliation", Map.of("id", id), null, request, Reconciliation.class);
    }
}
