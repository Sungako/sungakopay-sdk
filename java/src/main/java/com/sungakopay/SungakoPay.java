// Copyright 2026 Sungako Technologies
// SPDX-License-Identifier: Apache-2.0
package com.sungakopay;

import com.fasterxml.jackson.databind.DeserializationFeature;
import com.fasterxml.jackson.databind.JavaType;
import com.fasterxml.jackson.databind.JsonNode;
import com.fasterxml.jackson.databind.ObjectMapper;
import com.fasterxml.jackson.databind.node.JsonNodeFactory;
import com.fasterxml.jackson.databind.node.ObjectNode;
import com.sungakopay.generated.Operations;
import com.sungakopay.generated.Pagination;
import java.net.URI;
import java.net.URLEncoder;
import java.nio.charset.StandardCharsets;
import java.time.Duration;
import java.util.ArrayList;
import java.util.Collections;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Map;
import java.util.Objects;
import java.util.concurrent.ThreadLocalRandom;
import java.util.regex.Matcher;
import java.util.regex.Pattern;

/**
 * SungakoPay Partner API client. Use it only on a server you control: the API
 * secret can move money. Thread-safe; create one and share it.
 *
 * <pre>{@code
 * SungakoPay sungako = SungakoPay.builder()
 *     .apiKey(System.getenv("SUNGAKOPAY_API_KEY"))
 *     .apiSecret(System.getenv("SUNGAKOPAY_API_SECRET"))
 *     .environment(Environment.SANDBOX)
 *     .build();
 * TransactionResponse tx = sungako.transactions().collect(new CollectionRequest()
 *     .amount("250.00").currencyCode("ZMW").paymentRailId(3L)
 *     .partyIdentifier("260977123456").reference("INV-12345"));
 * }</pre>
 *
 * The SDK adds no payment rules of its own: amounts, fees, limits, permissions
 * and approvals are decided by the API.
 */
public final class SungakoPay {
    public static final String SDK_VERSION = "0.2.0";
    static final ObjectMapper JSON = new ObjectMapper()
            .configure(DeserializationFeature.FAIL_ON_UNKNOWN_PROPERTIES, false)
            .configure(DeserializationFeature.USE_BIG_DECIMAL_FOR_FLOATS, true);
    private static final Pattern PATH_PARAM = Pattern.compile("\\{(\\w+)\\}");

    private final String apiKey;
    private final String apiSecret;
    private final String base;
    private final String basePath;
    private final int maxRetries;
    private final Duration timeout;
    private final String userAgent;
    private final Transport transport;
    private final Transactions transactions;
    private final PaymentRails paymentRails;
    private final Reconciliations reconciliations;

    private SungakoPay(Builder b) {
        if (b.apiKey == null || b.apiKey.isEmpty() || b.apiSecret == null || b.apiSecret.isEmpty()) {
            throw new IllegalArgumentException("SungakoPay: apiKey and apiSecret are required.");
        }
        this.apiKey = b.apiKey;
        this.apiSecret = b.apiSecret;
        String url = b.baseUrl != null ? b.baseUrl : b.environment.baseUrl();
        this.base = url.replaceAll("/+$", "");
        URI uri = URI.create(this.base);
        Signing.checkKeyEnvironment(apiKey, uri.getHost() == null ? "" : uri.getHost());
        this.basePath = uri.getRawPath() == null ? "" : uri.getRawPath().replaceAll("/+$", "");
        this.maxRetries = b.maxRetries;
        this.timeout = b.timeout;
        this.userAgent = "sungakopay-java/" + SDK_VERSION + " java/" + System.getProperty("java.version")
                + (b.appInfo == null ? "" : " " + b.appInfo);
        this.transport = b.transport != null ? b.transport : Transport.jdk();
        this.transactions = new Transactions(this);
        this.paymentRails = new PaymentRails(this);
        this.reconciliations = new Reconciliations(this);
    }

    public static Builder builder() { return new Builder(); }

    public Transactions transactions() { return transactions; }
    public PaymentRails paymentRails() { return paymentRails; }
    public Reconciliations reconciliations() { return reconciliations; }

    /** Client options. */
    public static final class Builder {
        private String apiKey;
        private String apiSecret;
        private Environment environment = Environment.SANDBOX;
        private String baseUrl;
        private int maxRetries = 2;
        private Duration timeout = Duration.ofSeconds(30);
        private String appInfo;
        private Transport transport;

        public Builder apiKey(String v) { this.apiKey = v; return this; }
        public Builder apiSecret(String v) { this.apiSecret = v; return this; }
        public Builder environment(Environment v) { this.environment = Objects.requireNonNull(v); return this; }
        public Builder baseUrl(String v) { this.baseUrl = v; return this; }
        /** Retries for GET requests only. Payment POSTs are never retried. */
        public Builder maxRetries(int v) { this.maxRetries = v; return this; }
        public Builder timeout(Duration v) { this.timeout = Objects.requireNonNull(v); return this; }
        public Builder appInfo(String v) { this.appInfo = v; return this; }
        public Builder transport(Transport v) { this.transport = v; return this; }
        public SungakoPay build() { return new SungakoPay(this); }
    }

    static String encode(String s) {
        return URLEncoder.encode(s, StandardCharsets.UTF_8).replace("+", "%20").replace("*", "%2A").replace("%7E", "~");
    }

