// Copyright 2026 Sungako Technologies
// SPDX-License-Identifier: Apache-2.0

use std::sync::Arc;
use std::time::{Duration, Instant};

use serde::de::DeserializeOwned;
use serde::Serialize;
use serde_json::Value;

use crate::{
    check_key_environment, generated as g, signed_headers, Error, HttpRequest, Result, Transport,
    UreqTransport,
};

/// Where requests go.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Environment {
    /// Simulated payment rails. No real money moves.
    Sandbox,
    /// Real money.
    Production,
}

impl Environment {
    pub fn base_url(self) -> &'static str {
        match self {
            Environment::Sandbox => "https://sandbox.sungakopay.com/v1.0.0",
            Environment::Production => "https://api.sungakopay.com/v1.0.0",
        }
    }
}

/// Client options. Start from `Options::new`.
pub struct Options {
    pub api_key: String,
    pub api_secret: String,
    pub base_url: String,
    /// Retries for GET requests only. Payment POSTs are never retried.
    pub max_retries: u32,
    pub timeout: Duration,
    pub app_info: Option<String>,
    pub transport: Arc<dyn Transport>,
}

impl Options {
    pub fn new(api_key: &str, api_secret: &str, environment: Environment) -> Self {
        Options {
            api_key: api_key.into(),
            api_secret: api_secret.into(),
            base_url: environment.base_url().into(),
            max_retries: 2,
            timeout: Duration::from_secs(30),
            app_info: None,
            transport: Arc::new(UreqTransport::default()),
        }
    }
}

/// SungakoPay Partner API client. Use it only on a server you control.
#[derive(Clone)]
pub struct SungakoPay {
    api_key: String,
    api_secret: String,
    base: String,
    base_path: String,
    max_retries: u32,
    timeout: Duration,
    user_agent: String,
    transport: Arc<dyn Transport>,
}

fn host_and_path(url: &str) -> (String, String) {
    let rest = url.split_once("://").map(|(_, r)| r).unwrap_or(url);
    let (authority, path) = match rest.find('/') {
        Some(i) => (&rest[..i], &rest[i..]),
        None => (rest, ""),
    };
    let host = authority
        .rsplit_once('@')
        .map(|(_, h)| h)
        .unwrap_or(authority);
    let host = host.split(':').next().unwrap_or(host);
    (host.to_string(), path.trim_end_matches('/').to_string())
}

/// Percent-encodes everything except unreserved characters.
pub(crate) fn encode_component(s: &str) -> String {
    let mut out = String::with_capacity(s.len());
    for b in s.bytes() {
        if b.is_ascii_alphanumeric() || matches!(b, b'-' | b'_' | b'.' | b'~') {
            out.push(b as char);
        } else {
            out.push_str(&format!("%{b:02X}"));
        }
    }
    out
}

fn backoff(attempt: u32, retry_after: Option<&str>) -> Duration {
    if let Some(s) = retry_after.and_then(|v| v.trim().parse::<u64>().ok()) {
        if s <= 60 {
            return Duration::from_secs(s);
        }
    }
    let base_ms = (500u64 << attempt.min(4)).min(8000);
    let mut r = [0u8; 2];
    let _ = getrandom::getrandom(&mut r);
    let jitter = u64::from(u16::from_le_bytes(r)) * (base_ms / 2) / u64::from(u16::MAX);
    Duration::from_millis(base_ms / 2 + jitter)
}

impl SungakoPay {
    pub fn new(api_key: &str, api_secret: &str, environment: Environment) -> Result<Self> {
        Self::with_options(Options::new(api_key, api_secret, environment))
    }

    pub fn with_options(o: Options) -> Result<Self> {
        if o.api_key.is_empty() || o.api_secret.is_empty() {
            return Err(Error::InvalidArgument(
                "SungakoPay: api_key and api_secret are required.".into(),
            ));
        }
        let base = o.base_url.trim_end_matches('/').to_string();
        let (host, base_path) = host_and_path(&base);
        check_key_environment(&o.api_key, &host)?;
        let mut user_agent = format!("sungakopay-rust/{}", crate::SDK_VERSION);
        if let Some(info) = &o.app_info {
            user_agent.push(' ');
            user_agent.push_str(info);
        }
        Ok(SungakoPay {
            api_key: o.api_key,
            api_secret: o.api_secret,
            base,
            base_path,
            max_retries: o.max_retries,
            timeout: o.timeout,
            user_agent,
            transport: o.transport,
        })
    }

