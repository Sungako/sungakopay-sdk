// Copyright 2026 Sungako Technologies
// SPDX-License-Identifier: Apache-2.0

//! Official SungakoPay Partner API client.
//!
//! Use it only on a server you control: the API secret can move money.
//!
//! ```no_run
//! use sungakopay::{SungakoPay, Environment, CollectionRequest};
//!
//! let sungako = SungakoPay::new(
//!     &std::env::var("SUNGAKOPAY_API_KEY").unwrap(),
//!     &std::env::var("SUNGAKOPAY_API_SECRET").unwrap(),
//!     Environment::Sandbox,
//! )?;
//! let tx = sungako.transactions().collect(&CollectionRequest {
//!     amount: "250.00".into(), // a decimal string, never a float
//!     currency_code: "ZMW".into(),
//!     payment_rail_id: 3,
//!     party_identifier: Some("260977123456".into()),
//!     reference: "INV-12345".into(),
//!     ..Default::default()
//! })?;
//! println!("{} {}", tx.id, tx.status);
//! # Ok::<(), sungakopay::Error>(())
//! ```
//!
//! The SDK adds no payment rules of its own: amounts, fees, limits,
//! permissions and approvals are decided by the API.

mod client;
mod error;
#[rustfmt::skip]
mod generated;
mod signing;
mod transport;
pub mod webhook;

pub use client::*;
pub use error::*;
pub use generated::*;
pub use signing::*;
pub use transport::*;

/// This SDK's version.
pub const SDK_VERSION: &str = env!("CARGO_PKG_VERSION");
