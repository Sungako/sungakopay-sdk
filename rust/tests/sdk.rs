use std::sync::{Arc, Mutex};

use serde_json::{json, Value};
use sungakopay::*;

fn vectors() -> Value {
    serde_json::from_str(&std::fs::read_to_string("../openapi/sdk-conformance.json").unwrap())
        .unwrap()
}

#[test]
fn request_signing_matches_the_server() {
    for v in vectors()["requestSigning"].as_array().unwrap() {
        let s = |k: &str| v[k].as_str().unwrap().to_string();
        let canonical = canonical_request(
            &s("method"),
            &s("path"),
            &s("timestamp"),
            &s("nonce"),
            s("body").as_bytes(),
        );
        assert_eq!(
            String::from_utf8(canonical.clone()).unwrap(),
            s("canonicalRequest"),
            "{}",
            s("name")
        );
        assert_eq!(
            sign(&s("secret"), &canonical),
            s("expectedSignature"),
            "{}",
            s("name")
        );
    }
}

#[test]
fn webhook_vectors() {
    for v in vectors()["webhookSignature"].as_array().unwrap() {
        let ts = v["timestamp"].as_u64().unwrap();
        let r = webhook::verify(
            v["body"].as_str().unwrap().as_bytes(),
            Some(&ts.to_string()),
            v["signatureHeader"].as_str(),
            &[v["secret"].as_str().unwrap()],
            300,
            Some(ts),
        );
        assert_eq!(r.is_ok(), v["valid"].as_bool().unwrap(), "{}", v["name"]);
    }
}

#[test]
fn webhook_tolerance_and_rotation() {
    let body = br#"{"id":"evt_1"}"#;
    let sig = webhook::sign("whsec", 1000, body);
    assert_eq!(
        webhook::verify(
            body,
            Some("1000"),
            Some(&sig),
            &["old", "whsec"],
            300,
            Some(1000)
        )
        .unwrap()["id"],
        "evt_1"
    );
    assert!(webhook::verify(body, Some("1000"), Some(&sig), &["whsec"], 300, Some(1301)).is_err());
    assert!(webhook::verify(body, None, Some(&sig), &["whsec"], 300, Some(1000)).is_err());
}

type Seen = (String, String, Vec<(String, String)>, Option<Vec<u8>>);

struct Fake {
    responses: Mutex<Vec<(u16, String)>>,
    seen: Mutex<Vec<Seen>>,
}

impl Fake {
    fn new(responses: Vec<(u16, Value)>) -> Arc<Self> {
        Arc::new(Fake {
            responses: Mutex::new(
                responses
                    .into_iter()
                    .rev()
                    .map(|(s, v)| (s, v.to_string()))
                    .collect(),
            ),
            seen: Mutex::new(vec![]),
        })
    }
}

impl Transport for Fake {
    fn send(&self, r: HttpRequest<'_>) -> Result<HttpResponse> {
        self.seen.lock().unwrap().push((
            r.method.into(),
            r.url.into(),
            r.headers.to_vec(),
            r.body.map(<[u8]>::to_vec),
        ));
        let (status, body) = self
            .responses
            .lock()
            .unwrap()
            .pop()
            .expect("unexpected request");
        if status == 0 {
            return Err(Error::Transport("connection reset".into()));
        }
        Ok(HttpResponse {
            status,
            headers: vec![],
            body: body.into_bytes(),
        })
    }
}

fn client(fake: Arc<Fake>) -> SungakoPay {
    let mut o = Options::new("an_sbox_key", "ak_sbox_secret", Environment::Sandbox);
    o.transport = fake;
    SungakoPay::with_options(o).unwrap()
}

fn tx(status: &str) -> Value {
    json!({"id": "tx1", "status": status, "amount": "250.00", "currencyCode": "ZMW", "reference": "INV-1", "platformFee": "0.00", "paymentRail": {"id": 3}})
}

