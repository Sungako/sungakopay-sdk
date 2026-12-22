<?php
// Copyright 2026 Sungako Technologies
// SPDX-License-Identifier: Apache-2.0

if (!defined('ABSPATH')) {
    exit;
}

use SungakoPay\Client;
use SungakoPay\Exception\SungakoPayException;

final class SungakoPay_WC_Gateway extends WC_Payment_Gateway
{
    public const META_TX = '_sungakopay_transaction_id';
    public const META_REF = '_sungakopay_reference';
    public const META_ATTEMPT = '_sungakopay_attempt';

    public function __construct()
    {
        $this->id = 'sungakopay';
        $this->method_title = 'SungakoPay';
        $this->method_description = 'Mobile money payments with SungakoPay. The customer approves the payment on their phone.';
        $this->has_fields = true;
        $this->supports = ['products'];
        $this->init_form_fields();
        $this->init_settings();
        $this->title = $this->get_option('title');
        $this->description = $this->get_option('description');
        add_action('woocommerce_update_options_payment_gateways_' . $this->id, [$this, 'process_admin_options']);
        add_action('woocommerce_thankyou_' . $this->id, [$this, 'thankyou']);
    }

    public function init_form_fields(): void
    {
        $this->form_fields = [
            'enabled' => ['title' => 'Enable', 'type' => 'checkbox', 'label' => 'Enable SungakoPay', 'default' => 'no'],
            'title' => ['title' => 'Title', 'type' => 'text', 'default' => 'Mobile money'],
            'description' => ['title' => 'Description', 'type' => 'textarea', 'default' => 'Pay with MTN, Airtel or Zamtel mobile money. Approve the payment on your phone.'],
            'environment' => ['title' => 'Environment', 'type' => 'select', 'default' => 'sandbox',
                'options' => ['sandbox' => 'Sandbox (no real money)', 'production' => 'Production (real money)'],
                'description' => 'Keys only work in the environment they were created in.'],
            'api_key' => ['title' => 'API key', 'type' => 'text', 'description' => 'Starts an_sbox_ (sandbox) or an_prod_ (production).'],
            'api_secret' => ['title' => 'API secret', 'type' => 'password'],
            'webhook_secret' => ['title' => 'Webhook secret', 'type' => 'password',
                'description' => 'Set your webhook URL in SungakoPay to ' . esc_html(rest_url('sungakopay/v1/webhook'))],
        ];
    }

    /** Rejects a key that does not match the chosen environment before saving. */
    public function validate_api_key_field($key, $value)
    {
        $value = trim((string) $value);
        $env = isset($_POST[$this->get_field_key('environment')]) ? sanitize_text_field(wp_unslash($_POST[$this->get_field_key('environment')])) : 'sandbox'; // phpcs:ignore WordPress.Security.NonceVerification -- WooCommerce verifies the settings nonce.
        if ($value !== '' && !SungakoPay_WC_Logic::keyMatchesEnvironment($value, $env)) {
            WC_Admin_Settings::add_error('SungakoPay: this API key belongs to another environment. Keys only work where they were created.');
            return $this->get_option('api_key');
        }
        return $value;
    }

    public function client(): Client
    {
        return new Client(
            $this->get_option('api_key'),
            $this->get_option('api_secret'),
            $this->get_option('environment', 'sandbox'),
            appInfo: 'sungakopay-woocommerce/' . SUNGAKOPAY_WC_VERSION,
        );
    }

    /** @return array<int, array<string, mixed>> mobile money rails, cached for an hour */
    private function rails(): array
    {
        $cached = get_transient('sungakopay_rails_' . $this->get_option('environment'));
        if (is_array($cached)) {
            return $cached;
        }
        try {
            $rails = $this->client()->paymentRails->list('mobile_money');
        } catch (Throwable $e) {
            return [];
        }
        set_transient('sungakopay_rails_' . $this->get_option('environment'), $rails, HOUR_IN_SECONDS);
        return $rails;
    }

    public function payment_fields(): void
    {
        if ($this->description) {
            echo wpautop(wp_kses_post($this->description));
        }
        echo '<p class="form-row form-row-wide"><label for="sungakopay_rail">Network <span class="required">*</span></label><select id="sungakopay_rail" name="sungakopay_rail">';
        foreach ($this->rails() as $rail) {
            printf('<option value="%d">%s</option>', (int) $rail['id'], esc_html((string) $rail['name']));
        }
        echo '</select></p>';
        echo '<p class="form-row form-row-wide"><label for="sungakopay_phone">Mobile money number <span class="required">*</span></label>';
        echo '<input id="sungakopay_phone" name="sungakopay_phone" type="tel" autocomplete="tel" placeholder="097 123 4567" /></p>';
    }

