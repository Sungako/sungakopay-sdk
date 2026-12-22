# SungakoPay for WooCommerce

A WooCommerce payment gateway for mobile money (MTN, Airtel, Zamtel) built on
the SungakoPay PHP SDK, which it bundles at the same version.

> **Pre-release (0.x).** Test in sandbox first. Not yet listed on WordPress.org:
> install the zip from the GitHub release.

## How it works

1. At checkout the customer picks their network and enters their number.
2. The plugin starts a collection for the order total (a decimal string from
   WooCommerce, never a float) with the reference `WC-<order>-<attempt>`, and
   puts the order on hold.
3. The customer approves on their phone. The thank-you page updates itself.
4. SungakoPay calls the webhook. The plugin verifies the signature, ignores
   repeats, **fetches the transaction from the API**, and only marks the order
   paid if the status, amount, currency and reference all match the order.
   Anything that does not match is put on hold for you to check.

If the outcome of starting a payment is unknown (timeout, 5xx), the plugin
looks it up by reference instead of charging again.

## Install

1. Download `sungakopay-woocommerce.zip` from the
   [latest release](https://github.com/Sungako/sungakopay-sdk/releases) and upload
   it under **Plugins → Add New → Upload Plugin**. Requires PHP 8.1+ and WooCommerce 8+.
2. **WooCommerce → Settings → Payments → SungakoPay**: choose Sandbox, paste a
   sandbox API key and secret, and the webhook secret.
3. In the SungakoPay dashboard set the webhook URL to
   `https://your-shop.example/wp-json/sungakopay/v1/webhook`.
4. Place a test order. When it works, switch to Production with production keys.
   A key from one environment is refused in the other.

## Development

```bash
./build.sh        # builds build/sungakopay-woocommerce.zip with ../php/src bundled
php ../php/vendor/bin/phpunit --bootstrap ../php/vendor/autoload.php tests
```

Apache-2.0. See LICENSE and NOTICE.
