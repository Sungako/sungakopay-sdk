// Copyright 2026 Sungako Technologies
// SPDX-License-Identifier: Apache-2.0
package com.sungakopay;

import com.fasterxml.jackson.databind.JsonNode;
import com.fasterxml.jackson.databind.ObjectMapper;
import java.nio.charset.StandardCharsets;
import java.security.MessageDigest;
import java.util.List;

/**
 * Webhook verification. A valid signature proves SungakoPay sent the event,
 * not that it is new: deduplicate by event id and confirm the transaction with
 * {@code transactions().get} before fulfilling an order.
 */
public final class Webhooks {
    public static final String HEADER_EVENT_ID = "SungakoPay-Event-Id";
    public static final String HEADER_EVENT = "SungakoPay-Event";
    public static final String HEADER_TIMESTAMP = "SungakoPay-Timestamp";
    public static final String HEADER_SIGNATURE = "SungakoPay-Signature";
    private static final ObjectMapper JSON = new ObjectMapper();

    private Webhooks() {}

    /** The SungakoPay-Signature value for a payload. Useful for testing your handler. */
    public static String sign(String secret, long timestamp, byte[] payload) {
        byte[] prefix = (timestamp + ".").getBytes(StandardCharsets.UTF_8);
        byte[] msg = new byte[prefix.length + payload.length];
        System.arraycopy(prefix, 0, msg, 0, prefix.length);
        System.arraycopy(payload, 0, msg, prefix.length, payload.length);
        return "v1=" + Signing.hmacHex(secret.getBytes(StandardCharsets.UTF_8), msg);
    }

    /** Verifies with a 300-second tolerance. */
    public static JsonNode verify(byte[] payload, String timestampHeader, String signatureHeader, List<String> secrets) {
        return verify(payload, timestampHeader, signatureHeader, secrets, 300, System.currentTimeMillis() / 1000);
    }

    /**
     * Verifies a delivery and returns the decoded event. Pass the raw body exactly
     * as received. During a secret rotation pass both secrets.
     */
    public static JsonNode verify(byte[] payload, String timestampHeader, String signatureHeader, List<String> secrets,
                                  long toleranceSeconds, long now) {
        if (timestampHeader == null || timestampHeader.isEmpty() || signatureHeader == null || signatureHeader.isEmpty()) {
            throw new SungakoPayException.WebhookVerification("Missing SungakoPay-Timestamp or SungakoPay-Signature header.");
        }
        if (!timestampHeader.chars().allMatch(c -> c >= '0' && c <= '9') || timestampHeader.length() > 18) {
            throw new SungakoPayException.WebhookVerification("Invalid SungakoPay-Timestamp header.");
        }
        long ts = Long.parseLong(timestampHeader);
        if (toleranceSeconds > 0 && Math.abs(now - ts) > toleranceSeconds) {
            throw new SungakoPayException.WebhookVerification("Webhook timestamp is outside the tolerance.");
        }
        String[] candidates = signatureHeader.split(",");
        for (String secret : secrets) {
            if (secret == null || secret.isEmpty()) continue;
            byte[] expected = sign(secret, ts, payload).getBytes(StandardCharsets.UTF_8);
            for (String c : candidates) {
                if (MessageDigest.isEqual(expected, c.trim().getBytes(StandardCharsets.UTF_8))) {
                    JsonNode event;
                    try {
                        event = JSON.readTree(payload);
                    } catch (java.io.IOException e) {
                        throw new SungakoPayException.WebhookVerification("Webhook body is not JSON.");
                    }
                    if (event == null || !event.isObject()) {
                        throw new SungakoPayException.WebhookVerification("Webhook body is not a JSON object.");
                    }
                    return event;
                }
            }
        }
        throw new SungakoPayException.WebhookVerification("Webhook signature does not match.");
    }
}
