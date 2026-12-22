// Copyright 2026 Sungako Technologies
// SPDX-License-Identifier: Apache-2.0
package com.sungakopay;

import com.sungakopay.generated.PaymentRail;
import java.util.Collections;
import java.util.List;
import java.util.Map;

/** Payment channels your credentials may use. */
public final class PaymentRails {
    private final SungakoPay c;

    PaymentRails(SungakoPay c) { this.c = c; }

    /** category: "mobile_money", "card", "wallet", "bank", or null for all. Pass the id as paymentRailId. */
    public List<PaymentRail> list(String category) {
        Map<String, ?> q = category == null ? Collections.emptyMap() : Map.of("category", category);
        List<PaymentRail> rails = c.dataList("listPaymentRails", null, q, PaymentRail.class);
        return rails == null ? List.of() : rails;
    }

    public PaymentRail get(long railId) {
        return c.data("getPaymentRail", Map.of("id", railId), null, null, PaymentRail.class);
    }
}
