#!/usr/bin/env bash
# Tags the current main commit as vX.Y.Z (from VERSION) plus go/vX.Y.Z (the Go
# module lives in go/, so Go needs its own tag) and pushes both atomically.
# The vX.Y.Z tag starts .github/workflows/release.yml, which publishes every
# package. Only repository admins may push release tags.
set -euo pipefail
root="$(cd "$(dirname "$0")/.." && pwd)"
cd "$root"
v="$(tr -d '[:space:]' < VERSION)"
python3 scripts/version.py check
git fetch origin main --quiet
[[ "$(git rev-parse HEAD)" == "$(git rev-parse origin/main)" ]] || { echo "HEAD is not origin/main: pull or push first" >&2; exit 1; }
[[ -z "$(git status --porcelain)" ]] || { echo "working tree is not clean" >&2; exit 1; }
git tag -a "v$v" -m "SungakoPay SDKs $v"
git tag -a "go/v$v" -m "SungakoPay Go SDK $v"
git push --atomic origin "v$v" "go/v$v"
echo "Pushed v$v and go/v$v. Follow the release: https://github.com/Sungako/sungakopay-sdk/actions/workflows/release.yml"
