#!/usr/bin/env bash
# Regenerates the generated layer of each SDK from openapi/openapi.yaml.
# Hand-written code (signing, errors, webhooks, idiomatic wrappers) is never
# touched. CI runs this and fails if the result differs from what is committed.
#
#   scripts/generate.sh            # every language
#   scripts/generate.sh go ts      # selected languages
#
# Generator versions are pinned so regeneration is reproducible.
set -euo pipefail
root="$(cd "$(dirname "$0")/.." && pwd)"
spec="$root/openapi/openapi.yaml"
OAPI_CODEGEN_VERSION=v2.5.1
OPENAPI_TYPESCRIPT_VERSION=7.13.0

generate_go() {
  (cd "$root/go" && go run "github.com/oapi-codegen/oapi-codegen/v2/cmd/oapi-codegen@$OAPI_CODEGEN_VERSION" \
    -config api/oapi-codegen.yaml "$spec")
  echo "go: regenerated go/api/api.gen.go"
}

generate_ts() {
  (cd "$root/typescript" && npx --yes "openapi-typescript@$OPENAPI_TYPESCRIPT_VERSION" "$spec" \
    --output src/generated/schema.ts --alphabetize >/dev/null)
  echo "ts: regenerated typescript/src/generated/schema.ts"
}

# PHP, Python, Dart, Rust, Java (and Kotlin, which wraps it), C#, Ruby and
# Swift: operation tables and response shapes, written by a
# small stdlib script that reads openapi/openapi.json (no third-party generator).
generate_tables() {
  python3 "$root/scripts/gen-tables.py" "$1"
}

# React and Vue share one polling core; each package gets a copy.
generate_web() {
  for pkg in react vue; do cp "$root/web-shared/status-core.ts" "$root/$pkg/src/status-core.ts"; done
  echo "web: copied web-shared/status-core.ts into react and vue"
}

langs=("$@")
[[ ${#langs[@]} -eq 0 ]] && langs=(go ts php python dart rust java csharp ruby swift web)
for lang in "${langs[@]}"; do
  case "$lang" in
    go) generate_go ;;
    ts|typescript) generate_ts ;;
    php|python|dart|rust|java|csharp|ruby|swift) generate_tables "$lang" ;;
    web) generate_web ;;
    *) echo "unknown language: $lang" >&2; exit 2 ;;
  esac
done
