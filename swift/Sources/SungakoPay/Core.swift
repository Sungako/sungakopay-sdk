// Copyright 2026 Sungako Technologies
// SPDX-License-Identifier: Apache-2.0

#if os(iOS) || os(tvOS) || os(watchOS) || os(visionOS)
#error("SungakoPay's Swift SDK is server-side only: the API secret can move money and must never ship in an app. Call your own backend from the app instead.")
#endif

import Foundation
#if canImport(CryptoKit)
import CryptoKit
#else
import Crypto
#endif

/// This SDK's version.
public let sdkVersion = "0.2.1"

/// Every failure the SDK reports.
public enum SungakoPayError: Error, CustomStringConvertible, Sendable {
    /// The API answered with an error. Handle by `code`; log `traceId`.
    case api(status: Int, code: String, message: String, traceId: String?, data: JSONValue?)
    /// No response was received. For a payment POST the outcome is unknown:
    /// look the payment up by reference before sending it again.
    case transport(String)
    /// The SDK was called incorrectly.
    case invalidArgument(String)
    /// `waitForFinal` ran out of time. The payment is still in progress, not failed.
    case notFinal(TransactionResponse?)
    /// The webhook is missing headers, too old, or not signed with your secret. Respond 400.
    case webhookVerification(String)

    /// HTTP status, 0 when no response was received.
    public var status: Int { if case let .api(s, _, _, _, _) = self { return s }; return 0 }
    public var code: String {
        switch self {
        case let .api(_, c, _, _, _): return c
        case .transport: return "TRANSPORT_ERROR"
        default: return ""
        }
    }
    /// The reference was already used: look up the original payment instead of paying again.
    public var isDuplicate: Bool { code == "DUPLICATE_TRANSACTION" }
    public var isAuthentication: Bool { status == 401 }
    /// 5xx, 429 or no response: the outcome of a payment POST is unknown.
    public var isRetryable: Bool {
        switch self {
        case .transport: return true
        case let .api(s, _, _, _, _): return s == 429 || s >= 500
        default: return false
        }
    }

    public var description: String {
        switch self {
        case let .api(_, _, m, t?, _): return "\(m) (trace \(t))"
        case let .api(_, _, m, nil, _): return m
        case let .transport(m), let .invalidArgument(m), let .webhookVerification(m): return m
        case let .notFinal(t?): return "SungakoPay: transaction \(t.id) is still \(t.status)."
        case .notFinal(nil): return "SungakoPay: transaction is not final yet."
        }
    }
}

/// Any JSON value, for fields the contract leaves open.
public enum JSONValue: Codable, Sendable, Equatable {
    case null, bool(Bool), string(String), number(String), array([JSONValue]), object([String: JSONValue])

    public init(from decoder: Decoder) throws {
        let c = try decoder.singleValueContainer()
        if c.decodeNil() { self = .null }
        else if let b = try? c.decode(Bool.self) { self = .bool(b) }
        else if let i = try? c.decode(Int64.self) { self = .number(String(i)) }
        // Non-integer numbers are kept as their decimal text, never as Double.
        else if let d = try? c.decode(Decimal.self) { self = .number("\(d)") }
        else if let s = try? c.decode(String.self) { self = .string(s) }
        else if let a = try? c.decode([JSONValue].self) { self = .array(a) }
        else { self = .object(try c.decode([String: JSONValue].self)) }
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.singleValueContainer()
        switch self {
        case .null: try c.encodeNil()
        case let .bool(b): try c.encode(b)
        case let .string(s): try c.encode(s)
        case let .number(n): try c.encode(Decimal(string: n) ?? 0)
        case let .array(a): try c.encode(a)
        case let .object(o): try c.encode(o)
        }
    }
}

func hmacHex(_ secret: Data, _ message: Data) -> String {
    let mac = HMAC<SHA256>.authenticationCode(for: message, using: SymmetricKey(data: secret))
    return mac.map { String(format: "%02x", $0) }.joined()
}

/// Request signing.
public enum Signing {
    /// `METHOD\nPATH\nTIMESTAMP\nNONCE\nBODY`. PATH includes /v1.0.0, no query string.
    public static func canonicalRequest(method: String, path: String, timestamp: String, nonce: String, body: Data) -> Data {
        Data("\(method.uppercased())\n\(path)\n\(timestamp)\n\(nonce)\n".utf8) + body
    }

