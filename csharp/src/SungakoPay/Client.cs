// Copyright 2026 Sungako Technologies
// SPDX-License-Identifier: Apache-2.0
#nullable enable

using System;
using System.Collections.Generic;
using System.Linq;
using System.Net.Http;
using System.Net.Http.Headers;
using System.Text.Json;
using System.Text.Json.Serialization;
using System.Text.RegularExpressions;
using System.Threading;
using System.Threading.Tasks;
using SungakoPay.Generated;

namespace SungakoPay;

/// <summary>Client options.</summary>
public sealed class SungakoPayOptions
{
    /// <summary>API key (an_sbox_... or an_prod_...).</summary>
    public string ApiKey { get; set; } = "";
    /// <summary>API secret. Keep it on your server.</summary>
    public string ApiSecret { get; set; } = "";
    /// <summary>Sandbox (default) or production.</summary>
    public SungakoPayEnvironment Environment { get; set; } = SungakoPayEnvironment.Sandbox;
    /// <summary>Overrides the environment's base URL.</summary>
    public string? BaseUrl { get; set; }
    /// <summary>Retries for GET requests only. Payment POSTs are never retried.</summary>
    public int MaxRetries { get; set; } = 2;
    /// <summary>Per-request timeout.</summary>
    public TimeSpan Timeout { get; set; } = TimeSpan.FromSeconds(30);
    /// <summary>Appended to the User-Agent.</summary>
    public string? AppInfo { get; set; }
    /// <summary>Your own HttpClient (for example from IHttpClientFactory). Redirects should be disabled.</summary>
    public HttpClient? HttpClient { get; set; }
}

/// <summary>One page of a list.</summary>
public sealed record Page<T>(IReadOnlyList<T> Items, Pagination Pagination);

/// <summary>
/// SungakoPay Partner API client. Use it only on a server you control: the API
/// secret can move money. Thread-safe; register it as a singleton.
/// The SDK adds no payment rules of its own: amounts, fees, limits, permissions
/// and approvals are decided by the API.
/// </summary>
public sealed class SungakoPayClient
{
    /// <summary>This SDK's version.</summary>
    public const string SdkVersion = "0.2.1";

    internal static readonly JsonSerializerOptions Json = new()
    {
        DefaultIgnoreCondition = JsonIgnoreCondition.WhenWritingNull,
        NumberHandling = JsonNumberHandling.Strict,
    };
    private static readonly HttpClient DefaultHttp = new(new SocketsHttpHandler { AllowAutoRedirect = false }) { Timeout = System.Threading.Timeout.InfiniteTimeSpan };

    private readonly SungakoPayOptions _o;
    private readonly string _base;
    private readonly string _basePath;
    private readonly HttpClient _http;
    private readonly string _userAgent;

    /// <summary>Creates a client.</summary>
    public SungakoPayClient(SungakoPayOptions options)
    {
        if (string.IsNullOrEmpty(options.ApiKey) || string.IsNullOrEmpty(options.ApiSecret))
            throw new ArgumentException("SungakoPay: ApiKey and ApiSecret are required.");
        _o = options;
        _base = (options.BaseUrl ?? (options.Environment == SungakoPayEnvironment.Production
            ? "https://api.sungakopay.com/v1.0.0" : "https://sandbox.sungakopay.com/v1.0.0")).TrimEnd('/');
        var uri = new Uri(_base);
        if (uri.Scheme != "https" && uri.Scheme != "http") throw new ArgumentException("SungakoPay: base URL must be http(s)");
        Signing.CheckKeyEnvironment(options.ApiKey, uri.Host);
        _basePath = uri.AbsolutePath.TrimEnd('/');
        _http = options.HttpClient ?? DefaultHttp;
        _userAgent = $"sungakopay-dotnet/{SdkVersion}" + (options.AppInfo is null ? "" : " " + options.AppInfo);
        Transactions = new Transactions(this);
        PaymentRails = new PaymentRails(this);
        Reconciliations = new Reconciliations(this);
    }

    /// <summary>Collections, disbursements, refunds and lookups.</summary>
    public Transactions Transactions { get; }
    /// <summary>Payment channels your credentials may use.</summary>
    public PaymentRails PaymentRails { get; }
    /// <summary>Compares your records with SungakoPay's.</summary>
    public Reconciliations Reconciliations { get; }

