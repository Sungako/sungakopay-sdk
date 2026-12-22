// Copyright 2026 Sungako Technologies
// SPDX-License-Identifier: Apache-2.0
#nullable enable

using System;
using System.Collections.Generic;
using System.Globalization;
using System.Linq;
using System.Security.Cryptography;
using System.Text;
using System.Text.Json;

namespace SungakoPay;

/// <summary>Where requests go.</summary>
public enum SungakoPayEnvironment
{
    /// <summary>Simulated payment rails. No real money moves.</summary>
    Sandbox,
    /// <summary>Real money.</summary>
    Production,
}

/// <summary>An error response from the API. Handle by <see cref="Code"/>; log <see cref="TraceId"/>.</summary>
public class SungakoPayException : Exception
{
    /// <summary>HTTP status, 0 when no response was received.</summary>
    public int Status { get; }
    /// <summary>The API error code.</summary>
    public string Code { get; }
    /// <summary>Quote this when contacting support.</summary>
    public string? TraceId { get; }
    /// <summary>Error details, such as validation errors.</summary>
    public JsonElement? ErrorData { get; }

    /// <summary>Creates an API error.</summary>
    public SungakoPayException(int status, string code, string message, string? traceId = null, JsonElement? data = null, Exception? inner = null)
        : base(traceId is null ? message : $"{message} (trace {traceId})", inner)
    {
        Status = status;
        Code = code;
        TraceId = traceId;
        ErrorData = data;
    }

    /// <summary>The reference was already used: look up the original payment instead of paying again.</summary>
    public bool IsDuplicate => Code == "DUPLICATE_TRANSACTION";
    /// <summary>The credentials were rejected.</summary>
    public bool IsAuthentication => Status == 401;
    /// <summary>5xx, 429 or no response: the outcome of a payment POST is unknown.</summary>
    public bool IsRetryable => Status == 0 || Status == 429 || Status >= 500;
}

/// <summary>No response was received. For a payment POST the outcome is unknown: look the payment up by reference before sending it again.</summary>
public sealed class SungakoPayTransportException : SungakoPayException
{
    /// <summary>Creates a transport error.</summary>
    public SungakoPayTransportException(string message, Exception? inner = null) : base(0, "TRANSPORT_ERROR", message, null, null, inner) { }
}

/// <summary>WaitForFinalAsync ran out of time. The payment is still in progress, not failed.</summary>
public sealed class TransactionNotFinalException : Exception
{
    /// <summary>The last state seen.</summary>
    public Generated.TransactionResponse? LastTransaction { get; }
    /// <summary>Creates the exception.</summary>
    public TransactionNotFinalException(Generated.TransactionResponse? last)
        : base(last is null ? "SungakoPay: transaction is not final yet." : $"SungakoPay: transaction {last.Id} is still {last.Status}.")
        => LastTransaction = last;
}

/// <summary>The webhook is missing headers, too old, or not signed with your secret. Respond 400.</summary>
public sealed class WebhookVerificationException : Exception
{
    /// <summary>Creates the exception.</summary>
    public WebhookVerificationException(string message) : base(message) { }
}

/// <summary>Request signing.</summary>
public static class Signing
{
    internal static string HmacHex(byte[] secret, byte[] message)
    {
        using var h = new HMACSHA256(secret);
        return Convert.ToHexString(h.ComputeHash(message)).ToLowerInvariant();
    }

    /// <summary>METHOD\nPATH\nTIMESTAMP\nNONCE\nBODY. PATH includes /v1.0.0, no query string.</summary>
    public static byte[] CanonicalRequest(string method, string path, string timestamp, string nonce, byte[] body)
    {
        var head = Encoding.UTF8.GetBytes($"{method.ToUpperInvariant()}\n{path}\n{timestamp}\n{nonce}\n");
        return head.Concat(body).ToArray();
    }

    /// <summary>Lowercase hex HMAC-SHA256 of the canonical request.</summary>
    public static string Sign(string secret, byte[] canonical) => HmacHex(Encoding.UTF8.GetBytes(secret), canonical);

