# frozen_string_literal: true

# Copyright 2026 Sungako Technologies
# SPDX-License-Identifier: Apache-2.0

require "json"
require "net/http"
require "openssl"
require "securerandom"
require "uri"
require_relative "sungakopay/version"
require_relative "sungakopay/generated"

# Official SungakoPay Partner API client. Use it only on a server you control:
# the API secret can move money.
#
#   sungako = SungakoPay::Client.new(
#     api_key: ENV.fetch("SUNGAKOPAY_API_KEY"),
#     api_secret: ENV.fetch("SUNGAKOPAY_API_SECRET"),
#     environment: :sandbox
#   )
#   tx = sungako.transactions.collect(amount: "250.00", currencyCode: "ZMW",
#     paymentRailId: 3, partyIdentifier: "260977123456", reference: "INV-12345")
#
# The SDK adds no payment rules of its own: amounts, fees, limits, permissions
# and approvals are decided by the API.
module SungakoPay
  ENVIRONMENTS = {
    # Simulated payment rails. No real money moves.
    sandbox: "https://sandbox.sungakopay.com/v1.0.0",
    # Real money.
    production: "https://api.sungakopay.com/v1.0.0",
  }.freeze

  # An error response from the API. Handle by +code+; log +trace_id+.
  class Error < StandardError
    attr_reader :status, :code, :trace_id, :data

    def initialize(status, code, message, trace_id = nil, data = nil)
      super(trace_id ? "#{message} (trace #{trace_id})" : message)
      @status = status
      @code = code
      @trace_id = trace_id
      @data = data
    end

    # The reference was already used: look up the original payment instead of paying again.
    def duplicate? = code == "DUPLICATE_TRANSACTION"
    def authentication? = status == 401
    # 5xx, 429 or no response: the outcome of a payment POST is unknown.
    def retryable? = status.zero? || status == 429 || status >= 500
  end

  # No response was received. For a payment POST the outcome is unknown: look
  # the payment up by reference before sending it again.
  class TransportError < Error
    def initialize(message) = super(0, "TRANSPORT_ERROR", message)
  end

  # wait_for_final ran out of time. The payment is still in progress, not failed.
  class TransactionNotFinalError < StandardError
    attr_reader :last_transaction

    def initialize(last)
      @last_transaction = last
      super(last ? "SungakoPay: transaction #{last['id']} is still #{last['status']}." : "SungakoPay: transaction is not final yet.")
    end
  end

  # The webhook is missing headers, too old, or not signed with your secret. Respond 400.
  class WebhookVerificationError < StandardError; end

  # Request signing.
  module Signing
    module_function

    # METHOD\nPATH\nTIMESTAMP\nNONCE\nBODY. PATH includes /v1.0.0, no query string.
    def canonical_request(method, path, timestamp, nonce, body)
      "#{method.upcase}\n#{path}\n#{timestamp}\n#{nonce}\n".b + body.to_s.b
    end

    # Lowercase hex HMAC-SHA256 of the canonical request.
    def sign(secret, canonical) = OpenSSL::HMAC.hexdigest("SHA256", secret, canonical)

    # Headers for one request. Never reuse them: the API rejects a reused nonce.
    def signed_headers(api_key, api_secret, method, path, body)
      ts = Time.now.to_i.to_s
      nonce = SecureRandom.uuid
      {
        "X-Api-Key" => api_key, "X-Timestamp" => ts, "X-Nonce" => nonce,
        "X-Signature" => sign(api_secret, canonical_request(method, path, ts, nonce, body)),
      }
    end

    # Fails fast when a key is used against another environment's host. The API
    # enforces this too (401). Keys start an_prod_ or an_sbox_.
    def check_key_environment(api_key, host)
      host_env = { "api.sungakopay.com" => "production", "sandbox.sungakopay.com" => "sandbox",
                   "api-development.sungakopay.com" => "development" }[host.to_s.downcase]
      key_env = if api_key.start_with?("an_prod_") then "production"
                elsif api_key.start_with?("an_sbox_") then "sandbox"
                end
      return if host_env.nil? || key_env.nil? || (key_env == "production") == (host_env == "production")

      raise ArgumentError, "SungakoPay: this is a #{key_env} API key, but the client is set to #{host_env} (#{host}). " \
                           "A key only works in the environment it was created in."
    end
  end

  # Webhook verification. A valid signature proves SungakoPay sent the event,
  # not that it is new: deduplicate by event id and confirm the transaction with
  # transactions.get before fulfilling an order.
  module Webhook
    HEADER_EVENT_ID = "SungakoPay-Event-Id"
    HEADER_EVENT = "SungakoPay-Event"
    HEADER_TIMESTAMP = "SungakoPay-Timestamp"
    HEADER_SIGNATURE = "SungakoPay-Signature"

    module_function

    # The SungakoPay-Signature value for a payload. Useful for testing your handler.
    def sign(secret, timestamp, payload) = "v1=#{OpenSSL::HMAC.hexdigest('SHA256', secret, "#{timestamp}.".b + payload.to_s.b)}"

    # Verifies a delivery and returns the decoded event. Pass the raw body
    # exactly as received (Rails: request.raw_post; Sinatra: request.body.read).
    # During a secret rotation pass both secrets.
    def verify(payload, timestamp:, signature:, secrets:, tolerance: 300, now: Time.now.to_i)
      raise WebhookVerificationError, "Missing SungakoPay-Timestamp or SungakoPay-Signature header." if timestamp.to_s.empty? || signature.to_s.empty?
      raise WebhookVerificationError, "Invalid SungakoPay-Timestamp header." unless timestamp.to_s.match?(/\A\d{1,18}\z/)

      ts = timestamp.to_i
      raise WebhookVerificationError, "Webhook timestamp is outside the tolerance." if tolerance.positive? && (now - ts).abs > tolerance

      candidates = signature.split(",").map(&:strip)
      Array(secrets).reject { |s| s.nil? || s.empty? }.each do |secret|
        expected = sign(secret, ts, payload)
        next unless candidates.any? { |c| c.bytesize == expected.bytesize && OpenSSL.fixed_length_secure_compare(c, expected) }

        event = begin
          JSON.parse(payload)
        rescue JSON::ParserError
          raise WebhookVerificationError, "Webhook body is not JSON."
        end
        raise WebhookVerificationError, "Webhook body is not a JSON object." unless event.is_a?(Hash)

        return event
      end
      raise WebhookVerificationError, "Webhook signature does not match."
    end
  end

  # One page of a list.
  Page = Struct.new(:items, :pagination)

  # Default transport: Net::HTTP, redirects not followed.
  # Replace with any object responding to call(method, url, headers, body, timeout) => [status, headers, body].
  NET_HTTP_TRANSPORT = lambda do |method, url, headers, body, timeout|
    uri = URI(url)
    raise ArgumentError, "SungakoPay: base URL must be http(s)" unless %w[http https].include?(uri.scheme)

    begin
      Net::HTTP.start(uri.host, uri.port, use_ssl: uri.scheme == "https", open_timeout: 10, read_timeout: timeout, write_timeout: timeout) do |http|
        req = Net::HTTPGenericRequest.new(method, !body.nil?, true, uri.request_uri, headers)
        req.body = body if body
        res = http.request(req)
        [res.code.to_i, res.to_hash.transform_values(&:first), res.body.to_s]
      end
    rescue IOError, SystemCallError, SocketError, Timeout::Error, OpenSSL::SSL::SSLError, Net::ProtocolError => e
      raise TransportError, "SungakoPay: request failed: #{e.message}"
    end
  end

  def self.encode(value) = URI.encode_www_form_component(value.to_s).gsub("+", "%20")

  # SungakoPay Partner API client. Thread-safe.
  class Client
    attr_reader :transactions, :payment_rails, :reconciliations

    def initialize(api_key:, api_secret:, environment: :sandbox, base_url: nil, max_retries: 2, timeout: 30,
                   app_info: nil, transport: NET_HTTP_TRANSPORT)
      raise ArgumentError, "SungakoPay: api_key and api_secret are required." if api_key.to_s.empty? || api_secret.to_s.empty?

      base = base_url || ENVIRONMENTS[environment.to_sym]
      raise ArgumentError, 'SungakoPay: environment must be :sandbox or :production.' unless base

      @api_key = api_key
      @api_secret = api_secret
      @base = base.sub(%r{/+\z}, "")
      uri = URI(@base)
      Signing.check_key_environment(api_key, uri.host)
      @base_path = uri.path.sub(%r{/+\z}, "")
      @max_retries = max_retries
      @timeout = timeout
      @transport = transport
      @user_agent = "sungakopay-ruby/#{VERSION} ruby/#{RUBY_VERSION}#{app_info ? " #{app_info}" : ''}"
      @transactions = Transactions.new(self)
      @payment_rails = PaymentRails.new(self)
      @reconciliations = Reconciliations.new(self)
    end

    def inspect = "#<SungakoPay::Client #{@base}>"

    # Calls any operation in the contract by its operationId and returns the
    # decoded envelope ({"success", "code", "message", "traceId", "data", "meta"}).
    def request(operation_id, path: {}, query: {}, body: nil)
      op = Generated::OPERATIONS[operation_id.to_s] or raise ArgumentError, "SungakoPay: unknown operation #{operation_id}."
      relative = op[:path].gsub(/\{(\w+)\}/) do
        v = path[Regexp.last_match(1).to_sym] || path[Regexp.last_match(1)]
        raise ArgumentError, %(SungakoPay: #{operation_id} needs path parameter "#{Regexp.last_match(1)}".) if v.nil? || v.to_s.empty?

        SungakoPay.encode(v)
      end
      qs = query.reject { |_, v| v.nil? }.map { |k, v| "#{SungakoPay.encode(k)}=#{SungakoPay.encode(v)}" }.join("&")
      url = @base + relative + (qs.empty? ? "" : "?#{qs}")
      data = body.nil? ? nil : encode_body(body)
      retries = op[:method] == "GET" ? @max_retries : 0
      attempt = 0
      loop do
        # Signed per attempt: the API rejects a reused nonce.
        headers = Signing.signed_headers(@api_key, @api_secret, op[:method], @base_path + relative, data || "")
        headers.merge!("Accept" => "application/json", "User-Agent" => @user_agent)
        headers["Content-Type"] = "application/json" if data
        begin
          status, resp_headers, raw = @transport.call(op[:method], url, headers, data, @timeout)
        rescue TransportError
          raise if attempt >= retries

          sleep(backoff(attempt, nil))
          attempt += 1
          next
        end
        if attempt < retries && [429, 502, 503, 504].include?(status)
          sleep(backoff(attempt, resp_headers["retry-after"]))
          attempt += 1
          next
        end
        payload = begin
          raw.to_s.empty? ? nil : JSON.parse(raw)
        rescue JSON::ParserError
          nil
        end
        unless (200..299).cover?(status)
          e = payload.is_a?(Hash) ? payload : {}
          raise Error.new(status, e["code"] || "HTTP_#{status}", e["message"] || "HTTP #{status}", e["traceId"], e["data"])
        end
        raise Error.new(status, "INVALID_RESPONSE", "SungakoPay: response was not JSON.") unless payload.is_a?(Hash)

        return payload
      end
    end

    private

    # Amounts must be decimal strings: a Float or Integer amount is rejected
    # rather than converted, so binary floating point never touches money.
    def encode_body(body)
      amount = body[:amount] || body["amount"]
      raise TypeError, %(SungakoPay: amount must be a decimal string such as "250.00", not #{amount.class}.) if !amount.nil? && !amount.is_a?(String)

      JSON.generate(body)
    end

    def backoff(attempt, retry_after)
      s = Integer(retry_after, exception: false) if retry_after
      return s if s && s.between?(0, 60)

      base = [0.5 * (2**attempt), 8.0].min
      (base / 2) + (rand * base / 2)
    end
  end

  # Collections, disbursements, refunds and lookups.
  class Transactions
    def initialize(client) = @c = client

    # Requests a payment from a customer. Usually returns status "pending": wait
    # for a webhook or poll +get+. Never retried automatically: after a timeout
    # use +find_by_reference+ before sending again with the same reference.
    def collect(request) = @c.request("createCollection", body: request)["data"]

    # Sends money from your merchant balance. Never retried automatically.
    def disburse(request) = @c.request("createDisbursement", body: request)["data"]

    # Refunds all (omit amount) or part of a successful collection.
    def refund(request) = @c.request("createRefund", body: request)["data"]

    def refund_summary(source_transaction_id) = @c.request("getRefundSummary", path: { sourceId: source_transaction_id })["data"]

    # Current, authoritative state of a transaction.
    def get(transaction_id) = @c.request("getTransaction", path: { id: transaction_id })["data"]

    # Query: page, limit, sortBy, order, reference.
    def list(**query)
      r = @c.request("listTransactions", query: query)
      Page.new(r["data"] || [], (r["meta"] || {})["pagination"] || {})
    end

    # The transaction created with +reference+, or nil if none exists (the
    # payment was not created). Use it after an ambiguous outcome instead of
    # sending a new payment:
    #
    #   begin
    #     tx = sungako.transactions.collect(request)
    #   rescue SungakoPay::Error => e
    #     raise unless e.retryable?
    #     # Outcome unknown: the API may have accepted the payment.
    #     tx = sungako.transactions.find_by_reference(request[:reference]) ||
    #          sungako.transactions.collect(request) # same reference
    #   end
    #
    # If the lookup itself fails, retry the lookup; do not resend the payment
    # until a lookup succeeds.
    def find_by_reference(reference)
      raise ArgumentError, "SungakoPay: reference is required." if reference.to_s.strip.empty?

      want = normalize(reference)
      list(reference: reference, limit: 10).items.find { |t| normalize(t["reference"].to_s) == want }
    end

    # Polls +get+ until the transaction is successful or failed, with
    # exponential backoff and jitter, for at most +timeout+ seconds. Raises
    # TransactionNotFinalError carrying the last state when time runs out: the
    # payment is still in progress, not failed. Prefer webhooks in production.
    def wait_for_final(transaction_id, interval: 2.0, max_interval: 30.0, timeout: 600)
      deadline = Process.clock_gettime(Process::CLOCK_MONOTONIC) + timeout
      last = nil
      loop do
        begin
          last = get(transaction_id)
          return last if %w[successful failed].include?(last["status"])
        rescue Error => e
          # A rejected request (bad ID, permissions) will not improve by waiting.
          raise unless e.retryable?
        end
        pause = [interval * (0.75 + (rand * 0.25)), deadline - Process.clock_gettime(Process::CLOCK_MONOTONIC)].min
        raise TransactionNotFinalError, last if pause <= 0

        sleep(pause)
        interval = [interval * 2, max_interval].min
      end
    end

    private

    # The API's uniqueness rule for references: lower(trim(reference)).
    def normalize(reference) = reference.gsub(/\A +| +\z/, "").downcase
  end

  # Payment channels your credentials may use.
  class PaymentRails
    def initialize(client) = @c = client

    # category: "mobile_money", "card", "wallet" or "bank". Pass the id as paymentRailId.
    def list(category: nil) = @c.request("listPaymentRails", query: { category: category })["data"] || []
    def get(rail_id) = @c.request("getPaymentRail", path: { id: rail_id })["data"]
  end

  # Compares your records with SungakoPay's. Never changes money.
  class Reconciliations
    def initialize(client) = @c = client

    def create(request) = @c.request("createReconciliation", body: request)["data"]

    def list(page: 1, limit: 20)
      r = @c.request("listReconciliations", query: { page: page, limit: limit })
      Page.new(r["data"] || [], (r["meta"] || {})["pagination"] || {})
    end

    def get(id) = @c.request("getReconciliation", path: { id: id })["data"]

    def items(id, result: nil, page: 1, limit: 100)
      r = @c.request("listReconciliationItems", path: { id: id }, query: { result: result, page: page, limit: limit })
      Page.new(r["data"] || [], (r["meta"] || {})["pagination"] || {})
    end

    def report(id, request) = @c.request("reportReconciliation", path: { id: id }, body: request)["data"]
  end
end
