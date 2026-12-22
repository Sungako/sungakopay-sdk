#!/usr/bin/env node
// Copyright 2026 Sungako Technologies
// SPDX-License-Identifier: Apache-2.0

// stdio entry point: `npx -y @sungakopay/mcp`. Logs go to stderr; stdout
// carries the protocol only.

import { StdioServerTransport } from "@modelcontextprotocol/sdk/server/stdio.js";

import { configFromEnv, createServer } from "./server.js";

const config = configFromEnv();
const server = createServer(config);
await server.connect(new StdioServerTransport());

const api = config.apiKey && config.apiSecret ? (config.allowSandboxPayments ? "sandbox API, payments enabled" : "sandbox API, read-only") : "docs and webhook tools only";
console.error(`sungakopay-mcp ready (${api}).`);
