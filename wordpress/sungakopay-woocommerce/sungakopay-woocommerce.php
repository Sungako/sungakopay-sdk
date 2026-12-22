<?php
/**
 * Plugin Name:       SungakoPay for WooCommerce
 * Plugin URI:        https://sungakopay.com/sdks
 * Description:       Accept mobile money payments in WooCommerce with SungakoPay.
 * Version:           0.2.1
 * Requires at least: 6.3
 * Requires PHP:      8.1
 * Author:            Sungako Technologies
 * Author URI:        https://sungakopay.com
 * License:           Apache-2.0
 * License URI:       https://www.apache.org/licenses/LICENSE-2.0
 * Text Domain:       sungakopay-woocommerce
 * WC requires at least: 8.0
 * WC tested up to:   9.5
 */

// Copyright 2026 Sungako Technologies
// SPDX-License-Identifier: Apache-2.0

if (!defined('ABSPATH')) {
    exit;
}

define('SUNGAKOPAY_WC_VERSION', '0.2.1');
define('SUNGAKOPAY_WC_FILE', __FILE__);

// The PHP SDK is bundled under lib/ by build.sh. If another plugin already
// loaded it, that copy is used.
spl_autoload_register(static function (string $class): void {
    if (!str_starts_with($class, 'SungakoPay\\')) {
        return;
    }
    $file = __DIR__ . '/lib/sungakopay-php/src/' . str_replace('\\', '/', substr($class, strlen('SungakoPay\\'))) . '.php';
    if (is_file($file)) {
        require $file;
    }
});

require_once __DIR__ . '/includes/class-sungakopay-logic.php';

add_action('before_woocommerce_init', static function (): void {
    if (class_exists(\Automattic\WooCommerce\Utilities\FeaturesUtil::class)) {
        \Automattic\WooCommerce\Utilities\FeaturesUtil::declare_compatibility('custom_order_tables', __FILE__, true);
    }
});

add_action('plugins_loaded', static function (): void {
    if (!class_exists('WC_Payment_Gateway')) {
        return;
    }
    require_once __DIR__ . '/includes/class-sungakopay-gateway.php';
    require_once __DIR__ . '/includes/class-sungakopay-rest.php';
    add_filter('woocommerce_payment_gateways', static function (array $gateways): array {
        $gateways[] = 'SungakoPay_WC_Gateway';
        return $gateways;
    });
    SungakoPay_WC_Rest::register();
});
