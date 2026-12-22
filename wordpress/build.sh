#!/usr/bin/env bash
# Builds sungakopay-woocommerce.zip with the PHP SDK bundled from ../php/src,
# so the plugin always ships the SDK of the same release.
set -euo pipefail
here="$(cd "$(dirname "$0")" && pwd)"
out="$here/build"
rm -rf "$out" && mkdir -p "$out"
cp -R "$here/sungakopay-woocommerce" "$out/"
mkdir -p "$out/sungakopay-woocommerce/lib/sungakopay-php"
cp -R "$here/../php/src" "$out/sungakopay-woocommerce/lib/sungakopay-php/"
# Laravel integration is not needed inside WordPress.
rm -rf "$out/sungakopay-woocommerce/lib/sungakopay-php/src/Laravel"
cp "$here/../php/LICENSE" "$out/sungakopay-woocommerce/lib/sungakopay-php/"
(cd "$out" && zip -qr sungakopay-woocommerce.zip sungakopay-woocommerce)
echo "$out/sungakopay-woocommerce.zip"
