# SungakoPay SDKs

Official client libraries for the [SungakoPay](https://sungakopay.com) Partner API.

Every package is released together at the same version (see [RELEASING.md](RELEASING.md)).
All of them are published on the registries below. While versions start with 0, a
minor release can include breaking changes.

| Language / framework | Directory | Package |
|---|---|---|
| Node.js / TypeScript (Express, Fastify, Bun, Deno, edge) | [`typescript/`](typescript) | npm `@sungakopay/sdk` |
| Next.js (App Router) | [`nextjs/`](nextjs) | npm `@sungakopay/nextjs` |
| React (payment status, browser) | [`react/`](react) | npm `@sungakopay/react` |
| Vue / Nuxt (payment status, browser) | [`vue/`](vue) | npm `@sungakopay/vue` |
| PHP / Laravel | [`php/`](php) | Packagist `sungakopay/sungakopay-php` |
| WordPress / WooCommerce | [`wordpress/`](wordpress) | `sungakopay-woocommerce.zip` (GitHub release) |
| Python (Django, Flask, FastAPI) | [`python/`](python) | PyPI `sungakopay` |
| Go | [`go/`](go) | `github.com/Sungako/sungakopay-sdk/go` |
| Java (Spring, Quarkus, plain Java 11+) | [`java/`](java) | Maven `com.sungakopay:sungakopay-java` |
| Kotlin (coroutines, Ktor) | [`kotlin/`](kotlin) | Maven `com.sungakopay:sungakopay-kotlin` |
| C# / .NET 8 (ASP.NET Core) | [`csharp/`](csharp) | NuGet `SungakoPay` |
| Ruby (Rails, Sinatra) | [`ruby/`](ruby) | RubyGems `sungakopay` |
| Rust | [`rust/`](rust) | crates.io `sungakopay` |
| Swift (server: Vapor, Hummingbird) | [`swift/`](swift) (package at the repository root) | SwiftPM |
| Dart (server) and Flutter POS terminals | [`dart/`](dart) | pub.dev `sungakopay` |

React and Vue packages run in the browser and hold no keys: they poll your
own backend for a payment's status.

### For AI coding assistants

| | Directory | Package |
|---|---|---|
| MCP server | [`mcp/`](mcp) | npm `@sungakopay/mcp` |
| Rules file | [`ai/`](ai) | Copy `ai/sungakopay-rules.md` into your project |

## How these SDKs are built

The API is the source of truth. Nothing in this repository re-implements
payment logic.

```
SungakoPay backend (controller/public_docs)
  └─ make swag_external ─► docs/external/openapi.{json,yaml}   OpenAPI 3.0 contract
                           docs/external/sdk-conformance.json  signing vectors from server code
        └─ scripts/sync-spec.sh ─► openapi/
              └─ scripts/generate.sh ─► go/api, typescript/src/generated, php/src/Generated,
                                        python/.../_generated.py, dart/lib/src/generated, rust/src/generated.rs,
                                        java/.../generated, csharp/.../Generated, ruby/.../generated.rb,
                                        swift/.../Generated                                   (generated)
                                          + signing, errors, retries, webhooks, idiomatic API (hand-written)
```

- **Generated:** models, request and response types, and the operation list
  (Go and TypeScript by pinned OpenAPI generators; PHP, Python, Dart, Rust,
  Java, C#, Ruby and Swift by `scripts/gen-tables.py`, a small standard-library
  script). Kotlin wraps the Java SDK; Next.js wraps the TypeScript SDK; the
  WordPress plugin bundles the PHP SDK of the same release.
  When the API changes, regenerate. The TypeScript build fails if an operation
  is added or removed and not routed.
- **Hand-written, per language:** request signing, the error type, safe
  retries, webhook verification and a small idiomatic surface
  (`client.Transactions.Collect`, `sungako.transactions.collect`).
- **Shared tests:** every SDK verifies `openapi/sdk-conformance.json`, which the
  backend generates from its own signing functions. If an SDK signs differently
  from the server, its tests fail.

## Principles

- SDKs make authorised operations easier. They never bypass authentication,
  merchant permissions, capabilities or payment approval controls, and they
  never wrap merchant-portal (session) endpoints.
- Server-side only. The TypeScript SDK refuses to start in a browser, the
  Swift SDK does not build for iOS, and the Dart SDK refuses to run in Flutter
  except in terminal mode (`SungakoPay.terminal`), which signs with a POS
  terminal's own bound credentials.
- A key only works in the environment it was created in. Every SDK refuses a
  production key with a sandbox base URL (and the reverse) before sending
  anything, and the API rejects it with 401 regardless.
- Amounts are decimal strings. SDKs never convert, round or compute money.
- Payment-creating POSTs are never retried automatically. After a timeout,
  look the payment up by its `reference` (`FindByReference` /
  `findByReference`) before deciding to submit again, with the same reference.

## Working on the SDKs

```bash
scripts/sync-spec.sh ../sungakopay   # copy the contract from the backend
scripts/generate.sh                  # regenerate every language
(cd go && go test ./...)
npm ci && npm test --workspaces       # typescript, mcp, react, vue, nextjs
(cd php && composer install && vendor/bin/phpunit)
(cd python && PYTHONPATH=src python -m unittest discover -s tests)
(cd dart && dart pub get && dart test)
(cd rust && cargo test)
(cd java && mvn install) && (cd kotlin && mvn verify)
(cd csharp && dotnet test tests/SungakoPay.Tests)
(cd ruby && ruby -Ilib test/sdk_test.rb)
swift test
(cd wordpress && ./build.sh)
scripts/version.py check             # every package on the same version
```

See [RELEASING.md](RELEASING.md) for versioning, changelogs and publishing,
and [SECURITY.md](SECURITY.md) to report a vulnerability.

## Licence

Apache License 2.0. See [LICENSE](LICENSE) and [NOTICE](NOTICE).
