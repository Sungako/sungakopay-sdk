#!/usr/bin/env bash
# Copies the SDK contract from the SungakoPay backend. The backend generates it
# (make swag_external) from controller/public_docs; nothing in this repository
# edits it by hand.
#
#   scripts/sync-spec.sh [path-to-sungakopay-backend]
#   scripts/sync-spec.sh https://sungakopay.com/developers   # published copy
set -euo pipefail
source="${1:-../sungakopay}"
root="$(cd "$(dirname "$0")/.." && pwd)"
files=(openapi.json openapi.yaml sdk-conformance.json integration-guide.md llms.txt)
for f in "${files[@]}"; do
  if [[ "$source" == http* ]]; then
    url="$source/$f"
    # The website serves llms.txt from its root, where AI assistants look for it.
    [[ "$f" == llms.txt ]] && url="${source%/developers}/llms.txt"
    curl -fsSL "$url" -o "$root/openapi/$f"
  else
    cp "$source/docs/external/$f" "$root/openapi/$f"
  fi
done
version="$(python3 -c 'import json,sys;print(json.load(open(sys.argv[1]))["info"]["version"])' "$root/openapi/openapi.json")"
digest="$(shasum -a 256 "$root/openapi/openapi.json" | cut -c1-16)"
printf 'api_version=%s\nspec_sha256=%s\n' "$version" "$digest" > "$root/openapi/SPEC_VERSION"
echo "Synced API $version (spec $digest). Run scripts/generate.sh next."