    /// <summary>
    /// Calls any operation in the contract by its operationId and returns the
    /// decoded envelope ({success, code, message, traceId, data, meta}).
    /// </summary>
    public async Task<JsonElement> RequestAsync(string operationId, IReadOnlyDictionary<string, string>? path = null,
        IReadOnlyDictionary<string, string?>? query = null, object? body = null, CancellationToken ct = default)
    {
        if (!Operations.All.TryGetValue(operationId, out var op))
            throw new ArgumentException($"SungakoPay: unknown operation {operationId}.");
        var relative = Regex.Replace(op.Path, @"\{(\w+)\}", m =>
        {
            if (path is null || !path.TryGetValue(m.Groups[1].Value, out var v) || string.IsNullOrEmpty(v))
                throw new ArgumentException($"SungakoPay: {operationId} needs path parameter \"{m.Groups[1].Value}\".");
            return Uri.EscapeDataString(v);
        });
        var qs = query is null ? "" : string.Join("&", query.Where(kv => kv.Value is not null)
            .Select(kv => Uri.EscapeDataString(kv.Key) + "=" + Uri.EscapeDataString(kv.Value!)));
        var url = _base + relative + (qs.Length > 0 ? "?" + qs : "");
        var data = body is null ? null : JsonSerializer.SerializeToUtf8Bytes(body, body.GetType(), Json);
        var retries = op.Method == "GET" ? _o.MaxRetries : 0;
        for (var attempt = 0; ; attempt++)
        {
            // Signed per attempt: the API rejects a reused nonce.
            using var req = new HttpRequestMessage(new HttpMethod(op.Method), url);
            foreach (var h in Signing.SignedHeaders(_o.ApiKey, _o.ApiSecret, op.Method, _basePath + relative, data ?? Array.Empty<byte>()))
                req.Headers.TryAddWithoutValidation(h.Key, h.Value);
            req.Headers.Accept.Add(new MediaTypeWithQualityHeaderValue("application/json"));
            req.Headers.TryAddWithoutValidation("User-Agent", _userAgent);
            if (data is not null)
            {
                req.Content = new ByteArrayContent(data);
                req.Content.Headers.ContentType = new MediaTypeHeaderValue("application/json");
            }
            HttpResponseMessage resp;
            byte[] raw;
            using var timeout = CancellationTokenSource.CreateLinkedTokenSource(ct);
            timeout.CancelAfter(_o.Timeout);
            try
            {
                resp = await _http.SendAsync(req, timeout.Token).ConfigureAwait(false);
                raw = await resp.Content.ReadAsByteArrayAsync(timeout.Token).ConfigureAwait(false);
            }
            catch (Exception e) when (e is HttpRequestException || (e is OperationCanceledException && !ct.IsCancellationRequested))
            {
                if (attempt >= retries) throw new SungakoPayTransportException("SungakoPay: request failed: " + e.Message, e);
                await Task.Delay(Backoff(attempt, null), ct).ConfigureAwait(false);
                continue;
            }
            var status = (int)resp.StatusCode;
            if (attempt < retries && status is 429 or 502 or 503 or 504)
            {
                await Task.Delay(Backoff(attempt, resp.Headers.RetryAfter?.Delta), ct).ConfigureAwait(false);
                continue;
            }
            JsonElement? payload = null;
            try { if (raw.Length > 0) payload = JsonDocument.Parse(raw).RootElement.Clone(); } catch (JsonException) { }
            if (status < 200 || status >= 300)
            {
                string? Field(string k) => payload is { ValueKind: JsonValueKind.Object } p && p.TryGetProperty(k, out var v) && v.ValueKind == JsonValueKind.String ? v.GetString() : null;
                JsonElement? errData = payload is { ValueKind: JsonValueKind.Object } q && q.TryGetProperty("data", out var d) ? d : null;
                throw new SungakoPayException(status, Field("code") ?? $"HTTP_{status}", Field("message") ?? $"HTTP {status}", Field("traceId"), errData);
            }
            if (payload is not { ValueKind: JsonValueKind.Object } env)
                throw new SungakoPayException(status, "INVALID_RESPONSE", "SungakoPay: response was not JSON.");
            return env;
        }
    }

    private static TimeSpan Backoff(int attempt, TimeSpan? retryAfter)
    {
        if (retryAfter is { } ra && ra >= TimeSpan.Zero && ra <= TimeSpan.FromSeconds(60)) return ra;
        var baseMs = Math.Min(500 << Math.Min(attempt, 4), 8000);
        return TimeSpan.FromMilliseconds(baseMs / 2 + Random.Shared.Next(baseMs / 2 + 1));
    }

