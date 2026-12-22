# Security policy

SungakoPay is payment infrastructure. We treat reports about these SDKs, and
about the API they call, as a priority.

## Reporting a vulnerability

**Do not open a public issue, discussion or pull request.**

Report privately through GitHub:
[Report a vulnerability](https://github.com/Sungako/sungakopay-sdk/security/advisories/new)
(the repository's **Security** tab → **Report a vulnerability**). This keeps
the report, our discussion and the fix in one private advisory.

Please include:

- the SDK and version (or commit) affected;
- what an attacker could do, and under what conditions;
- steps or a minimal proof of concept to reproduce it;
- whether you have tested against the sandbox or production.

Never include real API secrets, webhook secrets, customer data or production
transaction details in a report. If you need to show a signature or payload,
use the sandbox or the values in `openapi/sdk-conformance.json`.

## What happens next

| Step | Target |
|---|---|
| We acknowledge your report | 3 business days |
| We give an initial assessment | 10 business days |
| We fix or mitigate it | Depends on severity; we keep you updated |

We coordinate disclosure with you, publish a GitHub security advisory, and
credit you unless you ask us not to.

## Scope

In scope:

- request signing, nonce or timestamp handling that could let a request be
  forged, replayed or accepted with the wrong signature;
- webhook verification that accepts a forged, altered or stale event;
- an SDK leaking a secret (in logs, errors, URLs or telemetry);
- automatic retries that could create a duplicate payment;
- the release pipeline (workflows, tags, published packages).

Out of scope here (report them the same way and we will route them):

- vulnerabilities in the SungakoPay API or dashboard themselves;
- issues that require an already-compromised API secret or server;
- volumetric denial of service.

## Safe harbour

We will not pursue action against good-faith research that follows this policy,
avoids privacy violations and service disruption, uses only the sandbox or your
own accounts, and gives us reasonable time to fix the issue before disclosure.

## Supported versions

Until 1.0, only the latest release of each SDK receives security fixes.

## If your API secret is exposed

Revoke it and issue a new one in the SungakoPay dashboard immediately.

Rotating a webhook secret in the dashboard replaces it at once, and new
deliveries are signed with the new secret. To avoid rejecting events while
your servers pick up the change, configure your verifier with both the old and
new secret (both SDKs accept a list), then remove the old one.
