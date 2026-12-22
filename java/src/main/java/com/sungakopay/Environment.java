// Copyright 2026 Sungako Technologies
// SPDX-License-Identifier: Apache-2.0
package com.sungakopay;

/** Where requests go. */
public enum Environment {
    /** Simulated payment rails. No real money moves. */
    SANDBOX("https://sandbox.sungakopay.com/v1.0.0"),
    /** Real money. */
    PRODUCTION("https://api.sungakopay.com/v1.0.0");

    private final String baseUrl;

    Environment(String baseUrl) { this.baseUrl = baseUrl; }

    public String baseUrl() { return baseUrl; }
}
