=== SungakoPay for WooCommerce ===
Contributors: sungako
Tags: woocommerce, payments, mobile money, zambia, sungakopay
Requires at least: 6.3
Tested up to: 6.7
Requires PHP: 8.1
Stable tag: 0.2.1
License: Apache-2.0
License URI: https://www.apache.org/licenses/LICENSE-2.0

Accept MTN, Airtel and Zamtel mobile money in WooCommerce with SungakoPay.

== Description ==

Customers choose their network, enter their number and approve the payment on their phone. Orders are marked paid only after the plugin confirms the payment with the SungakoPay API: the status, amount, currency and reference must all match the order.

== Installation ==

1. Upload the plugin and activate it.
2. Go to WooCommerce > Settings > Payments > SungakoPay and enter your sandbox API key, secret and webhook secret.
3. Set your webhook URL in SungakoPay to https://your-shop.example/wp-json/sungakopay/v1/webhook

== Changelog ==

= 0.1.0 =
* First release.
