//! cargo run --example collect   (with SUNGAKOPAY_API_KEY and SUNGAKOPAY_API_SECRET set to sandbox keys)
use sungakopay::{CollectionRequest, Environment, SungakoPay};

fn main() -> Result<(), sungakopay::Error> {
    let sungako = SungakoPay::new(
        &std::env::var("SUNGAKOPAY_API_KEY").expect("SUNGAKOPAY_API_KEY"),
        &std::env::var("SUNGAKOPAY_API_SECRET").expect("SUNGAKOPAY_API_SECRET"),
        Environment::Sandbox,
    )?;
    let rail = sungako
        .payment_rails()
        .list(Some("mobile_money"))?
        .into_iter()
        .next()
        .expect("no rail");
    let request = CollectionRequest {
        amount: "10.00".into(),
        currency_code: "ZMW".into(),
        payment_rail_id: rail.id,
        party_identifier: Some("260977123456".into()),
        reference: format!("RUST-{}", sungakopay::uuid4()),
        ..Default::default()
    };
    let tx = match sungako.transactions().collect(&request) {
        Ok(tx) => tx,
        // Outcome unknown: look it up before sending again with the same reference.
        Err(e) if e.is_retryable() => match sungako
            .transactions()
            .find_by_reference(&request.reference)?
        {
            Some(tx) => tx,
            None => sungako.transactions().collect(&request)?,
        },
        Err(e) => return Err(e),
    };
    let done = sungako
        .transactions()
        .wait_for_final(&tx.id, std::time::Duration::from_secs(120))?;
    println!("{} {}", done.id, done.status);
    Ok(())
}
