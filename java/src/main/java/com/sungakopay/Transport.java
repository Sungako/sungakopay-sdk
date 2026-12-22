// Copyright 2026 Sungako Technologies
// SPDX-License-Identifier: Apache-2.0
package com.sungakopay;

import java.io.IOException;
import java.net.URI;
import java.net.http.HttpClient;
import java.net.http.HttpRequest;
import java.net.http.HttpResponse;
import java.time.Duration;
import java.util.Map;
import java.util.Optional;

/**
 * Sends one HTTP request. Replace it in tests or to use your own HTTP client.
 * Throw {@link SungakoPayException.Transport} when no response was received.
 */
@FunctionalInterface
public interface Transport {
    Response send(String method, String url, Map<String, String> headers, byte[] body, Duration timeout);

    /** One HTTP response. */
    final class Response {
        public final int status;
        public final Optional<String> retryAfter;
        public final byte[] body;

        public Response(int status, Optional<String> retryAfter, byte[] body) {
            this.status = status;
            this.retryAfter = retryAfter;
            this.body = body;
        }
    }

    /** The default transport: java.net.http, redirects not followed. */
    static Transport jdk() {
        HttpClient client = HttpClient.newBuilder().followRedirects(HttpClient.Redirect.NEVER)
                .connectTimeout(Duration.ofSeconds(10)).build();
        return (method, url, headers, body, timeout) -> {
            if (!(url.startsWith("https://") || url.startsWith("http://"))) {
                throw new IllegalArgumentException("SungakoPay: base URL must be http(s)");
            }
            HttpRequest.Builder b = HttpRequest.newBuilder(URI.create(url)).timeout(timeout)
                    .method(method, body == null ? HttpRequest.BodyPublishers.noBody() : HttpRequest.BodyPublishers.ofByteArray(body));
            // User-Agent is a restricted header in java.net.http before Java 18-ish builds; skip it there.
            headers.forEach((k, v) -> {
                try { b.header(k, v); } catch (IllegalArgumentException ignored) { /* restricted header */ }
            });
            try {
                HttpResponse<byte[]> r = client.send(b.build(), HttpResponse.BodyHandlers.ofByteArray());
                return new Response(r.statusCode(), r.headers().firstValue("retry-after"), r.body());
            } catch (IOException e) {
                throw new SungakoPayException.Transport("SungakoPay: request failed: " + e.getMessage(), e);
            } catch (InterruptedException e) {
                Thread.currentThread().interrupt();
                throw new SungakoPayException.Transport("SungakoPay: request interrupted", e);
            }
        };
    }
}