    /// Lowercase hex HMAC-SHA256 of the canonical request.
    public static func sign(secret: String, canonical: Data) -> String { hmacHex(Data(secret.utf8), canonical) }

    /// Headers for one request. Never reuse them: the API rejects a reused nonce.
    public static func signedHeaders(apiKey: String, apiSecret: String, method: String, path: String, body: Data) -> [String: String] {
        let ts = String(Int(Date().timeIntervalSince1970))
        let nonce = UUID().uuidString.lowercased()
        return [
            "X-Api-Key": apiKey, "X-Timestamp": ts, "X-Nonce": nonce,
            "X-Signature": sign(secret: apiSecret, canonical: canonicalRequest(method: method, path: path, timestamp: ts, nonce: nonce, body: body)),
        ]
    }

    /// Fails fast when a key is used against another environment's host.
    /// The API enforces this too (401). Keys start an_prod_ or an_sbox_.
    public static func checkKeyEnvironment(apiKey: String, host: String) throws {
        let hostEnv: String? = ["api.sungakopay.com": "production", "sandbox.sungakopay.com": "sandbox",
                                "api-development.sungakopay.com": "development"][host.lowercased()]
        let keyEnv: String? = apiKey.hasPrefix("an_prod_") ? "production" : apiKey.hasPrefix("an_sbox_") ? "sandbox" : nil
        guard let h = hostEnv, let k = keyEnv, (k == "production") != (h == "production") else { return }
        throw SungakoPayError.invalidArgument("SungakoPay: this is a \(k) API key, but the client is set to \(h) (\(host)). A key only works in the environment it was created in.")
    }
}

/// Webhook verification. A valid signature proves SungakoPay sent the event,
/// not that it is new: deduplicate by event id and confirm the transaction
/// with `transactions.get` before fulfilling an order.
public enum Webhook {
    public static let headerEventId = "SungakoPay-Event-Id"
    public static let headerEvent = "SungakoPay-Event"
    public static let headerTimestamp = "SungakoPay-Timestamp"
    public static let headerSignature = "SungakoPay-Signature"

    /// The SungakoPay-Signature value for a payload. Useful for testing your handler.
    public static func sign(secret: String, timestamp: Int64, payload: Data) -> String {
        "v1=" + hmacHex(Data(secret.utf8), Data("\(timestamp).".utf8) + payload)
    }

    private static func constantTimeEqual(_ a: Data, _ b: Data) -> Bool {
        guard a.count == b.count else { return false }
        return zip(a, b).reduce(0) { $0 | ($1.0 ^ $1.1) } == 0
    }

    /// Verifies a delivery and returns the raw event JSON as a dictionary.
    /// Pass the raw body exactly as received. During a secret rotation pass both secrets.
    public static func verify(payload: Data, timestamp: String?, signature: String?, secrets: [String],
                              tolerance: Int64 = 300, now: Int64? = nil) throws -> [String: JSONValue] {
        guard let tsRaw = timestamp, !tsRaw.isEmpty, let sig = signature, !sig.isEmpty else {
            throw SungakoPayError.webhookVerification("Missing SungakoPay-Timestamp or SungakoPay-Signature header.")
        }
        guard tsRaw.count <= 18, tsRaw.allSatisfy({ $0.isASCII && $0.isNumber }), let ts = Int64(tsRaw) else {
            throw SungakoPayError.webhookVerification("Invalid SungakoPay-Timestamp header.")
        }
        let current = now ?? Int64(Date().timeIntervalSince1970)
        if tolerance > 0 && abs(current - ts) > tolerance {
            throw SungakoPayError.webhookVerification("Webhook timestamp is outside the tolerance.")
        }
        let candidates = sig.split(separator: ",").map { Data($0.trimmingCharacters(in: .whitespaces).utf8) }
        for secret in secrets where !secret.isEmpty {
            let expected = Data(sign(secret: secret, timestamp: ts, payload: payload).utf8)
            guard candidates.contains(where: { constantTimeEqual($0, expected) }) else { continue }
            guard let value = try? JSONDecoder().decode(JSONValue.self, from: payload) else {
                throw SungakoPayError.webhookVerification("Webhook body is not JSON.")
            }
            guard case let .object(event) = value else {
                throw SungakoPayError.webhookVerification("Webhook body is not a JSON object.")
            }
            return event
        }
        throw SungakoPayError.webhookVerification("Webhook signature does not match.")
    }
}