    internal static T Decode<T>(JsonElement? node)
    {
        if (node is null || node.Value.ValueKind == JsonValueKind.Null) return default!;
        try { return node.Value.Deserialize<T>(Json)!; }
        catch (JsonException e) { throw new SungakoPayException(200, "INVALID_RESPONSE", "SungakoPay: unexpected response shape: " + e.Message); }
    }

    internal async Task<T> DataAsync<T>(string op, IReadOnlyDictionary<string, string>? path, IReadOnlyDictionary<string, string?>? query, object? body, CancellationToken ct)
    {
        var env = await RequestAsync(op, path, query, body, ct).ConfigureAwait(false);
        return Decode<T>(env.TryGetProperty("data", out var d) ? d : null);
    }

    internal async Task<Page<T>> PageAsync<T>(string op, IReadOnlyDictionary<string, string>? path, IReadOnlyDictionary<string, string?>? query, CancellationToken ct)
    {
        var env = await RequestAsync(op, path, query, null, ct).ConfigureAwait(false);
        var items = Decode<List<T>>(env.TryGetProperty("data", out var d) ? d : null) ?? new List<T>();
        JsonElement? pg = env.TryGetProperty("meta", out var m) && m.ValueKind == JsonValueKind.Object && m.TryGetProperty("pagination", out var p) ? p : null;
        return new Page<T>(items, Decode<Pagination>(pg) ?? new Pagination());
    }
}

/// <summary>Collections, disbursements, refunds and lookups.</summary>
public sealed class Transactions
{
    private readonly SungakoPayClient _c;
    internal Transactions(SungakoPayClient c) => _c = c;

    /// <summary>
    /// Requests a payment from a customer. Usually returns status "pending": wait
    /// for a webhook or poll GetAsync. Never retried automatically: after a timeout
    /// use FindByReferenceAsync before sending again with the same reference.
    /// </summary>
    public Task<TransactionResponse> CollectAsync(CollectionRequest request, CancellationToken ct = default) =>
        _c.DataAsync<TransactionResponse>("createCollection", null, null, request, ct);

    /// <summary>Sends money from your merchant balance. Never retried automatically.</summary>
    public Task<TransactionResponse> DisburseAsync(DisburseOrCollectRequest request, CancellationToken ct = default) =>
        _c.DataAsync<TransactionResponse>("createDisbursement", null, null, request, ct);

    /// <summary>Refunds all (omit amount) or part of a successful collection.</summary>
    public Task<TransactionResponse> RefundAsync(RefundRequest request, CancellationToken ct = default) =>
        _c.DataAsync<TransactionResponse>("createRefund", null, null, request, ct);

    /// <summary>Refund totals for a collection.</summary>
    public Task<RefundSummary> RefundSummaryAsync(string sourceTransactionId, CancellationToken ct = default) =>
        _c.DataAsync<RefundSummary>("getRefundSummary", new Dictionary<string, string> { ["sourceId"] = sourceTransactionId }, null, null, ct);

    /// <summary>Current, authoritative state of a transaction.</summary>
    public Task<TransactionResponse> GetAsync(string transactionId, CancellationToken ct = default) =>
        _c.DataAsync<TransactionResponse>("getTransaction", new Dictionary<string, string> { ["id"] = transactionId }, null, null, ct);

    /// <summary>Lists transactions, newest first by default.</summary>
    public Task<Page<TransactionResponse>> ListAsync(int? page = null, int? limit = null, string? sortBy = null, string? order = null,
        string? reference = null, CancellationToken ct = default) =>
        _c.PageAsync<TransactionResponse>("listTransactions", null, new Dictionary<string, string?>
        {
            ["page"] = page?.ToString(System.Globalization.CultureInfo.InvariantCulture),
            ["limit"] = limit?.ToString(System.Globalization.CultureInfo.InvariantCulture),
            ["sortBy"] = sortBy, ["order"] = order, ["reference"] = reference,
        }, ct);

    private static string Normalize(string r) => r.Trim(' ').ToLowerInvariant();

    /// <summary>
    /// The transaction created with <paramref name="reference"/>, or null if none
    /// exists (the payment was not created). Use it after an ambiguous outcome
    /// instead of sending a new payment. If the lookup itself fails, retry the
    /// lookup; do not resend the payment until a lookup succeeds.
    /// </summary>
    public async Task<TransactionResponse?> FindByReferenceAsync(string reference, CancellationToken ct = default)
    {
        if (string.IsNullOrWhiteSpace(reference)) throw new ArgumentException("SungakoPay: reference is required.");
        var want = Normalize(reference);
        var page = await ListAsync(limit: 10, reference: reference, ct: ct).ConfigureAwait(false);
        return page.Items.FirstOrDefault(t => Normalize(t.Reference) == want);
    }