    /**
     * Calls any operation in the contract by its operationId and returns the
     * decoded envelope ({success, code, message, traceId, data, meta}).
     */
    public JsonNode request(String operationId, Map<String, ?> path, Map<String, ?> query, Object body) {
        Operations.Operation op = Operations.ALL.get(operationId);
        if (op == null) throw new IllegalArgumentException("SungakoPay: unknown operation " + operationId + ".");
        Map<String, ?> p = path == null ? Collections.emptyMap() : path;
        Matcher m = PATH_PARAM.matcher(op.path);
        StringBuilder rel = new StringBuilder();
        while (m.find()) {
            Object v = p.get(m.group(1));
            if (v == null || v.toString().isEmpty()) {
                throw new IllegalArgumentException("SungakoPay: " + operationId + " needs path parameter \"" + m.group(1) + "\".");
            }
            m.appendReplacement(rel, Matcher.quoteReplacement(encode(v.toString())));
        }
        m.appendTail(rel);
        String relative = rel.toString();
        List<String> qs = new ArrayList<>();
        if (query != null) {
            query.forEach((k, v) -> { if (v != null) qs.add(encode(k) + "=" + encode(v.toString())); });
        }
        String url = base + relative + (qs.isEmpty() ? "" : "?" + String.join("&", qs));
        byte[] data;
        try {
            data = body == null ? null : JSON.writeValueAsBytes(body);
        } catch (com.fasterxml.jackson.core.JsonProcessingException e) {
            throw new IllegalArgumentException("SungakoPay: request body could not be encoded", e);
        }
        int retries = "GET".equals(op.method) ? maxRetries : 0;
        for (int attempt = 0; ; attempt++) {
            // Signed per attempt: the API rejects a reused nonce.
            Map<String, String> headers = new LinkedHashMap<>(Signing.signedHeaders(apiKey, apiSecret, op.method,
                    basePath + relative, data == null ? new byte[0] : data));
            headers.put("Accept", "application/json");
            headers.put("User-Agent", userAgent);
            if (data != null) headers.put("Content-Type", "application/json");
            Transport.Response r;
            try {
                r = transport.send(op.method, url, headers, data, timeout);
            } catch (SungakoPayException.Transport e) {
                if (attempt >= retries) throw e;
                sleep(backoff(attempt, null));
                continue;
            }
            if (attempt < retries && (r.status == 429 || r.status == 502 || r.status == 503 || r.status == 504)) {
                sleep(backoff(attempt, r.retryAfter.orElse(null)));
                continue;
            }
            JsonNode payload;
            try {
                payload = r.body == null || r.body.length == 0 ? null : JSON.readTree(r.body);
            } catch (java.io.IOException e) {
                payload = null;
            }
            if (r.status < 200 || r.status >= 300) {
                JsonNode e = payload != null && payload.isObject() ? payload : JsonNodeFactory.instance.objectNode();
                throw new SungakoPayException(r.status, text(e, "code", "HTTP_" + r.status), text(e, "message", "HTTP " + r.status),
                        text(e, "traceId", null), e.get("data"));
            }
            if (payload == null || !payload.isObject()) {
                throw new SungakoPayException(r.status, "INVALID_RESPONSE", "SungakoPay: response was not JSON.", null, null);
            }
            return payload;
        }
    }

    private static String text(JsonNode n, String field, String fallback) {
        JsonNode v = n.get(field);
        return v != null && v.isTextual() && !v.asText().isEmpty() ? v.asText() : fallback;
    }

    private static Duration backoff(int attempt, String retryAfter) {
        if (retryAfter != null) {
            try {
                long s = Long.parseLong(retryAfter.trim());
                if (s >= 0 && s <= 60) return Duration.ofSeconds(s);
            } catch (NumberFormatException ignored) { /* use exponential backoff */ }
        }
        long base = Math.min(500L << Math.min(attempt, 4), 8000L);
        return Duration.ofMillis(base / 2 + ThreadLocalRandom.current().nextLong(base / 2 + 1));
    }

    static void sleep(Duration d) {
        try {
            Thread.sleep(d.toMillis());
        } catch (InterruptedException e) {
            Thread.currentThread().interrupt();
            throw new SungakoPayException.Transport("SungakoPay: interrupted", e);
        }
    }

    <T> T data(String op, Map<String, ?> path, Map<String, ?> query, Object body, Class<T> type) {
        return convert(request(op, path, query, body).get("data"), JSON.getTypeFactory().constructType(type));
    }

    <T> List<T> dataList(String op, Map<String, ?> path, Map<String, ?> query, Class<T> type) {
        return convert(request(op, path, query, null).get("data"), JSON.getTypeFactory().constructCollectionType(List.class, type));
    }

    <T> Page<T> page(String op, Map<String, ?> path, Map<String, ?> query, Class<T> type) {
        JsonNode envelope = request(op, path, query, null);
        List<T> items = convert(envelope.get("data"), JSON.getTypeFactory().constructCollectionType(List.class, type));
        Pagination pagination = convert(envelope.path("meta").get("pagination"), JSON.getTypeFactory().constructType(Pagination.class));
        return new Page<>(items == null ? List.of() : items, pagination == null ? new Pagination() : pagination);
    }

    private static <T> T convert(JsonNode node, JavaType type) {
        if (node == null || node.isNull()) return null;
        try {
            return JSON.convertValue(node, type);
        } catch (IllegalArgumentException e) {
            throw new SungakoPayException(200, "INVALID_RESPONSE", "SungakoPay: unexpected response shape: " + e.getMessage(), null, null);
        }
    }

    static ObjectNode object() { return JsonNodeFactory.instance.objectNode(); }
}
