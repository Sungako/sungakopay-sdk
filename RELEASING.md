# Releasing

Every SungakoPay package is released **together, at the same version**.
`VERSION` is the source of truth; `scripts/version.py check` (run by CI on
every pull request) fails if any package disagrees. One tag, `vX.Y.Z`,
publishes everything, so no package can be left behind.

| Package | Registry | Name |
|---|---|---|
| Node.js / TypeScript | npm | `@sungakopay/sdk` |
| MCP server | npm | `@sungakopay/mcp` |
| React | npm | `@sungakopay/react` |
| Vue / Nuxt | npm | `@sungakopay/vue` |
| Next.js | npm | `@sungakopay/nextjs` |
| PHP / Laravel | Packagist (via mirror `Sungako/sungakopay-php`) | `sungakopay/sungakopay-php` |
| Python | PyPI | `sungakopay` |
| Dart / Flutter | pub.dev | `sungakopay` |
| Go | Go module proxy (tag `go/vX.Y.Z`) | `github.com/Sungako/sungakopay-sdk/go` |
| Rust | crates.io | `sungakopay` |
| Java | Maven Central | `com.sungakopay:sungakopay-java` |
| Kotlin | Maven Central | `com.sungakopay:sungakopay-kotlin` |
| C# / .NET | NuGet | `SungakoPay` |
| Ruby | RubyGems | `sungakopay` |
| Swift | the git tag itself (SwiftPM) | `https://github.com/Sungako/sungakopay-sdk.git` |
| WordPress / WooCommerce | GitHub release asset | `sungakopay-woocommerce.zip` |

## Version rules

- **Major:** a breaking change to any SDK's public surface, or a breaking API
  contract change. 0.x releases may break in a minor version.
- **Minor:** new operations or fields from a regenerated contract, or new helpers.
- **Patch:** fixes with no surface change.

A package with no changes still gets the new version, with the changelog line
"No changes. Released to keep every SDK on the same version."

## Releasing

```bash
scripts/sync-spec.sh ../sungakopay && scripts/generate.sh   # or merge the contract-sync PR
scripts/version.py set 0.2.0          # every version declaration + every CHANGELOG
npm install --package-lock-only       # the workspace lockfile picks up the new versions
git switch -c release-0.2.0 && git commit -am "release: 0.2.0" && git push -u origin release-0.2.0
# open a pull request, wait for CI, merge to main, then on an up-to-date main:
git switch main && git pull
scripts/release-tag.sh                # pushes v0.2.0 and go/v0.2.0 atomically
```

`.github/workflows/release.yml` then:

1. **verify**: the tag is on `main`, equals `VERSION`, every package agrees,
   `go/vX.Y.Z` is on the same commit, and every changelog has the section.
2. **ci**: the whole CI workflow, every language.
3. **publish**: npm, PyPI, pub.dev, Packagist, crates.io, NuGet, RubyGems and
   Maven Central in parallel. Each waits for a maintainer to approve its
   environment. Each skips a version that is already published, so if one
   registry fails you fix the cause and **re-run the failed jobs**: the
   others are not published twice.
4. **confirm**: waits up to 30 minutes until every registry (and the Go
   proxy) serves the new version, and fails, naming the package, if one does not.
5. **github-release**: one release with every changelog and the WordPress zip.

## Keeping SDKs aligned with the API

`contract-sync.yml` runs daily. It fetches the published contract from
`https://sungakopay.com/developers`, regenerates every SDK and opens a pull
request if anything changed. CI also fails any pull request whose generated
code does not match the contract in `openapi/`.

## Release protection

- `main`, `v*` and `go/v*` tags are protected by rulesets: no force-push or
  deletion, and only admins can create release tags.
- Each registry has its own environment (`release-npm`, `release-pypi`,
  `release-pub`, `release-php`, `release-crates`, `release-nuget`,
  `release-rubygems`, `release-maven`) that accepts only `v*.*.*` tags and
  needs a maintainer's approval. Its credentials exist only there.
- Workflows default to no permissions; only publish jobs get `id-token: write`
  and only the GitHub-release job gets `contents: write`.
- Every third-party action is pinned to a commit SHA. Dependabot proposes updates weekly.

## One-time setup

Run `scripts/github-setup.sh prepare` (GitHub CLI signed in as an
organisation owner) to create the environments and rulesets. Then, once per
registry, before the first release tag. Where a registry supports trusted
publishing, use repository `Sungako/sungakopay-sdk`, workflow `release.yml`,
and the environment named below; no token is stored.

| Registry | One-time steps |
|---|---|
| npm | `@sungakopay/sdk` exists. On npmjs.com → package → Settings → Trusted publishing, change the workflow to `release.yml` (environment `release-npm`). npm only trusts a workflow for a package that exists, so publish `@sungakopay/mcp`, `@sungakopay/react`, `@sungakopay/vue` and `@sungakopay/nextjs` once by hand (`npm publish -w mcp --access public`, and so on, signed in with 2FA), then add the same trusted publisher to each. Set every package to require 2FA and disallow tokens. |
| PyPI | Add a pending trusted publisher: project `sungakopay`, environment `release-pypi`. |
| pub.dev | Publish once by hand (`cd dart && dart pub publish`). Then package → Admin → Automated publishing: enable GitHub Actions, repository `Sungako/sungakopay-sdk`, tag pattern `v{{version}}`, require environment `release-pub`. |
| Packagist | Create the empty public repository `Sungako/sungakopay-php`. Add an ed25519 deploy key with write access, and store the private key as `PHP_SPLIT_DEPLOY_KEY` in `release-php`. After the first release, submit it on packagist.org and enable the GitHub hook. |
| crates.io | Publish once by hand (`cargo login`, then `cd rust && cargo publish`). Then crate → Settings → Trusted Publishing: environment `release-crates`. |
| NuGet | nuget.org → account → Trusted Publishing: add a policy with environment `release-nuget`. Set the repository variable `NUGET_USER` to your nuget.org username. If the first push of a new package ID is refused, push it once by hand with a short-lived API key and delete the key. |
| RubyGems | rubygems.org → Trusted Publishers → add a pending publisher for gem `sungakopay`, workflow `release.yml`, environment `release-rubygems`. A pending publisher expires after about 12 hours: create it shortly before the first release tag. `release.yml` passes the owning account ID (`owner: "259161"`) for that first push. |
| Maven Central | Sign in at central.sonatype.com and verify the namespace `com.sungakopay` (a DNS TXT record on sungakopay.com). Generate a user token and store it as `MAVEN_CENTRAL_USERNAME` and `MAVEN_CENTRAL_PASSWORD` in `release-maven`. Create a GPG key for releases, publish its public key to keyserver.ubuntu.com, and store the armoured private key and passphrase as `MAVEN_GPG_PRIVATE_KEY` and `MAVEN_GPG_PASSPHRASE`. |
| Go, Swift | Nothing. Optionally add the repository to the Swift Package Index. |
| WordPress | Nothing for GitHub releases. A WordPress.org listing needs a manual review and SVN, and is not automated. |
| Contract sync | Allow GitHub Actions to create pull requests (Settings → Actions). For CI to run on its pull requests, store a fine-grained token with contents and pull-requests write on this repository as `CONTRACT_SYNC_TOKEN`. |