#[test]
fn collect_signs_and_sends_string_amount() {
    let fake = Fake::new(vec![(201, json!({"success": true, "data": tx("pending")}))]);
    let c = client(fake.clone());
    let t = c
        .transactions()
        .collect(&CollectionRequest {
            amount: "250.00".into(),
            currency_code: "ZMW".into(),
            payment_rail_id: 3,
            party_identifier: Some("260977123456".into()),
            reference: "INV-1".into(),
            ..Default::default()
        })
        .unwrap();
    assert_eq!(t.status, "pending");
    let seen = fake.seen.lock().unwrap();
    let (method, url, headers, body) = &seen[0];
    assert_eq!(method, "POST");
    assert_eq!(
        url,
        "https://sandbox.sungakopay.com/v1.0.0/transactions/collection"
    );
    let h = |k: &str| headers.iter().find(|(n, _)| n == k).unwrap().1.clone();
    let body = body.clone().unwrap();
    assert!(String::from_utf8(body.clone())
        .unwrap()
        .contains(r#""amount":"250.00""#));
    let canonical = canonical_request(
        "POST",
        "/v1.0.0/transactions/collection",
        &h("X-Timestamp"),
        &h("X-Nonce"),
        &body,
    );
    assert_eq!(h("X-Signature"), sign("ak_sbox_secret", &canonical));
}

#[test]
fn payment_posts_are_never_retried() {
    let fake = Fake::new(vec![
        (503, json!({"code": "UNAVAILABLE", "message": "down"})),
        (201, json!({"data": tx("pending")})),
    ]);
    let err = client(fake.clone())
        .transactions()
        .collect(&CollectionRequest::default())
        .unwrap_err();
    assert!(err.is_retryable());
    assert_eq!(fake.seen.lock().unwrap().len(), 1);
}

#[test]
fn gets_retry_with_a_fresh_nonce() {
    let fake = Fake::new(vec![
        (0, json!(null)),
        (200, json!({"data": tx("successful")})),
    ]);
    assert_eq!(
        client(fake.clone())
            .transactions()
            .get("tx1")
            .unwrap()
            .status,
        "successful"
    );
    let seen = fake.seen.lock().unwrap();
    let nonce = |i: usize| {
        seen[i]
            .2
            .iter()
            .find(|(n, _)| n == "X-Nonce")
            .unwrap()
            .1
            .clone()
    };
    assert_eq!(seen.len(), 2);
    assert_ne!(nonce(0), nonce(1));
}

#[test]
fn api_errors_carry_code_and_trace() {
    let fake = Fake::new(vec![(
        409,
        json!({"code": "DUPLICATE_TRANSACTION", "message": "dup", "traceId": "t1"}),
    )]);
    let err = client(fake)
        .transactions()
        .collect(&CollectionRequest::default())
        .unwrap_err();
    assert!(err.is_duplicate());
    assert_eq!(err.to_string(), "dup (trace t1)");
}

#[test]
fn find_by_reference_matches_like_the_server() {
    let mut other = tx("pending");
    other["reference"] = json!("INV-10");
    let fake = Fake::new(vec![(
        200,
        json!({"data": [other, tx("pending")], "meta": {"pagination": {"page": 1}}}),
    )]);
    let found = client(fake.clone())
        .transactions()
        .find_by_reference(" inv-1 ")
        .unwrap()
        .unwrap();
    assert_eq!(found.reference, "INV-1");
    assert!(fake.seen.lock().unwrap()[0]
        .1
        .contains("reference=%20inv-1%20"));
}

#[test]
fn missing_fields_do_not_fail_decoding() {
    let fake = Fake::new(vec![(
        201,
        json!({"data": {"id": "tx9", "status": "pending"}}),
    )]);
    assert_eq!(
        client(fake)
            .transactions()
            .collect(&CollectionRequest::default())
            .unwrap()
            .id,
        "tx9"
    );
}

#[test]
fn key_must_match_environment() {
    assert!(SungakoPay::new("an_prod_x", "s", Environment::Sandbox).is_err());
    assert!(SungakoPay::new("an_sbox_x", "s", Environment::Production).is_err());
    assert!(SungakoPay::new("an_sbox_x", "s", Environment::Sandbox).is_ok());
    assert!(SungakoPay::new("", "s", Environment::Sandbox).is_err());
}

#[test]
fn path_parameters_are_encoded() {
    let fake = Fake::new(vec![(200, json!({"data": tx("pending")}))]);
    client(fake.clone()).transactions().get("a/../b").unwrap();
    assert!(fake.seen.lock().unwrap()[0]
        .1
        .ends_with("/transactions/a%2F..%2Fb"));
}
