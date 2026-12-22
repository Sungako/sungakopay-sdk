#!/usr/bin/env bash
# Copyright 2026 Sungako Technologies
# SPDX-License-Identifier: Apache-2.0
#
# Creates and hardens the public GitHub repository for the SDKs. It never pushes
# code and never publishes a package. Safe to run more than once.
#
#   scripts/github-setup.sh prepare        # before the first push
#   scripts/github-setup.sh protect-main   # after main has been pushed once
#
# Needs the GitHub CLI signed in as an owner of the organisation:
#   gh auth login --scopes repo,admin:org
#
# Environment:
#   REPO       owner/name (default Sungako/sungakopay-sdk)
#   REVIEWERS  space-separated GitHub logins who may approve releases
#              (default: the signed-in user)
set -euo pipefail

REPO="${REPO:-Sungako/sungakopay-sdk}"
API="repos/$REPO"

command -v gh >/dev/null || { echo "Install the GitHub CLI: https://cli.github.com" >&2; exit 1; }
gh auth status >/dev/null 2>&1 || { echo "Run: gh auth login --scopes repo,admin:org" >&2; exit 1; }

log() { printf '\n== %s\n' "$*"; }

# Create or update a ruleset by name.
put_ruleset() {
  local name="$1" body="$2" id
  id="$(gh api "$API/rulesets" --jq ".[] | select(.name == \"$name\") | .id" || true)"
  if [ -n "$id" ]; then
    gh api -X PUT "$API/rulesets/$id" --input - <<<"$body" >/dev/null
  else
    gh api -X POST "$API/rulesets" --input - <<<"$body" >/dev/null
  fi
  echo "ruleset: $name"
}

# Create or update a release environment: required reviewers, and deployments
# only from the given tag patterns.
put_environment() {
  local env="$1"; shift
  local reviewers=() login id
  for login in ${REVIEWERS:-$(gh api user --jq .login)}; do
    id="$(gh api "users/$login" --jq .id)"
    reviewers+=("{\"type\":\"User\",\"id\":$id}")
  done
  gh api -X PUT "$API/environments/$env" --input - >/dev/null <<EOF
{
  "wait_timer": 0,
  "prevent_self_review": false,
  "reviewers": [$(IFS=,; echo "${reviewers[*]}")],
  "deployment_branch_policy": { "protected_branches": false, "custom_branch_policies": true }
}
EOF
  local existing pattern
  existing="$(gh api "$API/environments/$env/deployment-branch-policies" --jq '.branch_policies[] | "\(.type):\(.name)"')"
  for pattern in "$@"; do
    grep -qxF "tag:$pattern" <<<"$existing" && continue
    gh api -X POST "$API/environments/$env/deployment-branch-policies" \
      -f name="$pattern" -f type=tag >/dev/null
  done
  echo "environment: $env (tags: $*)"
}

