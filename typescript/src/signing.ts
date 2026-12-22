// Copyright 2026 Sungako Technologies
// SPDX-License-Identifier: Apache-2.0

const encoder = new TextEncoder();

function subtle(): SubtleCrypto {
  const c = (globalThis as { crypto?: Crypto }).crypto;
  if (!c?.subtle) {
    throw new Error("SungakoPay: Web Crypto is unavailable. Use Node.js 20 or later, Bun, Deno or an edge runtime.");
  }
  return c.subtle;
}

function toHex(buffer: ArrayBuffer): string {
  return Array.from(new Uint8Array(buffer), (b) => b.toString(16).padStart(2, "0")).join("");
}

function concat(...parts: Uint8Array[]): Uint8Array {
  const out = new Uint8Array(parts.reduce((n, p) => n + p.length, 0));
  let offset = 0;
  for (const p of parts) {
    out.set(p, offset);
    offset += p.length;
  }
  return out;
}

/** Lowercase hex HMAC-SHA256 of message bytes. */
export async function hmacSha256Hex(secret: string, message: Uint8Array): Promise<string> {
  const key = await subtle().importKey("raw", encoder.encode(secret), { name: "HMAC", hash: "SHA-256" }, false, ["sign"]);
  return toHex(await subtle().sign("HMAC", key, message as BufferSource));
}

/**
 * The bytes SungakoPay signs: METHOD, PATH, TIMESTAMP, NONCE and BODY joined
 * by "\n". PATH includes /v1.0.0 and excludes the query string. BODY is the
 * exact bytes sent.
 */
export function canonicalRequest(method: string, path: string, timestamp: string, nonce: string, body: Uint8Array | string = ""): Uint8Array {
  const bodyBytes = typeof body === "string" ? encoder.encode(body) : body;
  return concat(encoder.encode(`${method.toUpperCase()}\n${path}\n${timestamp}\n${nonce}\n`), bodyBytes);
}

/** Authentication headers for one request. Use a fresh nonce every attempt. */
export async function signedHeaders(opts: {
  apiKey: string;
  apiSecret: string;
  method: string;
  path: string;
  body?: Uint8Array | string;
  timestamp?: number;
  nonce?: string;
}): Promise<Record<string, string>> {
  const timestamp = String(opts.timestamp ?? Math.floor(Date.now() / 1000));
  const nonce = opts.nonce ?? crypto.randomUUID();
  const signature = await hmacSha256Hex(opts.apiSecret, canonicalRequest(opts.method, opts.path, timestamp, nonce, opts.body ?? ""));
  return { "X-Api-Key": opts.apiKey, "X-Timestamp": timestamp, "X-Nonce": nonce, "X-Signature": signature };
}

/** Constant-time string comparison. */
export function timingSafeEqual(a: string, b: string): boolean {
  const x = encoder.encode(a);
  const y = encoder.encode(b);
  let diff = x.length ^ y.length;
  for (let i = 0; i < Math.max(x.length, y.length); i++) diff |= (x[i] ?? 0) ^ (y[i] ?? 0);
  return diff === 0;
}

export { encoder as _encoder, concat as _concat };
