// Copyright 2026 Sungako Technologies
// SPDX-License-Identifier: Apache-2.0

use std::fmt;

/// Every failure the SDK can report.
#[derive(Debug)]
pub enum Error {
    /// The API answered with an error. Handle by `code`; log `trace_id`.
    Api {
        status: u16,
        code: String,
        message: String,
        trace_id: Option<String>,
        data: Option<serde_json::Value>,
    },
    /// No response was received. For a payment POST the outcome is unknown:
    /// look the payment up by reference before sending it again.
    Transport(String),
    /// The SDK was called incorrectly (missing credentials, unknown operation...).
    InvalidArgument(String),
    /// `wait_for_final` ran out of time. The payment is still in progress, not failed.
    NotFinal(Option<Box<crate::TransactionResponse>>),
    /// A webhook is missing headers, too old, or not signed with your secret. Respond 400.
    WebhookVerification(String),
}

impl Error {
    /// HTTP status, 0 when no response was received.
    pub fn status(&self) -> u16 {
        match self {
            Error::Api { status, .. } => *status,
            _ => 0,
        }
    }
    /// The API error code, `TRANSPORT_ERROR` when no response was received.
    pub fn code(&self) -> &str {
        match self {
            Error::Api { code, .. } => code,
            Error::Transport(_) => "TRANSPORT_ERROR",
            _ => "",
        }
    }
    /// The reference was already used: look up the original payment instead of paying again.
    pub fn is_duplicate(&self) -> bool {
        self.code() == "DUPLICATE_TRANSACTION"
    }
    pub fn is_authentication(&self) -> bool {
        self.status() == 401
    }
    /// 5xx, 429 or no response: the outcome of a payment POST is unknown.
    pub fn is_retryable(&self) -> bool {
        match self {
            Error::Transport(_) => true,
            Error::Api { status, .. } => *status == 429 || *status >= 500,
            _ => false,
        }
    }
}

impl fmt::Display for Error {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        match self {
            Error::Api {
                message,
                trace_id: Some(t),
                ..
            } => write!(f, "{message} (trace {t})"),
            Error::Api { message, .. } => write!(f, "{message}"),
            Error::Transport(m) | Error::InvalidArgument(m) | Error::WebhookVerification(m) => {
                write!(f, "{m}")
            }
            Error::NotFinal(Some(t)) => {
                write!(f, "SungakoPay: transaction {} is still {}.", t.id, t.status)
            }
            Error::NotFinal(None) => write!(f, "SungakoPay: transaction is not final yet."),
        }
    }
}

impl std::error::Error for Error {}

pub type Result<T> = std::result::Result<T, Error>;
