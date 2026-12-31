#!/usr/bin/env python3
# Copyright 2026 Sungako Technologies
# SPDX-License-Identifier: Apache-2.0
"""One version for every package. VERSION is the source of truth.

    scripts/version.py check            # every package matches VERSION (CI runs this)
    scripts/version.py set 0.2.0        # bump VERSION and every package, roll changelogs

Lockstep versioning means one tag (vX.Y.Z) releases everything, and no
package can be left behind on an older version.
"""
import datetime
import pathlib
import re
import sys

ROOT = pathlib.Path(__file__).resolve().parent.parent
V = r"(\d+\.\d+\.\d+(?:-[0-9A-Za-z.]+)?)"

# (file, pattern with one group around the version). Each must match exactly once.
LOCATIONS = [
    ("go/version.go", r'const Version = "' + V + '"'),
    ("typescript/package.json", r'^  "version": "' + V + '"'),
    ("typescript/src/version.ts", r'export const VERSION = "' + V + '"'),
    ("mcp/package.json", r'^  "version": "' + V + '"'),
    ("mcp/package.json", r'"@sungakopay/sdk": "' + V + '"'),
    ("mcp/src/server.ts", r'export const VERSION = "' + V + '"'),
    ("react/package.json", r'^  "version": "' + V + '"'),
    ("vue/package.json", r'^  "version": "' + V + '"'),
    ("nextjs/package.json", r'^  "version": "' + V + '"'),
    ("nextjs/package.json", r'"@sungakopay/sdk": "' + V + '"'),
    ("php/src/Version.php", r"public const SDK = '" + V + "'"),
    ("python/src/sungakopay/_version.py", r'__version__ = "' + V + '"'),
    ("dart/pubspec.yaml", r"^version: " + V + "$"),
    ("dart/lib/src/version.dart", r"const sdkVersion = '" + V + "'"),
    ("rust/Cargo.toml", r'^version = "' + V + '"'),
    ("java/pom.xml", r"<artifactId>sungakopay-java</artifactId>\s*<version>" + V + "</version>"),
    ("java/src/main/java/com/sungakopay/SungakoPay.java", r'SDK_VERSION = "' + V + '"'),
    ("kotlin/pom.xml", r"<artifactId>sungakopay-kotlin</artifactId>\s*<version>" + V + "</version>"),
    ("csharp/src/SungakoPay/SungakoPay.csproj", r"<Version>" + V + "</Version>"),
    ("csharp/src/SungakoPay/Client.cs", r'SdkVersion = "' + V + '"'),
    ("ruby/lib/sungakopay/version.rb", r'VERSION = "' + V + '"'),
    ("swift/Sources/SungakoPay/Core.swift", r'public let sdkVersion = "' + V + '"'),
    ("wordpress/sungakopay-woocommerce/sungakopay-woocommerce.php", r"\* Version:\s+" + V),
    ("wordpress/sungakopay-woocommerce/readme.txt", r"^Stable tag: " + V + "$"),
    ("wordpress/sungakopay-woocommerce/sungakopay-woocommerce.php", r"define\('SUNGAKOPAY_WC_VERSION', '" + V + r"'\)"),
    # Install snippets, so the READMEs never show an old version.
    ("java/README.md", r"<artifactId>sungakopay-java</artifactId>\s*<version>" + V + "</version>"),
    ("kotlin/README.md", r"com\.sungakopay:sungakopay-kotlin:" + V + '"'),
    ("swift/README.md", r'sungakopay-sdk\.git", from: "' + V + '"'),
]

CHANGELOGS = ["go", "typescript", "mcp", "react", "vue", "nextjs", "php", "python", "dart", "rust", "java",
              "kotlin", "csharp", "ruby", "swift", "wordpress"]


def find(path, pattern):
    text = (ROOT / path).read_text()
    matches = list(re.finditer(pattern, text, re.M))
    if len(matches) != 1:
        raise SystemExit(f"version.py: {path}: expected one match for {pattern!r}, found {len(matches)}")
    return text, matches[0]


def check():
    want = (ROOT / "VERSION").read_text().strip()
    bad = []
    for path, pattern in LOCATIONS:
        _, m = find(path, pattern)
        if m.group(1) != want:
            bad.append(f"  {path}: {m.group(1)}")
    if bad:
        raise SystemExit(f"Versions differ from VERSION ({want}):\n" + "\n".join(bad) + "\nRun scripts/version.py set " + want)
    for pkg in CHANGELOGS:
        log = (ROOT / pkg / "CHANGELOG.md").read_text()
        if f"## [{want}]" not in log and "## [Unreleased]" not in log:
            raise SystemExit(f"{pkg}/CHANGELOG.md has neither [{want}] nor [Unreleased]")
    print(f"all {len(LOCATIONS)} version declarations are {want}")


def set_version(new):
    if not re.fullmatch(V, new):
        raise SystemExit(f"not a version: {new}")
    for path, pattern in LOCATIONS:
        text, m = find(path, pattern)
        text = text[: m.start(1)] + new + text[m.end(1):]
        (ROOT / path).write_text(text)
    (ROOT / "VERSION").write_text(new + "\n")
    today = datetime.date.today().isoformat()
    for pkg in CHANGELOGS:
        p = ROOT / pkg / "CHANGELOG.md"
        log = p.read_text()
        if f"## [{new}]" in log:
            continue
        m = re.search(r"^## \[Unreleased\]\s*\n(.*?)(?=^## \[|\Z)", log, re.M | re.S)
        if m:
            body = m.group(1).strip() or "No changes. Released to keep every SDK on the same version."
            log = log[: m.start()] + f"## [Unreleased]\n\n## [{new}] - {today}\n\n{body}\n\n" + log[m.end():]
        else:
            first = re.search(r"^## \[", log, re.M)
            entry = f"## [Unreleased]\n\n## [{new}] - {today}\n\nNo changes. Released to keep every SDK on the same version.\n\n"
            log = log[: first.start()] + entry + log[first.start():] if first else log.rstrip() + "\n\n" + entry
        p.write_text(log)
    print(f"set {len(LOCATIONS)} version declarations and {len(CHANGELOGS)} changelogs to {new}")
    print("Next: npm install --package-lock-only, commit, then scripts/release-tag.sh")


if __name__ == "__main__":
    if sys.argv[1:2] == ["check"]:
        check()
    elif sys.argv[1:2] == ["set"] and len(sys.argv) == 3:
        set_version(sys.argv[2])
    else:
        raise SystemExit(__doc__)
