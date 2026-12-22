// Copyright 2026 Sungako Technologies
// SPDX-License-Identifier: Apache-2.0
package com.sungakopay;

import com.fasterxml.jackson.databind.JsonNode;

/** An error response from the API. Handle by {@link #code()}; log {@link #traceId()}. */
public class SungakoPayException extends RuntimeException {
    private static final long serialVersionUID = 1L;
    private final int status;
    private final String code;
    private final String traceId;
    private final transient JsonNode data;

    public SungakoPayException(int status, String code, String message, String traceId, JsonNode data) {
        super(traceId == null ? message : message + " (trace " + traceId + ")");
        this.status = status;
        this.code = code;
        this.traceId = traceId;
        this.data = data;
    }

    /** HTTP status, 0 when no response was received. */
    public int status() { return status; }
    public String code() { return code; }
    public String traceId() { return traceId; }
    public JsonNode data() { return data; }

    /** The reference was already used: look up the original payment instead of paying again. */
    public boolean isDuplicate() { return "DUPLICATE_TRANSACTION".equals(code); }
    public boolean isAuthentication() { return status == 401; }
    /** 5xx, 429 or no response: the outcome of a payment POST is unknown. */
    public boolean isRetryable() { return status == 0 || status == 429 || status >= 500; }

    /**
     * No response was received. For a payment POST the outcome is unknown:
     * look the payment up by reference before sending it again.
     */
    public static final class Transport extends SungakoPayException {
        private static final long serialVersionUID = 1L;
        public Transport(String message, Throwable cause) {
            super(0, "TRANSPORT_ERROR", message, null, null);
            if (cause != null) initCause(cause);
        }
    }

    /** waitForFinal ran out of time. The payment is still in progress, not failed. */
    public static final class NotFinal extends RuntimeException {
        private static final long serialVersionUID = 1L;
        private final transient com.sungakopay.generated.TransactionResponse lastTransaction;
        public NotFinal(com.sungakopay.generated.TransactionResponse last) {
            super(last == null ? "SungakoPay: transaction is not final yet."
                    : "SungakoPay: transaction " + last.getId() + " is still " + last.getStatus() + ".");
            this.lastTransaction = last;
        }
        public com.sungakopay.generated.TransactionResponse lastTransaction() { return lastTransaction; }
    }

    /** The webhook is missing headers, too old, or not signed with your secret. Respond 400. */
    public static final class WebhookVerification extends RuntimeException {
        private static final long serialVersionUID = 1L;
        public WebhookVerification(String message) { super(message); }
    }
}
