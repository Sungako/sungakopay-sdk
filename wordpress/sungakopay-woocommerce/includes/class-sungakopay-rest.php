<?php
// Copyright 2026 Sungako Technologies
// SPDX-License-Identifier: Apache-2.0

if (!defined('ABSPATH')) {
    exit;
}

use SungakoPay\Exception\WebhookVerificationException;
use SungakoPay\Webhook;

final class SungakoPay_WC_Rest
{
    public static function register(): void
    {
        add_action('rest_api_init', static function (): void {
            // Authenticated by the webhook signature, not by a WordPress login.
            register_rest_route('sungakopay/v1', '/webhook', [
                'methods' => 'POST',
                'callback' => [self::class, 'webhook'],
                'permission_callback' => '__return_true',
            ]);
            // Authorised by the order key, which only the customer's thank-you page has.
            register_rest_route('sungakopay/v1', '/status', [
                'methods' => 'GET',
                'callback' => [self::class, 'status'],
                'permission_callback' => '__return_true',
            ]);
        });
    }

    private static function gateway(): ?SungakoPay_WC_Gateway
    {
        $gateways = WC()->payment_gateways()->payment_gateways();
        return $gateways['sungakopay'] ?? null;
    }

    public static function webhook(WP_REST_Request $request): WP_REST_Response
    {
        $gateway = self::gateway();
        $secret = $gateway ? (string) $gateway->get_option('webhook_secret') : '';
        if ($secret === '') {
            return new WP_REST_Response(['error' => 'webhook secret not configured'], 500);
        }
        $headers = [];
        foreach ($request->get_headers() as $name => $values) {
            $headers[str_replace('_', '-', $name)] = $values[0] ?? '';
        }
        try {
            // The raw body, exactly as signed.
            $event = Webhook::verify($request->get_body(), $headers, $secret);
        } catch (WebhookVerificationException $e) {
            return new WP_REST_Response(['error' => 'invalid signature'], 400);
        }
        if (($event['type'] ?? '') === 'webhook.test') {
            return new WP_REST_Response(['received' => true], 200);
        }
        // Deduplicate: SungakoPay may deliver an event more than once.
        $seenKey = 'sungakopay_evt_' . md5((string) ($event['id'] ?? ''));
        if (get_transient($seenKey)) {
            return new WP_REST_Response(['received' => true, 'duplicate' => true], 200);
        }
        $txId = (string) ($event['data']['transaction']['id'] ?? '');
        if ($txId === '') {
            return new WP_REST_Response(['received' => true], 200);
        }
        $orders = wc_get_orders(['limit' => 1, 'meta_key' => SungakoPay_WC_Gateway::META_TX, 'meta_value' => $txId]); // phpcs:ignore WordPress.DB.SlowDBQuery
        $order = $orders[0] ?? null;
        if (!$order) {
            return new WP_REST_Response(['received' => true], 200);
        }
        try {
            // The webhook says something happened; the API says what is true.
            self::apply($order, $gateway->client()->transactions->get($txId));
        } catch (Throwable $e) {
            // 5xx makes SungakoPay retry the delivery later.
            return new WP_REST_Response(['error' => 'try again'], 503);
        }
        set_transient($seenKey, 1, 7 * DAY_IN_SECONDS);
        return new WP_REST_Response(['received' => true], 200);
    }

    /** @param array<string,mixed> $tx */
    public static function apply(WC_Order $order, array $tx): void
    {
        if ($order->is_paid()) {
            return;
        }
        $decision = SungakoPay_WC_Logic::decide([
            'amount' => SungakoPay_WC_Logic::amount((string) $order->get_total(), wc_get_price_decimals()),
            'currency' => $order->get_currency(),
            'reference' => (string) $order->get_meta(SungakoPay_WC_Gateway::META_REF),
        ], $tx);
        switch ($decision) {
            case 'complete':
                $order->payment_complete((string) $tx['id']);
                $order->add_order_note('SungakoPay: payment ' . $tx['id'] . ' successful.');
                break;
            case 'fail':
                $order->update_status('failed', 'SungakoPay: payment failed. ' . (string) ($tx['failureReason'] ?? ''));
                break;
            case 'review':
                $order->update_status('on-hold', 'SungakoPay: payment ' . $tx['id'] . ' does not match this order (amount, currency or reference). Check it before shipping.');
                break;
        }
    }

    public static function status(WP_REST_Request $request): WP_REST_Response
    {
        $order = wc_get_order((int) $request->get_param('order'));
        if (!$order || !hash_equals($order->get_order_key(), (string) $request->get_param('key'))) {
            return new WP_REST_Response(['error' => 'not found'], 404);
        }
        if ($order->is_paid()) {
            return new WP_REST_Response(['status' => 'successful'], 200);
        }
        if ($order->has_status('failed')) {
            return new WP_REST_Response(['status' => 'failed'], 200);
        }
        $txId = (string) $order->get_meta(SungakoPay_WC_Gateway::META_TX);
        $gateway = self::gateway();
        if ($txId === '' || !$gateway) {
            return new WP_REST_Response(['status' => 'pending'], 200);
        }
        try {
            // Also settles the order if the webhook has not arrived yet.
            $tx = $gateway->client()->transactions->get($txId);
            self::apply($order, $tx);
            return new WP_REST_Response(['status' => $order->is_paid() ? 'successful' : (string) $tx['status']], 200);
        } catch (Throwable $e) {
            return new WP_REST_Response(['status' => 'pending'], 200);
        }
    }
}
