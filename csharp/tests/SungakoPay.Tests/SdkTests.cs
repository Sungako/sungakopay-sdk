using System;
using System.Collections.Generic;
using System.IO;
using System.Linq;
using System.Net;
using System.Net.Http;
using System.Text;
using System.Text.Json;
using System.Threading;
using System.Threading.Tasks;
using SungakoPay;
using SungakoPay.Generated;
using Xunit;

public class SdkTests
{
    static JsonElement Vectors() => JsonDocument.Parse(File.ReadAllText(Path.Combine(FindRepo(), "openapi/sdk-conformance.json"))).RootElement;

    static string FindRepo()
    {
        var d = new DirectoryInfo(AppContext.BaseDirectory);
        while (d is not null && !Directory.Exists(Path.Combine(d.FullName, "openapi"))) d = d.Parent;
        return d!.FullName;
    }

    [Fact]
    public void RequestSigningMatchesTheServer()
    {
        foreach (var v in Vectors().GetProperty("requestSigning").EnumerateArray())
        {
            string S(string k) => v.GetProperty(k).GetString()!;
            var canonical = Signing.CanonicalRequest(S("method"), S("path"), S("timestamp"), S("nonce"), Encoding.UTF8.GetBytes(S("body")));
            Assert.Equal(S("canonicalRequest"), Encoding.UTF8.GetString(canonical));
            Assert.Equal(S("expectedSignature"), Signing.Sign(S("secret"), canonical));
        }
    }

    [Fact]
    public void WebhookVectors()
    {
        foreach (var v in Vectors().GetProperty("webhookSignature").EnumerateArray())
        {
            var ts = v.GetProperty("timestamp").GetInt64();
            bool ok;
            try
            {
                Webhooks.Verify(Encoding.UTF8.GetBytes(v.GetProperty("body").GetString()!), ts.ToString(), v.GetProperty("signatureHeader").GetString(),
                    new[] { v.GetProperty("secret").GetString()! }, 300, ts);
                ok = true;
            }
            catch (WebhookVerificationException) { ok = false; }
            Assert.Equal(v.GetProperty("valid").GetBoolean(), ok);
        }
    }

    [Fact]
    public void WebhookToleranceAndRotation()
    {
        var body = Encoding.UTF8.GetBytes("{\"id\":\"evt_1\"}");
        var sig = Webhooks.Sign("whsec", 1000, body);
        Assert.Equal("evt_1", Webhooks.Verify(body, "1000", sig, new[] { "old", "whsec" }, 300, 1000).GetProperty("id").GetString());
        Assert.Throws<WebhookVerificationException>(() => Webhooks.Verify(body, "1000", sig, new[] { "whsec" }, 300, 1301));
        Assert.Throws<WebhookVerificationException>(() => Webhooks.Verify(body, null, sig, new[] { "whsec" }, 300, 1000));
    }

    sealed class Fake : HttpMessageHandler
    {
        public readonly Queue<(int, string)> Replies = new();
        public readonly List<(HttpRequestMessage Req, byte[]? Body)> Seen = new();
        protected override async Task<HttpResponseMessage> SendAsync(HttpRequestMessage r, CancellationToken ct)
        {
            Seen.Add((r, r.Content is null ? null : await r.Content.ReadAsByteArrayAsync(ct)));
            var (s, b) = Replies.Dequeue();
            if (s == 0) throw new HttpRequestException("connection reset");
            return new HttpResponseMessage((HttpStatusCode)s) { Content = new StringContent(b) };
        }
        public string Header(int i, string n) => Seen[i].Req.Headers.GetValues(n).First();
    }

    static (SungakoPayClient, Fake) Client(params (int, string)[] replies)
    {
        var f = new Fake();
        foreach (var r in replies) f.Replies.Enqueue(r);
        return (new SungakoPayClient(new SungakoPayOptions { ApiKey = "an_sbox_key", ApiSecret = "ak_sbox_secret", HttpClient = new HttpClient(f) }), f);
    }

    const string Tx = "{{\"id\":\"tx1\",\"status\":\"{0}\",\"amount\":\"250.00\",\"reference\":\"{1}\",\"paymentRail\":{{\"id\":3}},\"newField\":1}}";