    /// Calls any operation in the contract by its operationId and returns the
    /// decoded envelope (`{success, code, message, traceId, data, meta}`).
    pub fn request(
        &self,
        operation_id: &str,
        path: &[(&str, &str)],
        query: &[(&str, String)],
        body: Option<&Value>,
    ) -> Result<Value> {
        let op = g::operation(operation_id).ok_or_else(|| {
            Error::InvalidArgument(format!("SungakoPay: unknown operation {operation_id}."))
        })?;
        let mut relative = op.path.to_string();
        for name in op.path_params {
            let value = path
                .iter()
                .find(|(k, _)| k == name)
                .map(|(_, v)| *v)
                .unwrap_or("");
            if value.is_empty() {
                return Err(Error::InvalidArgument(format!(
                    "SungakoPay: {operation_id} needs path parameter \"{name}\"."
                )));
            }
            relative = relative.replace(&format!("{{{name}}}"), &encode_component(value));
        }
        let qs: Vec<String> = query
            .iter()
            .map(|(k, v)| format!("{}={}", encode_component(k), encode_component(v)))
            .collect();
        let url = if qs.is_empty() {
            format!("{}{}", self.base, relative)
        } else {
            format!("{}{}?{}", self.base, relative, qs.join("&"))
        };
        let data = match body {
            Some(b) => {
                Some(serde_json::to_vec(b).map_err(|e| Error::InvalidArgument(e.to_string()))?)
            }
            None => None,
        };
        let retries = if op.method == "GET" {
            self.max_retries
        } else {
            0
        };
        let mut attempt = 0;
        loop {
            // Signed per attempt: the API rejects a reused nonce.
            let mut headers = signed_headers(
                &self.api_key,
                &self.api_secret,
                op.method,
                &format!("{}{}", self.base_path, relative),
                data.as_deref().unwrap_or(&[]),
                None,
                None,
            );
            headers.push(("Accept".into(), "application/json".into()));
            headers.push(("User-Agent".into(), self.user_agent.clone()));
            if data.is_some() {
                headers.push(("Content-Type".into(), "application/json".into()));
            }
            let sent = self.transport.send(HttpRequest {
                method: op.method,
                url: &url,
                headers: &headers,
                body: data.as_deref(),
                timeout: self.timeout,
            });
            let resp = match sent {
                Err(e @ Error::Transport(_)) => {
                    if attempt >= retries {
                        return Err(e);
                    }
                    std::thread::sleep(backoff(attempt, None));
                    attempt += 1;
                    continue;
                }
                Err(e) => return Err(e),
                Ok(r) => r,
            };
            if attempt < retries && matches!(resp.status, 429 | 502 | 503 | 504) {
                let ra = resp
                    .headers
                    .iter()
                    .find(|(k, _)| k == "retry-after")
                    .map(|(_, v)| v.as_str());
                std::thread::sleep(backoff(attempt, ra));
                attempt += 1;
                continue;
            }
            let payload: Option<Value> = serde_json::from_slice(&resp.body).ok();
            if !(200..300).contains(&resp.status) {
                let e = payload.as_ref().and_then(Value::as_object);
                let field = |k: &str| {
                    e.and_then(|o| o.get(k))
                        .and_then(Value::as_str)
                        .map(str::to_string)
                };
                return Err(Error::Api {
                    status: resp.status,
                    code: field("code").unwrap_or_else(|| format!("HTTP_{}", resp.status)),
                    message: field("message").unwrap_or_else(|| format!("HTTP {}", resp.status)),
                    trace_id: field("traceId"),
                    data: e.and_then(|o| o.get("data")).cloned(),
                });
            }
            return match payload {
                Some(v) if v.is_object() => Ok(v),
                _ => Err(Error::Api {
                    status: resp.status,
                    code: "INVALID_RESPONSE".into(),
                    message: "SungakoPay: response was not JSON.".into(),
                    trace_id: None,
                    data: None,
                }),
            };
        }
    }

    fn call<T: DeserializeOwned>(
        &self,
        op: &str,
        path: &[(&str, &str)],
        query: &[(&str, String)],
        body: Option<&Value>,
    ) -> Result<T> {
        let mut envelope = self.request(op, path, query, body)?;
        decode(
            envelope
                .get_mut("data")
                .map(Value::take)
                .unwrap_or(Value::Null),
        )
    }

