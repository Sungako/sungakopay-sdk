<?php

// Copyright 2026 Sungako Technologies
// SPDX-License-Identifier: Apache-2.0

declare(strict_types=1);

namespace SungakoPay\Laravel;

use Illuminate\Support\ServiceProvider;
use SungakoPay\Client;

/** Registered automatically by Laravel package discovery. */
final class SungakoPayServiceProvider extends ServiceProvider
{
    public function register(): void
    {
        $this->mergeConfigFrom(__DIR__ . '/../../config/sungakopay.php', 'sungakopay');
        $this->app->singleton(Client::class, static function ($app): Client {
            $config = $app['config']['sungakopay'];
            if (empty($config['api_key']) || empty($config['api_secret'])) {
                throw new \RuntimeException('SungakoPay: set SUNGAKOPAY_API_KEY and SUNGAKOPAY_API_SECRET in .env.');
            }
            return new Client(
                apiKey: (string) $config['api_key'],
                apiSecret: (string) $config['api_secret'],
                environment: (string) ($config['environment'] ?? 'sandbox'),
                maxRetries: (int) ($config['max_retries'] ?? 2),
                timeoutSeconds: (float) ($config['timeout'] ?? 30),
                appInfo: $config['app_info'] ? 'laravel/' . $app->version() . ' ' . $config['app_info'] : 'laravel/' . $app->version(),
            );
        });
        $this->app->alias(Client::class, 'sungakopay');
    }

    public function boot(): void
    {
        if ($this->app->runningInConsole()) {
            $this->publishes([__DIR__ . '/../../config/sungakopay.php' => config_path('sungakopay.php')], 'sungakopay-config');
        }
        $this->app['router']->aliasMiddleware('sungakopay.webhook', Http\VerifyWebhookSignature::class);
    }
}
