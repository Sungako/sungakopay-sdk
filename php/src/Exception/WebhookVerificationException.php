<?php

// Copyright 2026 Sungako Technologies
// SPDX-License-Identifier: Apache-2.0

declare(strict_types=1);

namespace SungakoPay\Exception;

/** The webhook is missing headers, too old, or not signed with your secret. Respond 400. */
final class WebhookVerificationException extends \RuntimeException
{
}
