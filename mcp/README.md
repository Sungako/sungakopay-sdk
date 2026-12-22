# SungakoPay MCP server

A [Model Context Protocol](https://modelcontextprotocol.io) server that helps
AI coding assistants integrate [SungakoPay](https://sungakopay.com) correctly.

> **Pre-release (0.x).**

## Tools

| Tool | Needs | What it does |
|---|---|---|
| `sungakopay_docs_search` | nothing | Searches the integration guide |
| `sungakopay_docs_section` | nothing | Reads a guide section, or lists them |
| `sungakopay_api_reference` | nothing | Lists operations; details of one operation or model |
| `sungakopay_webhook_build_test_event` | webhook secret | Builds a signed test webhook and a curl command for your local handler |
| `sungakopay_webhook_verify` | webhook secret | Checks a body and signature, and explains common failures |
| `sungakopay_list_payment_rails` | sandbox key | Payment channels available to the sandbox account |
| `sungakopay_get_transaction` | sandbox key | A sandbox transaction's current state |
| `sungakopay_find_transaction_by_reference` | sandbox key | Looks a payment up after a timeout |
| `sungakopay_list_transactions` | sandbox key | Recent sandbox transactions |
| `sungakopay_sandbox_collect`, `sungakopay_sandbox_disburse` | sandbox key + opt-in | Create simulated payments |

The guide and the OpenAPI contract are bundled in the package, so the
documentation tools work offline and match the package's API version.

## Install

```bash
claude mcp add sungakopay -- npx -y @sungakopay/mcp
```

For Cursor, VS Code and others, and for adding credentials, see
[`ai/README.md`](../ai/README.md).

| Variable | Purpose |
|---|---|
| `SUNGAKOPAY_SANDBOX_API_KEY`, `SUNGAKOPAY_SANDBOX_API_SECRET` | Enable the sandbox API tools |
| `SUNGAKOPAY_WEBHOOK_SECRET` | Default secret for the webhook tools (sandbox endpoint) |
| `SUNGAKOPAY_MCP_ALLOW_SANDBOX_PAYMENTS=true` | Also register the two payment-creating tools |
| `SUNGAKOPAY_MCP_BASE_URL` | Sandbox host or a local mock (`http://localhost`) only |

## Safety model

- **Sandbox only.** The API client is pinned to
  `https://sandbox.sungakopay.com/v1.0.0`; the base URL override accepts only
  that host or localhost. Use sandbox credentials only: the public API has no
  field that proves a key is a sandbox key, which is why payment creation is
  a separate, explicit opt-in and is off by default.
- **Secrets stay in the environment.** API credentials are never accepted as
  tool arguments, never returned in tool output, and are redacted from error
  messages.
- **No automatic payment retries.** A payment tool sends its request once. On
  an unknown outcome the assistant is told to look the reference up before
  trying again; on a duplicate, to use the original.
- **Read-only tools are annotated `readOnlyHint`**, so clients can run them
  without asking; payment tools are not, so clients ask before each call.
- Locally built webhooks are marked as tests (`evt_local_` ids,
  `environment: "development"`) so they cannot be mistaken for real deliveries.

## Licence

Apache License 2.0. See [LICENSE](LICENSE) and [NOTICE](NOTICE).
