// Copyright 2026 Sungako Technologies
// SPDX-License-Identifier: Apache-2.0

use std::time::Duration;

/// One HTTP request, as signed.
pub struct HttpRequest<'a> {
    pub method: &'a str,
    pub url: &'a str,
    pub headers: &'a [(String, String)],
    pub body: Option<&'a [u8]>,
    pub timeout: Duration,
}

/// One HTTP response. Header names are lower-cased.
pub struct HttpResponse {
    pub status: u16,
    pub headers: Vec<(String, String)>,
    pub body: Vec<u8>,
}

/// Sends one HTTP request. Replace it in tests or to use your own HTTP client.
/// Return `Err(Error::Transport)` when no response was received.
pub trait Transport: Send + Sync {
    fn send(&self, request: HttpRequest<'_>) -> crate::Result<HttpResponse>;
}

/// The default transport (ureq, rustls). Redirects are not followed.
pub struct UreqTransport {
    agent: ureq::Agent,
}

impl Default for UreqTransport {
    fn default() -> Self {
        UreqTransport {
            agent: ureq::AgentBuilder::new().redirects(0).build(),
        }
    }
}

impl Transport for UreqTransport {
    fn send(&self, r: HttpRequest<'_>) -> crate::Result<HttpResponse> {
        if !(r.url.starts_with("https://") || r.url.starts_with("http://")) {
            return Err(crate::Error::InvalidArgument(
                "SungakoPay: base URL must be http(s)".into(),
            ));
        }
        let mut req = self.agent.request(r.method, r.url).timeout(r.timeout);
        for (k, v) in r.headers {
            req = req.set(k, v);
        }
        let result = match r.body {
            Some(b) => req.send_bytes(b),
            None => req.call(),
        };
        let resp = match result {
            Ok(resp) | Err(ureq::Error::Status(_, resp)) => resp,
            Err(e) => {
                return Err(crate::Error::Transport(format!(
                    "SungakoPay: request failed: {e}"
                )))
            }
        };
        let status = resp.status();
        let headers = resp
            .headers_names()
            .into_iter()
            .filter_map(|n| {
                resp.header(&n)
                    .map(|v| (n.to_ascii_lowercase(), v.to_string()))
            })
            .collect();
        let mut body = Vec::new();
        use std::io::Read;
        resp.into_reader()
            .take(16 * 1024 * 1024)
            .read_to_end(&mut body)
            .map_err(|e| {
                crate::Error::Transport(format!("SungakoPay: reading the response failed: {e}"))
            })?;
        Ok(HttpResponse {
            status,
            headers,
            body,
        })
    }
}