    [Fact]
    public async Task CollectSignsAndSendsStringAmount()
    {
        var (c, f) = Client((201, "{\"data\":" + string.Format(Tx, "pending", "INV-1") + "}"));
        var t = await c.Transactions.CollectAsync(new CollectionRequest { Amount = "250.00", CurrencyCode = "ZMW", PaymentRailId = 3, PartyIdentifier = "260977123456", Reference = "INV-1" });
        Assert.Equal("pending", t.Status);
        Assert.True(t.Extra!.ContainsKey("newField"));
        Assert.Equal("https://sandbox.sungakopay.com/v1.0.0/transactions/collection", f.Seen[0].Req.RequestUri!.ToString());
        var body = f.Seen[0].Body!;
        var json = Encoding.UTF8.GetString(body);
        Assert.Contains("\"amount\":\"250.00\"", json);
        Assert.DoesNotContain("description", json);
        var canonical = Signing.CanonicalRequest("POST", "/v1.0.0/transactions/collection", f.Header(0, "X-Timestamp"), f.Header(0, "X-Nonce"), body);
        Assert.Equal(Signing.Sign("ak_sbox_secret", canonical), f.Header(0, "X-Signature"));
    }

    [Fact]
    public async Task PaymentPostsAreNeverRetried()
    {
        var (c, f) = Client((503, "{\"code\":\"UNAVAILABLE\",\"message\":\"down\"}"), (201, "{}"));
        var e = await Assert.ThrowsAsync<SungakoPayException>(() => c.Transactions.CollectAsync(new CollectionRequest { Amount = "1.00" }));
        Assert.True(e.IsRetryable);
        Assert.Single(f.Seen);
    }

    [Fact]
    public async Task GetsRetryWithAFreshNonce()
    {
        var (c, f) = Client((0, ""), (200, "{\"data\":" + string.Format(Tx, "successful", "INV-1") + "}"));
        Assert.Equal("successful", (await c.Transactions.GetAsync("tx1")).Status);
        Assert.Equal(2, f.Seen.Count);
        Assert.NotEqual(f.Header(0, "X-Nonce"), f.Header(1, "X-Nonce"));
    }

    [Fact]
    public async Task ApiErrorsCarryCodeAndTrace()
    {
        var (c, _) = Client((409, "{\"code\":\"DUPLICATE_TRANSACTION\",\"message\":\"dup\",\"traceId\":\"t1\"}"));
        var e = await Assert.ThrowsAsync<SungakoPayException>(() => c.Transactions.CollectAsync(new CollectionRequest()));
        Assert.True(e.IsDuplicate);
        Assert.Equal("dup (trace t1)", e.Message);
    }

    [Fact]
    public async Task FindByReferenceMatchesLikeTheServer()
    {
        var (c, f) = Client((200, "{\"data\":[" + string.Format(Tx, "pending", "INV-10") + "," + string.Format(Tx, "pending", "INV-1") + "],\"meta\":{\"pagination\":{\"page\":1}}}"));
        Assert.Equal("INV-1", (await c.Transactions.FindByReferenceAsync(" inv-1 "))!.Reference);
        Assert.Contains("reference=%20inv-1%20", f.Seen[0].Req.RequestUri!.AbsoluteUri);
    }

    [Fact]
    public async Task MissingFieldsDoNotFailDecoding()
    {
        var (c, _) = Client((201, "{\"data\":{\"id\":\"tx9\"}}"));
        Assert.Equal("tx9", (await c.Transactions.CollectAsync(new CollectionRequest())).Id);
    }

    [Fact]
    public void KeyMustMatchEnvironment()
    {
        Assert.Throws<ArgumentException>(() => new SungakoPayClient(new SungakoPayOptions { ApiKey = "an_prod_x", ApiSecret = "s" }));
        Assert.Throws<ArgumentException>(() => new SungakoPayClient(new SungakoPayOptions { ApiKey = "an_sbox_x", ApiSecret = "s", Environment = SungakoPayEnvironment.Production }));
        Assert.Throws<ArgumentException>(() => new SungakoPayClient(new SungakoPayOptions { ApiKey = "", ApiSecret = "s" }));
    }

    [Fact]
    public async Task PathParametersAreEncoded()
    {
        var (c, f) = Client((200, "{\"data\":" + string.Format(Tx, "pending", "x") + "}"));
        await c.Transactions.GetAsync("a/../b");
        Assert.EndsWith("/transactions/a%2F..%2Fb", f.Seen[0].Req.RequestUri!.OriginalString);
    }
}
