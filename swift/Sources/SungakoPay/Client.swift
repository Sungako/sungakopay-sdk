// Copyright 2026 Sungako Technologies
// SPDX-License-Identifier: Apache-2.0

import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// Sends one HTTP request. Replace it in tests or to use your own HTTP client
/// (for example AsyncHTTPClient on Vapor). Throw `SungakoPayError.transport`
/// when no response was received.
public protocol Transport: Sendable {
    func send(method: String, url: URL, headers: [String: String], body: Data?, timeout: TimeInterval) async throws -> (status: Int, headers: [String: String], body: Data)
}

/// The default transport: URLSession, redirects not followed.
public final class URLSessionTransport: NSObject, Transport, URLSessionTaskDelegate, @unchecked Sendable {
    private lazy var session = URLSession(configuration: .ephemeral, delegate: self, delegateQueue: nil)

    public func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                           newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil)
    }

    public func send(method: String, url: URL, headers: [String: String], body: Data?, timeout: TimeInterval) async throws -> (status: Int, headers: [String: String], body: Data) {
        var req = URLRequest(url: url, timeoutInterval: timeout)
        req.httpMethod = method
        req.httpBody = body
        for (k, v) in headers { req.setValue(v, forHTTPHeaderField: k) }
        let session = self.session
        do {
            let (data, resp): (Data, URLResponse) = try await withCheckedThrowingContinuation { cont in
                session.dataTask(with: req) { d, r, e in
                    if let e = e { cont.resume(throwing: e) } else { cont.resume(returning: (d ?? Data(), r!)) }
                }.resume()
            }
            guard let http = resp as? HTTPURLResponse else { throw SungakoPayError.transport("SungakoPay: not an HTTP response") }
            var h: [String: String] = [:]
            for (k, v) in http.allHeaderFields { h[String(describing: k).lowercased()] = String(describing: v) }
            return (http.statusCode, h, data)
        } catch let e as SungakoPayError {
            throw e
        } catch {
            throw SungakoPayError.transport("SungakoPay: request failed: \(error.localizedDescription)")
        }
    }
}

/// Where requests go.
public enum Environment: Sendable {
    /// Simulated payment rails. No real money moves.
    case sandbox
    /// Real money.
    case production

    public var baseURL: String {
        switch self {
        case .sandbox: return "https://sandbox.sungakopay.com/v1.0.0"
        case .production: return "https://api.sungakopay.com/v1.0.0"
        }
    }
}

/// One page of a list.
public struct Page<T: Sendable>: Sendable {
    public let items: [T]
    public let pagination: Pagination
}

private struct Envelope<T: Decodable>: Decodable {
    let data: T?
    let meta: PaginationMeta?
}

private struct ErrorBody: Decodable {
    let code: String?
    let message: String?
    let traceId: String?
    let data: JSONValue?
}

/// SungakoPay Partner API client. Use it only on a server you control: the
/// API secret can move money. The SDK adds no payment rules of its own.
public final class SungakoPay: Sendable {
    private let apiKey: String
    private let apiSecret: String
    private let base: String
    private let basePath: String
    private let maxRetries: Int
    private let timeout: TimeInterval
    private let userAgent: String
    private let transport: Transport

    public init(apiKey: String, apiSecret: String, environment: Environment = .sandbox, baseURL: String? = nil,
                maxRetries: Int = 2, timeout: TimeInterval = 30, appInfo: String? = nil,
                transport: Transport = URLSessionTransport()) throws {
        guard !apiKey.isEmpty, !apiSecret.isEmpty else { throw SungakoPayError.invalidArgument("SungakoPay: apiKey and apiSecret are required.") }
        var b = baseURL ?? environment.baseURL
        while b.hasSuffix("/") { b.removeLast() }
        guard let url = URL(string: b), let scheme = url.scheme, ["http", "https"].contains(scheme) else {
            throw SungakoPayError.invalidArgument("SungakoPay: base URL must be http(s)")
        }
        try Signing.checkKeyEnvironment(apiKey: apiKey, host: url.host ?? "")
        self.apiKey = apiKey
        self.apiSecret = apiSecret
        self.base = b
        self.basePath = url.path.hasSuffix("/") ? String(url.path.dropLast()) : url.path
        self.maxRetries = maxRetries
        self.timeout = timeout
        self.userAgent = "sungakopay-swift/\(sdkVersion)" + (appInfo.map { " \($0)" } ?? "")
        self.transport = transport
    }

