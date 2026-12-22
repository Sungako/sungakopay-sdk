// Copyright 2026 Sungako Technologies
// SPDX-License-Identifier: Apache-2.0
package com.sungakopay;

import com.sungakopay.generated.Pagination;
import java.util.List;

/** One page of a list. */
public final class Page<T> {
    private final List<T> items;
    private final Pagination pagination;

    public Page(List<T> items, Pagination pagination) {
        this.items = items;
        this.pagination = pagination;
    }

    public List<T> items() { return items; }
    public Pagination pagination() { return pagination; }
}