    fn page<T: DeserializeOwned>(
        &self,
        op: &str,
        path: &[(&str, &str)],
        query: &[(&str, String)],
    ) -> Result<Page<T>> {
        let mut envelope = self.request(op, path, query, None)?;
        let items = decode(
            envelope
                .get_mut("data")
                .map(Value::take)
                .unwrap_or(Value::Array(vec![])),
        )?;
        let pagination = envelope
            .get_mut("meta")
            .and_then(|m| m.get_mut("pagination"))
            .map(Value::take)
            .map(decode)
            .transpose()?
            .unwrap_or_default();
        Ok(Page { items, pagination })
    }

    pub fn transactions(&self) -> Transactions<'_> {
        Transactions { c: self }
    }
    pub fn payment_rails(&self) -> PaymentRails<'_> {
        PaymentRails { c: self }
    }
    pub fn reconciliations(&self) -> Reconciliations<'_> {
        Reconciliations { c: self }
    }
}

fn decode<T: DeserializeOwned>(v: Value) -> Result<T> {
    serde_json::from_value(v).map_err(|e| Error::Api {
        status: 200,
        code: "INVALID_RESPONSE".into(),
        message: format!("SungakoPay: unexpected response shape: {e}"),
        trace_id: None,
        data: None,
    })
}

fn to_value<T: Serialize>(v: &T) -> Result<Value> {
    serde_json::to_value(v).map_err(|e| Error::InvalidArgument(e.to_string()))
}

/// One page of a list.
#[derive(Debug, Clone)]
pub struct Page<T> {
    pub items: Vec<T>,
    pub pagination: g::Pagination,
}

/// Query for `transactions().list`. Unset fields are not sent.
#[derive(Debug, Clone, Default)]
pub struct TransactionListQuery {
    pub page: Option<u32>,
    pub limit: Option<u32>,
    pub sort_by: Option<String>,
    pub order: Option<String>,
    pub reference: Option<String>,
}

pub struct Transactions<'a> {
    c: &'a SungakoPay,
}

/// The API's uniqueness rule for references: lower(trim(reference)).
fn normalize_reference(r: &str) -> String {
    r.trim_matches(' ').to_lowercase()
}

