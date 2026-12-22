<?php

// Copyright 2026 Sungako Technologies
// SPDX-License-Identifier: Apache-2.0

declare(strict_types=1);

namespace SungakoPay\Laravel\Http;

use Closure;
use Illuminate\Http\Request;
use SungakoPay\Exception\WebhookVerificationException;
use SungakoPay\Webhook;
use Symfony\Component\HttpFoundation\Response;

/**
 * Route middleware "sungakopay.webhook". Rejects a delivery that is not
 * signed with your webhook secret or is older than the tolerance, and puts
 * the verified event on the request as $request->attributes->get('sungakopay_event').
 *
 * Register the route in routes/api.php, which has no CSRF check (Laravel 11+:
 * run `php artisan install:api` once):
 *
 *     Route::post('/webhooks/sungakopay', SungakoPayWebhookController::class)
 *         ->middleware('sungakopay.webhook');
 *
 * Verification is only the first step: deduplicate by event id and confirm
 * the transaction with the API before fulfilling an order.
 */
final class VerifyWebhookSignature
{
    public function handle(Request $request, Closure $next): Response
    {
        $config = config('sungakopay');
        $secrets = array_values(array_filter([$config['webhook_secret'] ?? null, $config['webhook_secret_previous'] ?? null]));
        if ($secrets === []) {
            report(new \RuntimeException('SungakoPay: SUNGAKOPAY_WEBHOOK_SECRET is not set; rejecting webhook.'));
            return response()->json(['error' => 'webhook not configured'], 500);
        }
        try {
            $event = Webhook::verify($request->getContent(), $request->headers->all(), $secrets, (int) ($config['webhook_tolerance'] ?? 300));
        } catch (WebhookVerificationException $e) {
            return response()->json(['error' => 'invalid signature'], 400);
        }
        $request->attributes->set('sungakopay_event', $event);
        return $next($request);
    }
}
