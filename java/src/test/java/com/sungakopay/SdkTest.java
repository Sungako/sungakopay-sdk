package com.sungakopay;

import static org.junit.jupiter.api.Assertions.*;

import com.fasterxml.jackson.databind.JsonNode;
import com.fasterxml.jackson.databind.ObjectMapper;
import com.sungakopay.generated.CollectionRequest;
import com.sungakopay.generated.TransactionResponse;
import java.nio.charset.StandardCharsets;
import java.nio.file.Files;
import java.nio.file.Path;
import java.util.ArrayDeque;
import java.util.ArrayList;
import java.util.Deque;
import java.util.List;
import java.util.Map;
import java.util.Optional;
import org.junit.jupiter.api.Test;

class SdkTest {
    static final ObjectMapper M = new ObjectMapper();

    static JsonNode vectors() throws Exception {
        return M.readTree(Files.readAllBytes(Path.of("../openapi/sdk-conformance.json")));
    }

    @Test
    void requestSigningMatchesTheServer() throws Exception {
        for (JsonNode v : vectors().get("requestSigning")) {
            byte[] canonical = Signing.canonicalRequest(v.get("method").asText(), v.get("path").asText(),
                    v.get("timestamp").asText(), v.get("nonce").asText(), v.get("body").asText().getBytes(StandardCharsets.UTF_8));
            assertEquals(v.get("canonicalRequest").asText(), new String(canonical, StandardCharsets.UTF_8));
            assertEquals(v.get("expectedSignature").asText(), Signing.sign(v.get("secret").asText(), canonical), v.get("name").asText());
        }
    }

    @Test
    void webhookVectors() throws Exception {
        for (JsonNode v : vectors().get("webhookSignature")) {
            long ts = v.get("timestamp").asLong();
            boolean ok;
            try {
                Webhooks.verify(v.get("body").asText().getBytes(StandardCharsets.UTF_8), Long.toString(ts),
                        v.get("signatureHeader").asText(), List.of(v.get("secret").asText()), 300, ts);
                ok = true;
            } catch (SungakoPayException.WebhookVerification e) {
                ok = false;
            }
            assertEquals(v.get("valid").asBoolean(), ok, v.get("name").asText());
        }
    }

    @Test
    void webhookToleranceAndRotation() {
        byte[] body = "{\"id\":\"evt_1\"}".getBytes(StandardCharsets.UTF_8);
        String sig = Webhooks.sign("whsec", 1000, body);
        assertEquals("evt_1", Webhooks.verify(body, "1000", sig, List.of("old", "whsec"), 300, 1000).get("id").asText());
        assertThrows(SungakoPayException.WebhookVerification.class, () -> Webhooks.verify(body, "1000", sig, List.of("whsec"), 300, 1301));
        assertThrows(SungakoPayException.WebhookVerification.class, () -> Webhooks.verify(body, null, sig, List.of("whsec"), 300, 1000));
    }

    static final class Fake implements Transport {
        final Deque<Object[]> responses = new ArrayDeque<>();
        final List<Object[]> seen = new ArrayList<>();

        Fake reply(int status, String body) { responses.add(new Object[] {status, body}); return this; }

        @Override
        public Response send(String method, String url, Map<String, String> headers, byte[] body, java.time.Duration timeout) {
            seen.add(new Object[] {method, url, headers, body});
            Object[] r = responses.removeFirst();
            if ((int) r[0] == 0) throw new SungakoPayException.Transport("connection reset", null);
            return new Response((int) r[0], Optional.empty(), ((String) r[1]).getBytes(StandardCharsets.UTF_8));
        }

        @SuppressWarnings("unchecked")
        String header(int i, String name) { return ((Map<String, String>) seen.get(i)[2]).get(name); }
    }

    static SungakoPay client(Fake fake) {
        return SungakoPay.builder().apiKey("an_sbox_key").apiSecret("ak_sbox_secret").transport(fake).build();
    }

    static final String TX = "{\"id\":\"tx1\",\"status\":\"%s\",\"amount\":\"250.00\",\"reference\":\"%s\",\"paymentRail\":{\"id\":3},\"newField\":1}";