    public function validate_fields(): bool
    {
        // phpcs:disable WordPress.Security.NonceVerification -- WooCommerce verifies the checkout nonce.
        $phone = SungakoPay_WC_Logic::msisdn(sanitize_text_field(wp_unslash($_POST['sungakopay_phone'] ?? '')));
        if ($phone === null) {
            wc_add_notice('Enter a valid Zambian mobile money number.', 'error');
            return false;
        }
        if ((int) ($_POST['sungakopay_rail'] ?? 0) <= 0) {
            wc_add_notice('Choose your mobile money network.', 'error');
            return false;
        }
        // phpcs:enable
        return true;
    }

    public function process_payment($order_id): array
    {
        $order = wc_get_order($order_id);
        // phpcs:disable WordPress.Security.NonceVerification -- WooCommerce verifies the checkout nonce.
        $phone = SungakoPay_WC_Logic::msisdn(sanitize_text_field(wp_unslash($_POST['sungakopay_phone'] ?? ''))) ?? '';
        $railId = (int) ($_POST['sungakopay_rail'] ?? 0);
        // phpcs:enable
        $client = $this->client();

        // A payment already in progress for this order: never start a second one.
        $existing = (string) $order->get_meta(self::META_TX);
        if ($existing !== '') {
            try {
                $tx = $client->transactions->get($existing);
                if ($tx['status'] === 'pending') {
                    wc_add_notice('A payment for this order is waiting for approval on your phone.', 'notice');
                    return ['result' => 'success', 'redirect' => $this->get_return_url($order)];
                }
                if ($tx['status'] === 'successful') {
                    return ['result' => 'success', 'redirect' => $this->get_return_url($order)];
                }
            } catch (Throwable $e) {
                wc_add_notice('We could not check the earlier payment for this order. Please try again in a moment.', 'error');
                return ['result' => 'failure'];
            }
            // The earlier attempt failed: the next one needs a new reference.
            $order->update_meta_data(self::META_ATTEMPT, (int) $order->get_meta(self::META_ATTEMPT) + 1);
            $order->delete_meta_data(self::META_TX);
        }

        $attempt = max(1, (int) $order->get_meta(self::META_ATTEMPT));
        $reference = SungakoPay_WC_Logic::reference((int) $order->get_id(), $attempt);
        $order->update_meta_data(self::META_ATTEMPT, $attempt);
        $order->update_meta_data(self::META_REF, $reference);
        $order->save();

        $request = [
            'amount' => SungakoPay_WC_Logic::amount((string) $order->get_total(), wc_get_price_decimals()),
            'currencyCode' => $order->get_currency(),
            'paymentRailId' => $railId,
            'partyIdentifier' => $phone,
            'reference' => $reference,
            'description' => 'Order ' . $order->get_order_number(),
        ];

        try {
            $tx = $client->transactions->collect($request);
        } catch (SungakoPayException $e) {
            if (!$e->isRetryable() && !$e->isDuplicate()) {
                wc_add_notice('The payment could not be started: ' . esc_html($e->getMessage()), 'error');
                return ['result' => 'failure'];
            }
            // Outcome unknown, or already created: look it up, never pay twice.
            try {
                $tx = $client->transactions->findByReference($reference);
            } catch (Throwable $lookup) {
                $tx = null;
            }
            if ($tx === null) {
                wc_add_notice('We could not confirm whether the payment started. Please try again: you will not be charged twice.', 'error');
                return ['result' => 'failure'];
            }
        }

        $order->update_meta_data(self::META_TX, (string) $tx['id']);
        $order->set_transaction_id((string) $tx['id']);
        $order->update_status('on-hold', 'SungakoPay: waiting for the customer to approve the payment on their phone.');
        $order->save();
        WC()->cart?->empty_cart();
        return ['result' => 'success', 'redirect' => $this->get_return_url($order)];
    }

    public function thankyou($order_id): void
    {
        $order = wc_get_order($order_id);
        if (!$order || $order->is_paid()) {
            return;
        }
        $url = add_query_arg(['order' => $order->get_id(), 'key' => $order->get_order_key()], rest_url('sungakopay/v1/status'));
        echo '<p id="sungakopay-status">Approve the payment on your phone. This page updates when it is done.</p>';
        printf(
            '<script>(function(){var n=0,u=%s;function t(){fetch(u,{credentials:"same-origin"}).then(function(r){return r.json()}).then(function(d){if(d.status==="successful"||d.status==="failed"){location.reload();}else if(++n<120){setTimeout(t,4000);}}).catch(function(){if(++n<120)setTimeout(t,4000);});}setTimeout(t,4000);})();</script>',
            wp_json_encode($url)
        );
    }
}