    /// <summary>Headers for one request. Never reuse them: the API rejects a reused nonce.</summary>
    public static Dictionary<string, string> SignedHeaders(string apiKey, string apiSecret, string method, string path, byte[] body)
    {
        var ts = DateTimeOffset.UtcNow.ToUnixTimeSeconds().ToString(CultureInfo.InvariantCulture);
        var nonce = Guid.NewGuid().ToString();
        return new Dictionary<string, string>
        {
            ["X-Api-Key"] = apiKey,
            ["X-Timestamp"] = ts,
            ["X-Nonce"] = nonce,
            ["X-Signature"] = Sign(apiSecret, CanonicalRequest(method, path, ts, nonce, body)),
        };
    }

    /// <summary>Fails fast when a key is used against another environment's host. The API enforces this too (401).</summary>
    public static void CheckKeyEnvironment(string apiKey, string host)
    {
        string? hostEnv = host.ToLowerInvariant() switch
        {
            "api.sungakopay.com" => "production",
            "sandbox.sungakopay.com" => "sandbox",
            "api-development.sungakopay.com" => "development",
            _ => null,
        };
        string? keyEnv = apiKey.StartsWith("an_prod_", StringComparison.Ordinal) ? "production"
            : apiKey.StartsWith("an_sbox_", StringComparison.Ordinal) ? "sandbox" : null;
        if (hostEnv is null || keyEnv is null || (keyEnv == "production") == (hostEnv == "production")) return;
        throw new ArgumentException($"SungakoPay: this is a {keyEnv} API key, but the client is set to {hostEnv} ({host}). A key only works in the environment it was created in.");
    }
}

/// <summary>
/// Webhook verification. A valid signature proves SungakoPay sent the event, not
/// that it is new: deduplicate by event id and confirm the transaction with
/// Transactions.GetAsync before fulfilling an order.
/// </summary>
public static class Webhooks
{
    /// <summary>Header names.</summary>
    public const string HeaderEventId = "SungakoPay-Event-Id", HeaderEvent = "SungakoPay-Event",
        HeaderTimestamp = "SungakoPay-Timestamp", HeaderSignature = "SungakoPay-Signature";

    /// <summary>The SungakoPay-Signature value for a payload. Useful for testing your handler.</summary>
    public static string Sign(string secret, long timestamp, byte[] payload) =>
        "v1=" + Signing.HmacHex(Encoding.UTF8.GetBytes(secret), Encoding.UTF8.GetBytes($"{timestamp}.").Concat(payload).ToArray());

    /// <summary>
    /// Verifies a delivery and returns the decoded event. Pass the raw body exactly
    /// as received (ASP.NET Core: read Request.Body before any model binding).
    /// During a secret rotation pass both secrets.
    /// </summary>
    public static JsonElement Verify(byte[] payload, string? timestampHeader, string? signatureHeader, IEnumerable<string> secrets,
        long toleranceSeconds = 300, long? now = null)
    {
        if (string.IsNullOrEmpty(timestampHeader) || string.IsNullOrEmpty(signatureHeader))
            throw new WebhookVerificationException("Missing SungakoPay-Timestamp or SungakoPay-Signature header.");
        if (timestampHeader.Length > 18 || !timestampHeader.All(char.IsAsciiDigit))
            throw new WebhookVerificationException("Invalid SungakoPay-Timestamp header.");
        var ts = long.Parse(timestampHeader, CultureInfo.InvariantCulture);
        var current = now ?? DateTimeOffset.UtcNow.ToUnixTimeSeconds();
        if (toleranceSeconds > 0 && Math.Abs(current - ts) > toleranceSeconds)
            throw new WebhookVerificationException("Webhook timestamp is outside the tolerance.");
        var candidates = signatureHeader.Split(',').Select(c => Encoding.UTF8.GetBytes(c.Trim())).ToList();
        foreach (var secret in secrets.Where(s => !string.IsNullOrEmpty(s)))
        {
            var expected = Encoding.UTF8.GetBytes(Sign(secret, ts, payload));
            if (!candidates.Any(c => CryptographicOperations.FixedTimeEquals(expected, c))) continue;
            JsonElement ev;
            try { ev = JsonDocument.Parse(payload).RootElement.Clone(); }
            catch (JsonException) { throw new WebhookVerificationException("Webhook body is not JSON."); }
            if (ev.ValueKind != JsonValueKind.Object) throw new WebhookVerificationException("Webhook body is not a JSON object.");
            return ev;
        }
        throw new WebhookVerificationException("Webhook signature does not match.");
    }
}
