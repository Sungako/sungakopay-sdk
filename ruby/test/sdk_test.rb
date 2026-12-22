# frozen_string_literal: true

require "minitest/autorun"
require_relative "../lib/sungakopay"

class SdkTest < Minitest::Test
  VECTORS = JSON.parse(File.read(File.expand_path("../../openapi/sdk-conformance.json", __dir__)))

  def test_request_signing_matches_the_server
    VECTORS["requestSigning"].each do |v|
      canonical = SungakoPay::Signing.canonical_request(v["method"], v["path"], v["timestamp"], v["nonce"], v["body"])
      assert_equal v["canonicalRequest"].b, canonical
      assert_equal v["expectedSignature"], SungakoPay::Signing.sign(v["secret"], canonical), v["name"]
    end
  end

  def test_webhook_vectors
    VECTORS["webhookSignature"].each do |v|
      ok = begin
        SungakoPay::Webhook.verify(v["body"], timestamp: v["timestamp"].to_s, signature: v["signatureHeader"], secrets: v["secret"], now: v["timestamp"])
        true
      rescue SungakoPay::WebhookVerificationError
        false
      end
      assert_equal v["valid"], ok, v["name"]
    end
  end

  def test_webhook_tolerance_and_rotation
    body = '{"id":"evt_1"}'
    sig = SungakoPay::Webhook.sign("whsec", 1000, body)
    assert_equal "evt_1", SungakoPay::Webhook.verify(body, timestamp: "1000", signature: sig, secrets: %w[old whsec], now: 1000)["id"]
    assert_raises(SungakoPay::WebhookVerificationError) { SungakoPay::Webhook.verify(body, timestamp: "1000", signature: sig, secrets: "whsec", now: 1301) }
    assert_raises(SungakoPay::WebhookVerificationError) { SungakoPay::Webhook.verify(body, timestamp: nil, signature: sig, secrets: "whsec", now: 1000) }
  end

  class Fake
    attr_reader :seen

    def initialize(*replies)
      @replies = replies
      @seen = []
    end

    def call(method, url, headers, body, _timeout)
      @seen << [method, url, headers, body]
      status, payload = @replies.shift
      raise SungakoPay::TransportError, "connection reset" if status.zero?

      [status, {}, payload]
    end
  end

  def client(fake) = SungakoPay::Client.new(api_key: "an_sbox_key", api_secret: "ak_sbox_secret", transport: fake)

  def tx(status, reference = "INV-1") = { "id" => "tx1", "status" => status, "amount" => "250.00", "reference" => reference }

  def test_collect_signs_and_sends_string_amount
    fake = Fake.new([201, JSON.generate(data: tx("pending"))])
    t = client(fake).transactions.collect(amount: "250.00", currencyCode: "ZMW", paymentRailId: 3, partyIdentifier: "260977123456", reference: "INV-1")
    assert_equal "pending", t["status"]
    method, url, headers, body = fake.seen[0]
    assert_equal ["POST", "https://sandbox.sungakopay.com/v1.0.0/transactions/collection"], [method, url]
    assert_includes body, '"amount":"250.00"'
    canonical = SungakoPay::Signing.canonical_request("POST", "/v1.0.0/transactions/collection", headers["X-Timestamp"], headers["X-Nonce"], body)
    assert_equal SungakoPay::Signing.sign("ak_sbox_secret", canonical), headers["X-Signature"]
  end

  def test_float_amounts_are_rejected
    assert_raises(TypeError) { client(Fake.new).transactions.collect(amount: 250.0, reference: "x") }
  end

  def test_payment_posts_are_never_retried
    fake = Fake.new([503, '{"code":"UNAVAILABLE","message":"down"}'], [201, "{}"])
    e = assert_raises(SungakoPay::Error) { client(fake).transactions.collect(amount: "1.00") }
    assert e.retryable?
    assert_equal 1, fake.seen.size
  end

  def test_gets_retry_with_a_fresh_nonce
    fake = Fake.new([0, ""], [200, JSON.generate(data: tx("successful"))])
    assert_equal "successful", client(fake).transactions.get("tx1")["status"]
    assert_equal 2, fake.seen.size
    refute_equal fake.seen[0][2]["X-Nonce"], fake.seen[1][2]["X-Nonce"]
  end

  def test_api_errors_carry_code_and_trace
    fake = Fake.new([409, '{"code":"DUPLICATE_TRANSACTION","message":"dup","traceId":"t1"}'])
    e = assert_raises(SungakoPay::Error) { client(fake).transactions.collect(amount: "1.00") }
    assert e.duplicate?
    assert_equal "dup (trace t1)", e.message
  end

  def test_find_by_reference_matches_like_the_server
    fake = Fake.new([200, JSON.generate(data: [tx("pending", "INV-10"), tx("pending")], meta: { pagination: { page: 1 } })])
    assert_equal "INV-1", client(fake).transactions.find_by_reference(" inv-1 ")["reference"]
    assert_includes fake.seen[0][1], "reference=%20inv-1%20"
  end

  def test_key_must_match_environment
    assert_raises(ArgumentError) { SungakoPay::Client.new(api_key: "an_prod_x", api_secret: "s", environment: :sandbox) }
    assert_raises(ArgumentError) { SungakoPay::Client.new(api_key: "an_sbox_x", api_secret: "s", environment: :production) }
    assert_raises(ArgumentError) { SungakoPay::Client.new(api_key: "", api_secret: "s") }
    refute_includes SungakoPay::Client.new(api_key: "an_sbox_x", api_secret: "secret").inspect, "secret"
  end

  def test_path_parameters_are_encoded
    fake = Fake.new([200, JSON.generate(data: tx("pending"))])
    client(fake).transactions.get("a/../b")
    assert fake.seen[0][1].end_with?("/transactions/a%2F..%2Fb")
  end
end