prepare() {
  log "Repository"
  if gh api "$API" >/dev/null 2>&1; then
    echo "$REPO exists"
  else
    gh repo create "$REPO" --public \
      --description "Official SungakoPay SDKs, generated from the Partner API OpenAPI contract" \
      --homepage "https://sungakopay.com/sdks" \
      --disable-wiki
  fi
  gh api -X PATCH "$API" --input - >/dev/null <<'EOF'
{
  "has_wiki": false,
  "has_projects": false,
  "allow_merge_commit": false,
  "allow_rebase_merge": false,
  "allow_squash_merge": true,
  "delete_branch_on_merge": true,
  "web_commit_signoff_required": false
}
EOF

  log "Secret scanning, push protection, Dependabot, private reporting"
  gh api -X PATCH "$API" --input - >/dev/null <<'EOF'
{
  "security_and_analysis": {
    "secret_scanning": { "status": "enabled" },
    "secret_scanning_push_protection": { "status": "enabled" }
  }
}
EOF
  gh api -X PUT "$API/vulnerability-alerts" >/dev/null
  gh api -X PUT "$API/automated-security-fixes" >/dev/null
  gh api -X PUT "$API/private-vulnerability-reporting" >/dev/null
  echo "enabled"

  log "GitHub Actions"
  # Workflows get a read-only token by default and cannot approve pull requests.
  gh api -X PUT "$API/actions/permissions/workflow" \
    -f default_workflow_permissions=read -F can_approve_pull_request_reviews=false
  # Only GitHub's own actions and the publishing actions the workflows use.
  gh api -X PUT "$API/actions/permissions" -F enabled=true -f allowed_actions=selected
  gh api -X PUT "$API/actions/permissions/selected-actions" --input - <<'EOF'
{
  "github_owned_allowed": true,
  "verified_allowed": false,
  "patterns_allowed": [
    "pypa/gh-action-pypi-publish@*",
    "shivammathur/setup-php@*",
    "dart-lang/setup-dart@*"
  ]
}
EOF
  # Require actions to be pinned to a full commit SHA, where GitHub supports it.
  gh api -X PUT "$API/actions/permissions" -F enabled=true -f allowed_actions=selected \
    -F sha_pinning_required=true >/dev/null 2>&1 \
    && echo "SHA pinning required" \
    || echo "note: SHA pinning setting not available; workflows already pin SHAs"

  log "Release tags"
  # Only repository admins can create, move or delete release tags.
  put_ruleset "Release tags" "$(cat <<'EOF'
{
  "name": "Release tags",
  "target": "tag",
  "enforcement": "active",
  "conditions": { "ref_name": {
    "include": ["refs/tags/v*", "refs/tags/go/v*"],
    "exclude": [] } },
  "rules": [ { "type": "creation" }, { "type": "update" }, { "type": "deletion" },
             { "type": "non_fast_forward" } ],
  "bypass_actors": [ { "actor_id": 5, "actor_type": "RepositoryRole", "bypass_mode": "always" } ]
}
EOF
)"

  log "Release environments"
  # One tag (vX.Y.Z) releases every package; each registry has its own
  # environment so its credentials are only available to its publish job.
  for env in release-npm release-pypi release-pub release-php release-crates \
             release-nuget release-rubygems release-maven; do
    put_environment "$env" "v*.*.*"
  done

  cat <<'EOF'

Done. Nothing has been pushed.
Next, after the security and API-contract reviews:
  git remote add origin git@github.com:Sungako/sungakopay-sdk.git
  git push -u origin main
  scripts/github-setup.sh protect-main
EOF
}

protect_main() {
  gh api "$API/branches/main" >/dev/null 2>&1 || { echo "Push main first." >&2; exit 1; }
  log "main"
  # Changes reach main only through a pull request that passes CI. No force
  # pushes, no deletion. Admins are not exempt.
  put_ruleset "Protect main" "$(cat <<'EOF'
{
  "name": "Protect main",
  "target": "branch",
  "enforcement": "active",
  "conditions": { "ref_name": { "include": ["~DEFAULT_BRANCH"], "exclude": [] } },
  "rules": [
    { "type": "deletion" },
    { "type": "non_fast_forward" },
    { "type": "pull_request", "parameters": {
        "required_approving_review_count": 0,
        "dismiss_stale_reviews_on_push": true,
        "require_code_owner_review": false,
        "require_last_push_approval": false,
        "required_review_thread_resolution": true } },
    { "type": "required_status_checks", "parameters": {
        "strict_required_status_checks_policy": true,
        "required_status_checks": [ { "context": "ci-passed" } ] } }
  ],
  "bypass_actors": []
}
EOF
)"
  echo "When a second maintainer joins, raise required_approving_review_count to 1"
  echo "and set require_code_owner_review to true."
}

case "${1:-}" in
  prepare) prepare ;;
  protect-main) protect_main ;;
  *) sed -n '5,17p' "$0"; exit 2 ;;
esac