    public var transactions: Transactions { Transactions(c: self) }
    public var paymentRails: PaymentRails { PaymentRails(c: self) }

    static func encode(_ s: String) -> String {
        var allowed = CharacterSet.alphanumerics
        allowed.insert(charactersIn: "-._~")
        return s.addingPercentEncoding(withAllowedCharacters: allowed) ?? s
    }

    /// Calls any operation in the contract by its operationId and returns the
    /// raw response body (the envelope `{success, code, message, traceId, data, meta}`).
    public func request(_ operationId: String, path: [String: String] = [:], query: [(String, String?)] = [],
                        body: (any Encodable)? = nil) async throws -> Data {
        guard let op = operations[operationId] else { throw SungakoPayError.invalidArgument("SungakoPay: unknown operation \(operationId).") }
        var relative = op.path
        for name in op.pathParams {
            guard let v = path[name], !v.isEmpty else {
                throw SungakoPayError.invalidArgument("SungakoPay: \(operationId) needs path parameter \"\(name)\".")
            }
            relative = relative.replacingOccurrences(of: "{\(name)}", with: Self.encode(v))
        }
        let qs = query.compactMap { k, v in v.map { "\(Self.encode(k))=\(Self.encode($0))" } }.joined(separator: "&")
        guard let url = URL(string: base + relative + (qs.isEmpty ? "" : "?\(qs)")) else { throw SungakoPayError.invalidArgument("SungakoPay: bad URL") }
        let data: Data? = try body.map {
            let enc = JSONEncoder()
            enc.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
            return try enc.encode($0)
        }
        let retries = op.method == "GET" ? maxRetries : 0
        var attempt = 0
        while true {
            // Signed per attempt: the API rejects a reused nonce.
            var headers = Signing.signedHeaders(apiKey: apiKey, apiSecret: apiSecret, method: op.method, path: basePath + relative, body: data ?? Data())
            headers["Accept"] = "application/json"
            headers["User-Agent"] = userAgent
            if data != nil { headers["Content-Type"] = "application/json" }
            let resp: (status: Int, headers: [String: String], body: Data)
            do {
                resp = try await transport.send(method: op.method, url: url, headers: headers, body: data, timeout: timeout)
            } catch let e as SungakoPayError where e.isRetryable && attempt < retries {
                try await Task.sleep(nanoseconds: Self.backoff(attempt, nil))
                attempt += 1
                continue
            }
            if attempt < retries && [429, 502, 503, 504].contains(resp.status) {
                try await Task.sleep(nanoseconds: Self.backoff(attempt, resp.headers["retry-after"]))
                attempt += 1
                continue
            }
            if !(200..<300).contains(resp.status) {
                let e = try? JSONDecoder().decode(ErrorBody.self, from: resp.body)
                throw SungakoPayError.api(status: resp.status, code: e?.code ?? "HTTP_\(resp.status)", message: e?.message ?? "HTTP \(resp.status)",
                                          traceId: e?.traceId, data: e?.data)
            }
            return resp.body
        }
    }

    private static func backoff(_ attempt: Int, _ retryAfter: String?) -> UInt64 {
        if let s = retryAfter.flatMap({ UInt64($0.trimmingCharacters(in: .whitespaces)) }), s <= 60 { return s * 1_000_000_000 }
        let baseMs = UInt64(min(500 << min(attempt, 4), 8000))
        return (baseMs / 2 + UInt64.random(in: 0...(baseMs / 2))) * 1_000_000
    }

    func decode<T: Decodable>(_ raw: Data, status: Int = 200) throws -> Envelope2<T> {
        do {
            let env = try JSONDecoder().decode(Envelope<T>.self, from: raw)
            return Envelope2(data: env.data, pagination: env.meta?.pagination)
        } catch {
            throw SungakoPayError.api(status: status, code: "INVALID_RESPONSE", message: "SungakoPay: unexpected response shape: \(error)", traceId: nil, data: nil)
        }
    }

    func data<T: Decodable>(_ op: String, path: [String: String] = [:], query: [(String, String?)] = [], body: (any Encodable)? = nil) async throws -> T {
        let env: Envelope2<T> = try decode(try await request(op, path: path, query: query, body: body))
        guard let d = env.data else {
            throw SungakoPayError.api(status: 200, code: "INVALID_RESPONSE", message: "SungakoPay: response has no data.", traceId: nil, data: nil)
        }
        return d
    }
}

