# SungakoPay for AI coding assistants

Two things make an assistant such as Claude Code, Cursor, GitHub Copilot or
Codex integrate SungakoPay correctly:

1. **[`sungakopay-rules.md`](sungakopay-rules.md):** the rules an integration
   must follow (server-side only, decimal-string amounts, references as
   idempotency keys, no automatic payment retries, webhook verification).
   Copy it into your project; the header says where each assistant reads it.
2. **The SungakoPay MCP server ([`@sungakopay/mcp`](../mcp)):** gives the
   assistant the integration guide, the API reference, webhook test tools and,
   optionally, read-only access to your sandbox account.

## Add the MCP server

Documentation and webhook tools need no credentials:

```bash
claude mcp add sungakopay -- npx -y @sungakopay/mcp          # Claude Code
```

Cursor (`.cursor/mcp.json`) and VS Code (`.vscode/mcp.json`, key `servers`):

```json
{
  "mcpServers": {
    "sungakopay": { "command": "npx", "args": ["-y", "@sungakopay/mcp"] }
  }
}
```

To let the assistant look up sandbox transactions, add **sandbox** credentials
as environment variables of the server (not in a file you commit):

```bash
claude mcp add sungakopay \
  -e SUNGAKOPAY_SANDBOX_API_KEY=... -e SUNGAKOPAY_SANDBOX_API_SECRET=... \
  -e SUNGAKOPAY_WEBHOOK_SECRET=whsec_... \
  -- npx -y @sungakopay/mcp
```

See the [MCP server README](../mcp/README.md) for every tool and the safety model.
