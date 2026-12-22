// Copyright 2026 Sungako Technologies
// SPDX-License-Identifier: Apache-2.0

//! Webhook verification.
//!
//! A valid signature proves SungakoPay sent the event, not that it is new:
//! deduplicate by event id and confirm the transaction with
//! `transactions().get` before fulfilling an order.

use crate::{signing::hmac_hex, Error, Result};

pub const HEADER_EVENT_ID: &str = "SungakoPay-Event-Id";
pub const HEADER_EVENT: &str = "SungakoPay-Event";
pub const HEADER_TIMESTAMP: &str = "SungakoPay-Timestamp";
pub const HEADER_SIGNATURE: &str = "SungakoPay-Signature";

/// The SungakoPay-Signature value for a payload. Useful for testing your handler.
pub fn sign(secret: &str, timestamp: u64, payload: &[u8]) -> String {
    let mut msg = format!("{timestamp}.").into_bytes();
    msg.extend_from_slice(payload);
    format!("v1={}", hmac_hex(secret.as_bytes(), &msg))
}

fn constant_time_eq(a: &[u8], b: &[u8]) -> bool {
    a.len() == b.len() && a.iter().zip(b).fold(0u8, |acc, (x, y)| acc | (x ^ y)) == 0
}

/// Verifies a delivery and returns the decoded event.
///
/// `payload` is the raw body exactly as received. `timestamp` and `signature`
/// are the SungakoPay-Timestamp and SungakoPay-Signature headers. During a
/// secret rotation pass both secrets. `now` is for tests; pass `None`.
pub fn verify(
    payload: &[u8],
    timestamp: Option<&str>,
    signature: Option<&str>,
    secrets: &[&str],
    tolerance_seconds: u64,
    now: Option<u64>,
) -> Result<serde_json::Value> {
    let (Some(ts_raw), Some(signature)) = (timestamp, signature) else {
        return Err(Error::WebhookVerification(
            "Missing SungakoPay-Timestamp or SungakoPay-Signature header.".into(),
        ));
    };
    if ts_raw.is_empty() || !ts_raw.bytes().all(|b| b.is_ascii_digit()) {
        return Err(Error::WebhookVerification(
            "Invalid SungakoPay-Timestamp header.".into(),
        ));
    }
    let ts: u64 = ts_raw
        .parse()
        .map_err(|_| Error::WebhookVerification("Invalid SungakoPay-Timestamp header.".into()))?;
    let current = now.unwrap_or_else(crate::signing::now);
    if tolerance_seconds > 0 && current.abs_diff(ts) > tolerance_seconds {
        return Err(Error::WebhookVerification(
            "Webhook timestamp is outside the tolerance.".into(),
        ));
    }
    let candidates: Vec<&str> = signature.split(',').map(str::trim).collect();
    for secret in secrets.iter().filter(|s| !s.is_empty()) {
        let expected = sign(secret, ts, payload);
        if candidates
            .iter()
            .any(|c| constant_time_eq(expected.as_bytes(), c.as_bytes()))
        {
            let event: serde_json::Value = serde_json::from_slice(payload)
                .map_err(|_| Error::WebhookVerification("Webhook body is not JSON.".into()))?;
            if !event.is_object() {
                return Err(Error::WebhookVerification(
                    "Webhook body is not a JSON object.".into(),
                ));
            }
            return Ok(event);
        }
    }
    Err(Error::WebhookVerification(
        "Webhook signature does not match.".into(),
    ))
}
