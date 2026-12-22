<!--
SungakoPay rules for AI coding assistants. Copy this file into your project:
  Claude Code      CLAUDE.md (paste) or .claude/rules/sungakopay.md
  Cursor           .cursor/rules/sungakopay.mdc
  GitHub Copilot   .github/copilot-instructions.md (paste)
  Codex / others   AGENTS.md (paste)
Source: https://github.com/Sungako/sungakopay-sdk/blob/main/ai/sungakopay-rules.md
-->

# Integrating SungakoPay

SungakoPay is a Zambian payments API (mobile money, cards, payouts). Before
writing integration code, read the integration guide:
https://sungakopay.com/developers/integration-guide.md (index for assistants:
https://sungakopay.com/developers/llms.txt). If the SungakoPay MCP server is
available, use `sungakopay_docs_search` and `sungakopay_api_reference` instead
of guessing endpoints or fields.

## Use the official SDK for the language

| Stack | Package |
|---|---|
| Node.js, Bun, Deno, edge | `npm install @sungakopay/sdk` |
| PHP / Laravel | `composer require sungakopay/sungakopay-php` |
| Python | `pip install sungakopay` |
| Go | `go get github.com/Sungako/sungakopay-sdk/go` |
| Dart backend | `dart pub add sungakopay` |

Do not hand-write HMAC signing when an SDK exists for the stack.

## Rules that must not be broken

1. **Server-side only.** Never put the API key or secret in a browser, a mobile
   app (including Flutter) or client-side code. Apps call the merchant's own
   backend; the backend calls SungakoPay.
2. **Secrets from the environment.** Read `SUNGAKOPAY_API_KEY`,
   `SUNGAKOPAY_API_SECRET` and `SUNGAKOPAY_WEBHOOK_SECRET` from environment
   variables or a secret manager. Never commit them, log them or print them.
3. **Sandbox first.** Default to `environment: sandbox` and
   `https://sandbox.sungakopay.com/v1.0.0`. Switching to production is the
   merchant's decision, not the assistant's.
4. **Amounts are decimal strings in major units:** `"250.00"`, never `250`,
   `250.0` or minor units. Never compute money with floating point; keep
   amounts as strings or use a decimal type.
5. **One unique `reference` per payment, stored before the request.** It is the
   idempotency key: a reused reference returns `409 DUPLICATE_TRANSACTION`.
6. **Never retry a payment POST automatically.** After a timeout, network error
   or 5xx, the outcome is unknown: look the payment up by reference
   (`findByReference`) and only submit again, with the same reference, if no
   transaction exists.
7. **A created payment is usually `pending`.** Only `successful` means paid.
   Fulfil orders from a verified webhook or `GET /transactions/{id}`, never
   from the create response or a client-side redirect.
8. **Webhooks:** verify `SungakoPay-Signature` on the raw request body (not
   re-serialised JSON) with the SDK's verify function; reject timestamps older
   than 5 minutes; respond 2xx quickly; deduplicate by `SungakoPay-Event-Id`
   (a valid signature does not mean the event is new); confirm the transaction
   with `GET /transactions/{id}` before fulfilling; ignore events whose
   `environment` does not match the deployment.
9. **Do not bypass controls.** Do not work around permission, capability,
   limit or approval errors; surface them to the merchant. Handle errors by
   their `code` and log the `traceId`.
10. **Never collect raw card numbers, CVV or PINs.** Card payments use
    SungakoPay's hosted flow.

## Before finishing an integration

- Run it against the sandbox, including a failed payment and a timeout.
- Send a signed test webhook to the handler (MCP tool
  `sungakopay_webhook_build_test_event`, or "Send test event" in the dashboard).
- Walk through the go-live checklist in the integration guide.
