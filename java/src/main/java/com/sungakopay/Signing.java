// Copyright 2026 Sungako Technologies
// SPDX-License-Identifier: Apache-2.0
package com.sungakopay;

import java.nio.charset.StandardCharsets;
import java.security.GeneralSecurityException;
import java.util.LinkedHashMap;
import java.util.Locale;
import java.util.Map;
import java.util.UUID;
import javax.crypto.Mac;
import javax.crypto.spec.SecretKeySpec;

/** Request signing. */
public final class Signing {
    private Signing() {}

    static String hmacHex(byte[] secret, byte[] message) {
        try {
            Mac mac = Mac.getInstance("HmacSHA256");
            mac.init(new SecretKeySpec(secret, "HmacSHA256"));
            byte[] out = mac.doFinal(message);
            StringBuilder sb = new StringBuilder(out.length * 2);
            for (byte b : out) sb.append(String.format("%02x", b));
            return sb.toString();
        } catch (GeneralSecurityException e) {
            throw new IllegalStateException("HmacSHA256 unavailable", e);
        }
    }

    /** METHOD\nPATH\nTIMESTAMP\nNONCE\nBODY. PATH includes /v1.0.0, no query string. */
    public static byte[] canonicalRequest(String method, String path, String timestamp, String nonce, byte[] body) {
        byte[] head = (method.toUpperCase(Locale.ROOT) + "\n" + path + "\n" + timestamp + "\n" + nonce + "\n")
                .getBytes(StandardCharsets.UTF_8);
        byte[] out = new byte[head.length + body.length];
        System.arraycopy(head, 0, out, 0, head.length);
        System.arraycopy(body, 0, out, head.length, body.length);
        return out;
    }

    /** Lowercase hex HMAC-SHA256 of the canonical request. */
    public static String sign(String secret, byte[] canonical) {
        return hmacHex(secret.getBytes(StandardCharsets.UTF_8), canonical);
    }

    /** Headers for one request. Never reuse them: the API rejects a reused nonce. */
    public static Map<String, String> signedHeaders(String apiKey, String apiSecret, String method, String path, byte[] body) {
        String ts = Long.toString(System.currentTimeMillis() / 1000);
        String nonce = UUID.randomUUID().toString();
        Map<String, String> h = new LinkedHashMap<>();
        h.put("X-Api-Key", apiKey);
        h.put("X-Timestamp", ts);
        h.put("X-Nonce", nonce);
        h.put("X-Signature", sign(apiSecret, canonicalRequest(method, path, ts, nonce, body)));
        return h;
    }

    /**
     * Fails fast when a key is used against another environment's host.
     * The API enforces this too (401). Keys start an_prod_ or an_sbox_.
     */
    public static void checkKeyEnvironment(String apiKey, String host) {
        String hostEnv;
        switch (host.toLowerCase(Locale.ROOT)) {
            case "api.sungakopay.com": hostEnv = "production"; break;
            case "sandbox.sungakopay.com": hostEnv = "sandbox"; break;
            case "api-development.sungakopay.com": hostEnv = "development"; break;
            default: return;
        }
        String keyEnv = apiKey.startsWith("an_prod_") ? "production" : apiKey.startsWith("an_sbox_") ? "sandbox" : null;
        if (keyEnv == null || keyEnv.equals("production") == hostEnv.equals("production")) return;
        throw new IllegalArgumentException("SungakoPay: this is a " + keyEnv + " API key, but the client is set to "
                + hostEnv + " (" + host + "). A key only works in the environment it was created in.");
    }
}
