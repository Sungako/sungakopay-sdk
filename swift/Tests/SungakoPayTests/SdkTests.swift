import Foundation
import XCTest
@testable import SungakoPay

final class Fake: Transport, @unchecked Sendable {
    var replies: [(Int, String)]
    var seen: [(String, URL, [String: String], Data?)] = []
    init(_ replies: [(Int, String)]) { self.replies = replies }
    func send(method: String, url: URL, headers: [String: String], body: Data?, timeout: TimeInterval) async throws -> (status: Int, headers: [String: String], body: Data) {
        seen.append((method, url, headers, body))
        let (s, b) = replies.removeFirst()
        if s == 0 { throw SungakoPayError.transport("connection reset") }
        return (s, [:], Data(b.utf8))
    }
}

final class SdkTests: XCTestCase {
    func vectors() throws -> [String: Any] {
        let url = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("../../../openapi/sdk-conformance.json").standardized
        return try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as! [String: Any]
    }

    func testRequestSigningMatchesTheServer() throws {
        for v in try vectors()["requestSigning"] as! [[String: Any]] {
            let s = { (k: String) in v[k] as! String }
            let canonical = Signing.canonicalRequest(method: s("method"), path: s("path"), timestamp: s("timestamp"), nonce: s("nonce"), body: Data(s("body").utf8))
            XCTAssertEqual(String(decoding: canonical, as: UTF8.self), s("canonicalRequest"))
            XCTAssertEqual(Signing.sign(secret: s("secret"), canonical: canonical), s("expectedSignature"), s("name"))
        }
    }

    func testWebhookVectors() throws {
        for v in try vectors()["webhookSignature"] as! [[String: Any]] {
            let ts = (v["timestamp"] as! NSNumber).int64Value
            let ok = (try? Webhook.verify(payload: Data((v["body"] as! String).utf8), timestamp: String(ts), signature: v["signatureHeader"] as? String,
                                          secrets: [v["secret"] as! String], now: ts)) != nil
            XCTAssertEqual(ok, v["valid"] as! Bool, v["name"] as! String)
        }
    }

    func testWebhookToleranceAndRotation() throws {
        let body = Data(#"{"id":"evt_1"}"#.utf8)
        let sig = Webhook.sign(secret: "whsec", timestamp: 1000, payload: body)
        XCTAssertEqual(try Webhook.verify(payload: body, timestamp: "1000", signature: sig, secrets: ["old", "whsec"], now: 1000)["id"], .string("evt_1"))
        XCTAssertThrowsError(try Webhook.verify(payload: body, timestamp: "1000", signature: sig, secrets: ["whsec"], now: 1301))
        XCTAssertThrowsError(try Webhook.verify(payload: body, timestamp: nil, signature: sig, secrets: ["whsec"], now: 1000))
    }

    func client(_ f: Fake) throws -> SungakoPay { try SungakoPay(apiKey: "an_sbox_key", apiSecret: "ak_sbox_secret", transport: f) }
    func tx(_ status: String, _ ref: String = "INV-1") -> String { #"{"id":"tx1","status":"\#(status)","amount":"250.00","reference":"\#(ref)","paymentRail":{"id":3}}"# }

    func testCollectSignsAndSendsStringAmount() async throws {
        let f = Fake([(201, #"{"data":\#(tx("pending"))}"#)])
        let t = try await client(f).transactions.collect(CollectionRequest(amount: "250.00", currencyCode: "ZMW", partyIdentifier: "260977123456", paymentRailId: 3, reference: "INV-1"))
        XCTAssertEqual(t.status, "pending")
        let (method, url, headers, body) = f.seen[0]
        XCTAssertEqual(method, "POST")
        XCTAssertEqual(url.absoluteString, "https://sandbox.sungakopay.com/v1.0.0/transactions/collection")
        let json = String(decoding: body!, as: UTF8.self)
        XCTAssertTrue(json.contains(#""amount":"250.00""#), json)
        XCTAssertFalse(json.contains("description"), json)
        let canonical = Signing.canonicalRequest(method: "POST", path: "/v1.0.0/transactions/collection", timestamp: headers["X-Timestamp"]!, nonce: headers["X-Nonce"]!, body: body!)
        XCTAssertEqual(headers["X-Signature"], Signing.sign(secret: "ak_sbox_secret", canonical: canonical))
    }

    func testPaymentPostsAreNeverRetried() async throws {
        let f = Fake([(503, #"{"code":"UNAVAILABLE","message":"down"}"#), (201, "{}")])
        do {
            _ = try await client(f).transactions.collect(CollectionRequest(amount: "1.00"))
            XCTFail("expected error")
        } catch let e as SungakoPayError {
            XCTAssertTrue(e.isRetryable)
        }
        XCTAssertEqual(f.seen.count, 1)
    }

    func testGetsRetryWithAFreshNonce() async throws {
        let f = Fake([(0, ""), (200, #"{"data":\#(tx("successful"))}"#)])
        let t = try await client(f).transactions.get("tx1")
        XCTAssertEqual(t.status, "successful")
        XCTAssertEqual(f.seen.count, 2)
        XCTAssertNotEqual(f.seen[0].2["X-Nonce"], f.seen[1].2["X-Nonce"])
    }

    func testApiErrorsCarryCodeAndTrace() async throws {
        let f = Fake([(409, #"{"code":"DUPLICATE_TRANSACTION","message":"dup","traceId":"t1"}"#)])
        do {
            _ = try await client(f).transactions.collect(CollectionRequest())
            XCTFail("expected error")
        } catch let e as SungakoPayError {
            XCTAssertTrue(e.isDuplicate)
            XCTAssertEqual(e.description, "dup (trace t1)")
        }
    }

    func testFindByReferenceMatchesLikeTheServer() async throws {
        let f = Fake([(200, #"{"data":[\#(tx("pending", "INV-10")),\#(tx("pending"))],"meta":{"pagination":{"page":1}}}"#)])
        let found = try await client(f).transactions.findByReference(" inv-1 ")
        XCTAssertEqual(found?.reference, "INV-1")
        XCTAssertTrue(f.seen[0].1.absoluteString.contains("reference=%20inv-1%20"))
    }

    func testMissingFieldsDoNotFailDecoding() async throws {
        let f = Fake([(201, #"{"data":{"id":"tx9"}}"#)])
        let t = try await client(f).transactions.collect(CollectionRequest())
        XCTAssertEqual(t.id, "tx9")
    }

    func testKeyMustMatchEnvironment() {
        XCTAssertThrowsError(try SungakoPay(apiKey: "an_prod_x", apiSecret: "s", environment: .sandbox))
        XCTAssertThrowsError(try SungakoPay(apiKey: "an_sbox_x", apiSecret: "s", environment: .production))
        XCTAssertThrowsError(try SungakoPay(apiKey: "", apiSecret: "s"))
        XCTAssertNoThrow(try SungakoPay(apiKey: "an_sbox_x", apiSecret: "s"))
    }

    func testPathParametersAreEncoded() async throws {
        let f = Fake([(200, #"{"data":\#(tx("pending"))}"#)])
        _ = try await client(f).transactions.get("a/../b")
        XCTAssertTrue(f.seen[0].1.absoluteString.hasSuffix("/transactions/a%2F..%2Fb"))
    }
}