    @Test
    void collectSignsAndSendsStringAmount() {
        Fake fake = new Fake().reply(201, "{\"success\":true,\"data\":" + String.format(TX, "pending", "INV-1") + "}");
        TransactionResponse t = client(fake).transactions().collect(new CollectionRequest().amount("250.00")
                .currencyCode("ZMW").paymentRailId(3L).partyIdentifier("260977123456").reference("INV-1"));
        assertEquals("pending", t.getStatus());
        assertEquals(1, t.extra().get("newField"));
        assertEquals("https://sandbox.sungakopay.com/v1.0.0/transactions/collection", fake.seen.get(0)[1]);
        byte[] body = (byte[]) fake.seen.get(0)[3];
        String json = new String(body, StandardCharsets.UTF_8);
        assertTrue(json.contains("\"amount\":\"250.00\""), json);
        assertFalse(json.contains("description"), json);
        byte[] canonical = Signing.canonicalRequest("POST", "/v1.0.0/transactions/collection",
                fake.header(0, "X-Timestamp"), fake.header(0, "X-Nonce"), body);
        assertEquals(Signing.sign("ak_sbox_secret", canonical), fake.header(0, "X-Signature"));
    }

    @Test
    void paymentPostsAreNeverRetried() {
        Fake fake = new Fake().reply(503, "{\"code\":\"UNAVAILABLE\",\"message\":\"down\"}").reply(201, "{}");
        SungakoPayException e = assertThrows(SungakoPayException.class,
                () -> client(fake).transactions().collect(new CollectionRequest().amount("1.00")));
        assertTrue(e.isRetryable());
        assertEquals(1, fake.seen.size());
    }

    @Test
    void getsRetryWithAFreshNonce() {
        Fake fake = new Fake().reply(0, "").reply(200, "{\"data\":" + String.format(TX, "successful", "INV-1") + "}");
        assertEquals("successful", client(fake).transactions().get("tx1").getStatus());
        assertEquals(2, fake.seen.size());
        assertNotEquals(fake.header(0, "X-Nonce"), fake.header(1, "X-Nonce"));
    }

    @Test
    void apiErrorsCarryCodeAndTrace() {
        Fake fake = new Fake().reply(409, "{\"code\":\"DUPLICATE_TRANSACTION\",\"message\":\"dup\",\"traceId\":\"t1\"}");
        SungakoPayException e = assertThrows(SungakoPayException.class,
                () -> client(fake).transactions().collect(new CollectionRequest()));
        assertTrue(e.isDuplicate());
        assertEquals("dup (trace t1)", e.getMessage());
    }

    @Test
    void findByReferenceMatchesLikeTheServer() {
        Fake fake = new Fake().reply(200, "{\"data\":[" + String.format(TX, "pending", "INV-10") + ","
                + String.format(TX, "pending", "INV-1") + "],\"meta\":{\"pagination\":{\"page\":1}}}");
        assertEquals("INV-1", client(fake).transactions().findByReference(" inv-1 ").orElseThrow().getReference());
        assertTrue(((String) fake.seen.get(0)[1]).contains("reference=%20inv-1%20"));
    }

    @Test
    void keyMustMatchEnvironment() {
        assertThrows(IllegalArgumentException.class, () -> SungakoPay.builder().apiKey("an_prod_x").apiSecret("s").environment(Environment.SANDBOX).build());
        assertThrows(IllegalArgumentException.class, () -> SungakoPay.builder().apiKey("an_sbox_x").apiSecret("s").environment(Environment.PRODUCTION).build());
        assertThrows(IllegalArgumentException.class, () -> SungakoPay.builder().apiKey("").apiSecret("s").build());
        assertNotNull(SungakoPay.builder().apiKey("an_sbox_x").apiSecret("s").build());
    }

    @Test
    void pathParametersAreEncoded() {
        Fake fake = new Fake().reply(200, "{\"data\":" + String.format(TX, "pending", "x") + "}");
        client(fake).transactions().get("a/../b");
        assertTrue(((String) fake.seen.get(0)[1]).endsWith("/transactions/a%2F..%2Fb"));
    }
}
