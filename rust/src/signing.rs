// Copyright 2026 Sungako Technologies
// SPDX-License-Identifier: Apache-2.0

use hmac::{Hmac, Mac};
use sha2::Sha256;

pub(crate) fn hmac_hex(secret: &[u8], message: &[u8]) -> String {
    let mut mac = Hmac::<Sha256>::new_from_slice(secret).expect("HMAC accepts any key length");
    mac.update(message);
    hex::encode(mac.finalize().into_bytes())
}

/// `METHOD\nPATH\nTIMESTAMP\nNONCE\nBODY`. PATH includes /v1.0.0, no query string.
pub fn canonical_request(
    method: &str,
    path: &str,
    timestamp: &str,
    nonce: &str,
    body: &[u8],
) -> Vec<u8> {
    let mut out = format!(
        "{}\n{}\n{}\n{}\n",
        method.to_uppercase(),
        path,
        timestamp,
        nonce
    )
    .into_bytes();
    out.extend_from_slice(body);
    out
}

/// Lowercase hex HMAC-SHA256 of the canonical request.
pub fn sign(secret: &str, canonical: &[u8]) -> String {
    hmac_hex(secret.as_bytes(), canonical)
}

/// Headers for one request. Never reuse them: the API rejects a reused nonce.
pub fn signed_headers(
    api_key: &str,
    api_secret: &str,
    method: &str,
    path: &str,
    body: &[u8],
    timestamp: Option<u64>,
    nonce: Option<&str>,
) -> Vec<(String, String)> {
    let ts = timestamp.unwrap_or_else(now).to_string();
    let n = nonce.map(str::to_string).unwrap_or_else(uuid4);
    let signature = sign(api_secret, &canonical_request(method, path, &ts, &n, body));
    vec![
        ("X-Api-Key".into(), api_key.into()),
        ("X-Timestamp".into(), ts),
        ("X-Nonce".into(), n),
        ("X-Signature".into(), signature),
    ]
}

pub(crate) fn now() -> u64 {
    std::time::SystemTime::now()
        .duration_since(std::time::UNIX_EPOCH)
        .map(|d| d.as_secs())
        .unwrap_or(0)
}

/// A random (version 4) UUID, used as the request nonce.
pub fn uuid4() -> String {
    let mut b = [0u8; 16];
    getrandom::getrandom(&mut b).expect("operating system random source");
    b[6] = (b[6] & 0x0f) | 0x40;
    b[8] = (b[8] & 0x3f) | 0x80;
    let h = hex::encode(b);
    format!(
        "{}-{}-{}-{}-{}",
        &h[0..8],
        &h[8..12],
        &h[12..16],
        &h[16..20],
        &h[20..32]
    )
}

/// Fails fast when a key is used against another environment's host.
/// The API enforces this too (401). Keys start `an_prod_` or `an_sbox_`.
pub fn check_key_environment(api_key: &str, host: &str) -> crate::Result<()> {
    let host_env = match host.to_ascii_lowercase().as_str() {
        "api.sungakopay.com" => "production",
        "sandbox.sungakopay.com" => "sandbox",
        "api-development.sungakopay.com" => "development",
        _ => return Ok(()),
    };
    let key_env = if api_key.starts_with("an_prod_") {
        "production"
    } else if api_key.starts_with("an_sbox_") {
        "sandbox"
    } else {
        return Ok(());
    };
    if (key_env == "production") == (host_env == "production") {
        return Ok(());
    }
    Err(crate::Error::InvalidArgument(format!(
        "SungakoPay: this is a {key_env} API key, but the client is set to {host_env} ({host}). A key only works in the environment it was created in."
    )))
}
