<?php
// Copyright 2026 Sungako Technologies
// SPDX-License-Identifier: Apache-2.0
//
// Pure decisions, without WordPress, so they can be unit tested. Amounts are
// handled as decimal strings only: no float ever touches money.

if (!defined('ABSPATH') && !defined('SUNGAKOPAY_WC_TESTING')) {
    exit;
}

final class SungakoPay_WC_Logic
{
    /**
     * The order total as the API's decimal string, for example "250.00".
     * Accepts WooCommerce's formatted total ("250", "250.5", "250.50").
     * Throws rather than guessing when the value is not a plain decimal.
     */
    public static function amount(string $total, int $decimals = 2): string
    {
        $total = trim($total);
        if (!preg_match('/^\d+(?:\.(\d+))?$/', $total, $m)) {
            throw new InvalidArgumentException('SungakoPay: order total is not a decimal amount.');
        }
        [$whole, $fraction] = array_pad(explode('.', $total, 2), 2, '');
        if (strlen($fraction) > $decimals) {
            if (rtrim(substr($fraction, $decimals), '0') !== '') {
                throw new InvalidArgumentException('SungakoPay: order total has more decimal places than the currency allows.');
            }
            $fraction = substr($fraction, 0, $decimals);
        }
        $whole = ltrim($whole, '0') === '' ? '0' : ltrim($whole, '0');
        return $decimals > 0 ? $whole . '.' . str_pad($fraction, $decimals, '0') : $whole;
    }

    /**
     * The payment reference for an order attempt. A failed payment needs a new
     * attempt number (references are unique per account); an ambiguous outcome
     * must reuse the same one so it can be looked up instead of paid twice.
     */
    public static function reference(int $orderId, int $attempt): string
    {
        return sprintf('WC-%d-%d', $orderId, max(1, $attempt));
    }

    /** Normalises a Zambian mobile number to 260XXXXXXXXX, or returns null. */
    public static function msisdn(string $input): ?string
    {
        $digits = preg_replace('/\D+/', '', $input) ?? '';
        if (preg_match('/^0(\d{9})$/', $digits, $m)) {
            $digits = '260' . $m[1];
        } elseif (preg_match('/^(\d{9})$/', $digits, $m)) {
            $digits = '260' . $m[1];
        }
        return preg_match('/^260[79]\d{8}$/', $digits) ? $digits : null;
    }

    /**
     * What to do with an order given the authoritative transaction (from
     * transactions->get, never from the webhook body alone).
     *
     * @param array{amount:string,currency:string,reference:string} $order
     * @param array<string,mixed> $tx
     * @return 'complete'|'fail'|'wait'|'review'
     */
    public static function decide(array $order, array $tx): string
    {
        $status = (string) ($tx['status'] ?? '');
        if (strcasecmp(trim((string) ($tx['reference'] ?? '')), trim($order['reference'])) !== 0) {
            return 'review';
        }
        if ($status === 'failed') {
            return 'fail';
        }
        if ($status !== 'successful') {
            return 'wait';
        }
        // Compare as strings in the same canonical form: never as floats.
        if ((string) ($tx['amount'] ?? '') !== $order['amount'] || strtoupper((string) ($tx['currencyCode'] ?? '')) !== strtoupper($order['currency'])) {
            return 'review';
        }
        return 'complete';
    }

    /** Whether an API key matches the chosen environment. */
    public static function keyMatchesEnvironment(string $apiKey, string $environment): bool
    {
        $isProd = str_starts_with($apiKey, 'an_prod_');
        $isSbox = str_starts_with($apiKey, 'an_sbox_');
        return $environment === 'production' ? $isProd : $isSbox;
    }
}
