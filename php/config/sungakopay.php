<?php

// Copyright 2026 Sungako Technologies
// SPDX-License-Identifier: Apache-2.0

// Publish with: php artisan vendor:publish --tag=sungakopay-config
// Keep every value in .env. Never commit secrets.
return [
    'api_key' => env('SUNGAKOPAY_API_KEY'),
    'api_secret' => env('SUNGAKOPAY_API_SECRET'),

    // 'sandbox' (simulated rails, no real money) or 'production'.
    'environment' => env('SUNGAKOPAY_ENVIRONMENT', 'sandbox'),

    // During a rotation set SUNGAKOPAY_WEBHOOK_SECRET_PREVIOUS to the old secret
    // until every delivery is signed with the new one.
    'webhook_secret' => env('SUNGAKOPAY_WEBHOOK_SECRET'),
    'webhook_secret_previous' => env('SUNGAKOPAY_WEBHOOK_SECRET_PREVIOUS'),
    'webhook_tolerance' => (int) env('SUNGAKOPAY_WEBHOOK_TOLERANCE', 300),

    'timeout' => (float) env('SUNGAKOPAY_TIMEOUT', 30),
    'max_retries' => (int) env('SUNGAKOPAY_MAX_RETRIES', 2),
    'app_info' => env('APP_NAME'),
];