struct Envelope2<T> {
    let data: T?
    let pagination: Pagination?
}

/// Collections, disbursements, refunds and lookups.
public struct Transactions: Sendable {
    let c: SungakoPay

    /// Requests a payment from a customer. Usually returns status "pending":
    /// wait for a webhook or poll `get`. Never retried automatically: after a
    /// timeout use `findByReference` before sending again with the same reference.
    public func collect(_ request: CollectionRequest) async throws -> TransactionResponse {
        try await c.data("createCollection", body: request)
    }

    /// Sends money from your merchant balance. Never retried automatically.
    public func disburse(_ request: DisburseOrCollectRequest) async throws -> TransactionResponse {
        try await c.data("createDisbursement", body: request)
    }

    /// Refunds all (omit amount) or part of a successful collection.
    public func refund(_ request: RefundRequest) async throws -> TransactionResponse {
        try await c.data("createRefund", body: request)
    }

    public func refundSummary(_ sourceTransactionId: String) async throws -> RefundSummary {
        try await c.data("getRefundSummary", path: ["sourceId": sourceTransactionId])
    }

    /// Current, authoritative state of a transaction.
    public func get(_ id: String) async throws -> TransactionResponse {
        try await c.data("getTransaction", path: ["id": id])
    }

    public func list(page: Int? = nil, limit: Int? = nil, sortBy: String? = nil, order: String? = nil, reference: String? = nil) async throws -> Page<TransactionResponse> {
        let raw = try await c.request("listTransactions", query: [("page", page.map(String.init)), ("limit", limit.map(String.init)),
                                                                   ("sortBy", sortBy), ("order", order), ("reference", reference)])
        let env: Envelope2<[TransactionResponse]> = try c.decode(raw)
        return Page(items: env.data ?? [], pagination: env.pagination ?? Pagination())
    }

    /// The API's uniqueness rule for references: lower(trim(reference)).
    private static func normalize(_ r: String) -> String { r.trimmingCharacters(in: CharacterSet(charactersIn: " ")).lowercased() }

    /// The transaction created with `reference`, or nil if none exists (the
    /// payment was not created). Use it after an ambiguous outcome instead of
    /// sending a new payment. If the lookup itself fails, retry the lookup; do
    /// not resend the payment until a lookup succeeds.
    public func findByReference(_ reference: String) async throws -> TransactionResponse? {
        guard !reference.trimmingCharacters(in: .whitespaces).isEmpty else { throw SungakoPayError.invalidArgument("SungakoPay: reference is required.") }
        let want = Self.normalize(reference)
        return try await list(limit: 10, reference: reference).items.first { Self.normalize($0.reference) == want }
    }

    /// Polls `get` until the transaction is successful or failed, with
    /// exponential backoff, for at most `timeout` seconds. Throws
    /// `.notFinal` with the last state when time runs out: the payment is
    /// still in progress, not failed. Prefer webhooks in production.
    public func waitForFinal(_ id: String, timeout: TimeInterval = 600) async throws -> TransactionResponse {
        let deadline = Date().addingTimeInterval(timeout)
        var interval: TimeInterval = 2
        var last: TransactionResponse?
        while true {
            do {
                let t = try await get(id)
                last = t
                if t.status == "successful" || t.status == "failed" { return t }
            } catch let e as SungakoPayError where e.isRetryable {}
            let remaining = deadline.timeIntervalSinceNow
            if remaining <= 0 { throw SungakoPayError.notFinal(last) }
            try await Task.sleep(nanoseconds: UInt64(min(interval, remaining) * 1_000_000_000))
            interval = min(interval * 2, 30)
        }
    }
}

/// Payment channels your credentials may use.
public struct PaymentRails: Sendable {
    let c: SungakoPay

    /// category: "mobile_money", "card", "wallet" or "bank". Pass the id as paymentRailId.
    public func list(category: String? = nil) async throws -> [PaymentRail] {
        try await c.data("listPaymentRails", query: [("category", category)])
    }

    public func get(_ id: Int64) async throws -> PaymentRail {
        try await c.data("getPaymentRail", path: ["id": String(id)])
    }
}