impl Transactions<'_> {
    /// Requests a payment from a customer. Usually returns status "pending":
    /// wait for a webhook or poll `get`. Never retried automatically: after a
    /// timeout use `find_by_reference` before sending again with the same reference.
    pub fn collect(&self, request: &g::CollectionRequest) -> Result<g::TransactionResponse> {
        self.c
            .call("createCollection", &[], &[], Some(&to_value(request)?))
    }

    /// Sends money from your merchant balance. Never retried automatically.
    pub fn disburse(
        &self,
        request: &g::DisburseOrCollectRequest,
    ) -> Result<g::TransactionResponse> {
        self.c
            .call("createDisbursement", &[], &[], Some(&to_value(request)?))
    }

    /// Refunds all (omit amount) or part of a successful collection.
    pub fn refund(&self, request: &g::RefundRequest) -> Result<g::TransactionResponse> {
        self.c
            .call("createRefund", &[], &[], Some(&to_value(request)?))
    }

    pub fn refund_summary(&self, source_transaction_id: &str) -> Result<g::RefundSummary> {
        self.c.call(
            "getRefundSummary",
            &[("sourceId", source_transaction_id)],
            &[],
            None,
        )
    }

    /// Current, authoritative state of a transaction.
    pub fn get(&self, transaction_id: &str) -> Result<g::TransactionResponse> {
        self.c
            .call("getTransaction", &[("id", transaction_id)], &[], None)
    }

    pub fn list(&self, q: &TransactionListQuery) -> Result<Page<g::TransactionResponse>> {
        let mut query = Vec::new();
        if let Some(v) = q.page {
            query.push(("page", v.to_string()));
        }
        if let Some(v) = q.limit {
            query.push(("limit", v.to_string()));
        }
        if let Some(v) = &q.sort_by {
            query.push(("sortBy", v.clone()));
        }
        if let Some(v) = &q.order {
            query.push(("order", v.clone()));
        }
        if let Some(v) = &q.reference {
            query.push(("reference", v.clone()));
        }
        self.c.page("listTransactions", &[], &query)
    }

    /// The transaction created with `reference`, or `None` if none exists (the
    /// payment was not created). Use it after an ambiguous outcome instead of
    /// sending a new payment. If the lookup itself fails, retry the lookup; do
    /// not resend the payment until a lookup succeeds.
    pub fn find_by_reference(&self, reference: &str) -> Result<Option<g::TransactionResponse>> {
        if reference.trim().is_empty() {
            return Err(Error::InvalidArgument(
                "SungakoPay: reference is required.".into(),
            ));
        }
        let want = normalize_reference(reference);
        let page = self.list(&TransactionListQuery {
            reference: Some(reference.to_string()),
            limit: Some(10),
            ..Default::default()
        })?;
        Ok(page
            .items
            .into_iter()
            .find(|t| normalize_reference(&t.reference) == want))
    }

    /// Polls `get` until the transaction is successful or failed, with
    /// exponential backoff, for at most `timeout` (use 10 minutes if unsure).
    /// Returns `Error::NotFinal` with the last state when time runs out: the
    /// payment is still in progress, not failed. Prefer webhooks in production.
    pub fn wait_for_final(
        &self,
        transaction_id: &str,
        timeout: Duration,
    ) -> Result<g::TransactionResponse> {
        let deadline = Instant::now() + timeout;
        let mut interval = Duration::from_secs(2);
        let mut last = None;
        loop {
            match self.get(transaction_id) {
                Ok(t) if t.status == "successful" || t.status == "failed" => return Ok(t),
                Ok(t) => last = Some(Box::new(t)),
                // A rejected request (bad ID, permissions) will not improve by waiting.
                Err(e) if !e.is_retryable() => return Err(e),
                Err(_) => {}
            }
            let remaining = deadline.saturating_duration_since(Instant::now());
            if remaining.is_zero() {
                return Err(Error::NotFinal(last));
            }
            std::thread::sleep(interval.min(remaining));
            interval = (interval * 2).min(Duration::from_secs(30));
        }
    }
}

pub struct PaymentRails<'a> {
    c: &'a SungakoPay,
}

impl PaymentRails<'_> {
    /// Channels your credentials may use. Pass the returned id as payment_rail_id.
    /// category: "mobile_money", "card", "wallet" or "bank".
    pub fn list(&self, category: Option<&str>) -> Result<Vec<g::PaymentRail>> {
        let query: Vec<(&str, String)> = category
            .map(|c| ("category", c.to_string()))
            .into_iter()
            .collect();
        self.c.call("listPaymentRails", &[], &query, None)
    }
    pub fn get(&self, rail_id: i64) -> Result<g::PaymentRail> {
        self.c
            .call("getPaymentRail", &[("id", &rail_id.to_string())], &[], None)
    }
}

pub struct Reconciliations<'a> {
    c: &'a SungakoPay,
}

impl Reconciliations<'_> {
    /// Compares up to 5,000 of your records with SungakoPay's. Never changes money.
    pub fn create(&self, request: &g::ReconciliationRequest) -> Result<g::Reconciliation> {
        self.c
            .call("createReconciliation", &[], &[], Some(&to_value(request)?))
    }
    pub fn list(&self, page: u32, limit: u32) -> Result<Page<g::Reconciliation>> {
        self.c.page(
            "listReconciliations",
            &[],
            &[("page", page.to_string()), ("limit", limit.to_string())],
        )
    }
    pub fn get(&self, id: &str) -> Result<g::Reconciliation> {
        self.c.call("getReconciliation", &[("id", id)], &[], None)
    }
    pub fn items(
        &self,
        id: &str,
        result: Option<&str>,
        page: u32,
        limit: u32,
    ) -> Result<Page<g::ReconciliationItem>> {
        let mut q = vec![("page", page.to_string()), ("limit", limit.to_string())];
        if let Some(r) = result {
            q.push(("result", r.to_string()));
        }
        self.c.page("listReconciliationItems", &[("id", id)], &q)
    }
    pub fn report(
        &self,
        id: &str,
        request: &g::ReconciliationReportRequest,
    ) -> Result<g::Reconciliation> {
        self.c.call(
            "reportReconciliation",
            &[("id", id)],
            &[],
            Some(&to_value(request)?),
        )
    }
}