    /// <summary>
    /// Polls GetAsync until the transaction is successful or failed, with
    /// exponential backoff, for at most <paramref name="timeout"/> (default 10
    /// minutes). Throws TransactionNotFinalException with the last state when time
    /// runs out: the payment is still in progress, not failed. Prefer webhooks.
    /// </summary>
    public async Task<TransactionResponse> WaitForFinalAsync(string transactionId, TimeSpan? timeout = null, CancellationToken ct = default)
    {
        var deadline = DateTimeOffset.UtcNow + (timeout ?? TimeSpan.FromMinutes(10));
        var interval = TimeSpan.FromSeconds(2);
        TransactionResponse? last = null;
        while (true)
        {
            try
            {
                last = await GetAsync(transactionId, ct).ConfigureAwait(false);
                if (last.Status is "successful" or "failed") return last;
            }
            catch (SungakoPayException e) when (e.IsRetryable) { }
            var remaining = deadline - DateTimeOffset.UtcNow;
            if (remaining <= TimeSpan.Zero) throw new TransactionNotFinalException(last);
            await Task.Delay(interval < remaining ? interval : remaining, ct).ConfigureAwait(false);
            interval = TimeSpan.FromTicks(Math.Min(interval.Ticks * 2, TimeSpan.FromSeconds(30).Ticks));
        }
    }
}

/// <summary>Payment channels your credentials may use.</summary>
public sealed class PaymentRails
{
    private readonly SungakoPayClient _c;
    internal PaymentRails(SungakoPayClient c) => _c = c;

    /// <summary>category: "mobile_money", "card", "wallet", "bank", or null. Pass the Id as PaymentRailId.</summary>
    public async Task<IReadOnlyList<PaymentRail>> ListAsync(string? category = null, CancellationToken ct = default) =>
        await _c.DataAsync<List<PaymentRail>>("listPaymentRails", null, new Dictionary<string, string?> { ["category"] = category }, null, ct).ConfigureAwait(false)
        ?? new List<PaymentRail>();

    /// <summary>One payment rail.</summary>
    public Task<PaymentRail> GetAsync(long railId, CancellationToken ct = default) =>
        _c.DataAsync<PaymentRail>("getPaymentRail", new Dictionary<string, string> { ["id"] = railId.ToString(System.Globalization.CultureInfo.InvariantCulture) }, null, null, ct);
}

/// <summary>Compares your records with SungakoPay's. Never changes money.</summary>
public sealed class Reconciliations
{
    private readonly SungakoPayClient _c;
    internal Reconciliations(SungakoPayClient c) => _c = c;

    /// <summary>Compares up to 5,000 of your records with SungakoPay's.</summary>
    public Task<Reconciliation> CreateAsync(ReconciliationRequest request, CancellationToken ct = default) =>
        _c.DataAsync<Reconciliation>("createReconciliation", null, null, request, ct);

    /// <summary>Lists reconciliations.</summary>
    public Task<Page<Reconciliation>> ListAsync(int page = 1, int limit = 20, CancellationToken ct = default) =>
        _c.PageAsync<Reconciliation>("listReconciliations", null, new Dictionary<string, string?> { ["page"] = page.ToString(System.Globalization.CultureInfo.InvariantCulture), ["limit"] = limit.ToString(System.Globalization.CultureInfo.InvariantCulture) }, ct);

    /// <summary>One reconciliation.</summary>
    public Task<Reconciliation> GetAsync(string id, CancellationToken ct = default) =>
        _c.DataAsync<Reconciliation>("getReconciliation", new Dictionary<string, string> { ["id"] = id }, null, null, ct);

    /// <summary>The individual results.</summary>
    public Task<Page<ReconciliationItem>> ItemsAsync(string id, string? result = null, int page = 1, int limit = 100, CancellationToken ct = default) =>
        _c.PageAsync<ReconciliationItem>("listReconciliationItems", new Dictionary<string, string> { ["id"] = id },
            new Dictionary<string, string?> { ["result"] = result, ["page"] = page.ToString(System.Globalization.CultureInfo.InvariantCulture), ["limit"] = limit.ToString(System.Globalization.CultureInfo.InvariantCulture) }, ct);

    /// <summary>Records your report on a reconciliation.</summary>
    public Task<Reconciliation> ReportAsync(string id, ReconciliationReportRequest request, CancellationToken ct = default) =>
        _c.DataAsync<Reconciliation>("reportReconciliation", new Dictionary<string, string> { ["id"] = id }, null, request, ct);
}
