// Copyright 2026 Sungako Technologies
// SPDX-License-Identifier: Apache-2.0

// The integration guide and OpenAPI contract bundled with this package. They
// are copied from openapi/ at build time, so the answers an assistant gets
// match the published API version exactly and need no network access.

import { readFileSync } from "node:fs";
import { fileURLToPath } from "node:url";

const docsDir = new URL("./docs/", import.meta.url);

export interface Section {
  heading: string;
  level: number;
  body: string;
}

type Json = Record<string, unknown>;

export class Docs {
  readonly guide: string;
  readonly spec: Json;
  readonly sections: Section[];

  constructor(guide?: string, spec?: Json) {
    this.guide = guide ?? readFileSync(fileURLToPath(new URL("integration-guide.md", docsDir)), "utf8");
    this.spec = spec ?? (JSON.parse(readFileSync(fileURLToPath(new URL("openapi.json", docsDir)), "utf8")) as Json);
    this.sections = splitSections(this.guide);
  }

  get apiVersion(): string {
    return String((this.spec.info as Json | undefined)?.version ?? "unknown");
  }

  tableOfContents(): string {
    return this.sections.map((s) => `${"  ".repeat(Math.max(0, s.level - 2))}- ${s.heading}`).join("\n");
  }

  /** The section whose heading matches (case-insensitive, partial), with its subsections. */
  section(heading: string): string | null {
    const want = heading.trim().toLowerCase();
    const i = this.sections.findIndex((s) => s.heading.toLowerCase() === want) >= 0
      ? this.sections.findIndex((s) => s.heading.toLowerCase() === want)
      : this.sections.findIndex((s) => s.heading.toLowerCase().includes(want));
    if (i < 0) return null;
    const start = this.sections[i]!;
    const parts = [start];
    for (const s of this.sections.slice(i + 1)) {
      if (s.level <= start.level) break;
      parts.push(s);
    }
    return parts.map((s) => `${"#".repeat(s.level)} ${s.heading}\n${s.body}`).join("\n").trim();
  }

  /** Sections ranked by how many query words they contain; headings count double. */
  search(query: string, limit = 3): Section[] {
    const words = query.toLowerCase().split(/[^a-z0-9.\-_/]+/).filter((w) => w.length > 1);
    if (words.length === 0) return [];
    return this.sections
      .map((s) => {
        const h = s.heading.toLowerCase();
        const b = s.body.toLowerCase();
        const score = words.reduce((n, w) => n + (h.includes(w) ? 2 : 0) + (b.includes(w) ? 1 : 0), 0);
        return { s, score };
      })
      .filter((x) => x.score > 0)
      .sort((a, b) => b.score - a.score)
      .slice(0, limit)
      .map((x) => x.s);
  }

  operations(): { operationId: string; method: string; path: string; summary: string }[] {
    const out = [];
    for (const [path, item] of Object.entries((this.spec.paths ?? {}) as Record<string, Json>)) {
      for (const [method, op] of Object.entries(item)) {
        const o = op as Json;
        if (typeof o?.operationId !== "string") continue;
        out.push({ operationId: o.operationId, method: method.toUpperCase(), path: `/v1.0.0${path}`, summary: String(o.summary ?? "") });
      }
    }
    return out;
  }

  /** One operation with parameters, request body and responses, $refs resolved. */
  operation(operationId: string): Json | null {
    for (const [path, item] of Object.entries((this.spec.paths ?? {}) as Record<string, Json>)) {
      for (const [method, op] of Object.entries(item)) {
        const o = op as Json;
        if (o?.operationId !== operationId) continue;
        return this.resolve({ method: method.toUpperCase(), path: `/v1.0.0${path}`, ...o }, 0) as Json;
      }
    }
    return null;
  }

  schema(name: string): unknown {
    const schemas = ((this.spec.components as Json | undefined)?.schemas ?? {}) as Json;
    return name in schemas ? this.resolve(schemas[name], 0) : null;
  }

  private resolve(node: unknown, depth: number): unknown {
    if (Array.isArray(node)) return node.map((n) => this.resolve(n, depth));
    if (!node || typeof node !== "object") return node;
    const o = node as Json;
    if (typeof o.$ref === "string") {
      if (depth > 6) return { $ref: o.$ref };
      const target = o.$ref.replace(/^#\//, "").split("/").reduce<unknown>((n, k) => (n as Json | undefined)?.[k], this.spec);
      return this.resolve(target, depth + 1);
    }
    return Object.fromEntries(Object.entries(o).map(([k, v]) => [k, this.resolve(v, depth)]));
  }
}

function splitSections(markdown: string): Section[] {
  const sections: Section[] = [];
  let current: Section | null = null;
  let fenced = false;
  for (const line of markdown.split("\n")) {
    if (line.startsWith("```")) fenced = !fenced;
    const m = !fenced && /^(#{2,4})\s+(.*)$/.exec(line);
    if (m) {
      current = { heading: m[2]!.trim(), level: m[1]!.length, body: "" };
      sections.push(current);
    } else if (current) {
      current.body += `${line}\n`;
    }
  }
  return sections;
}
