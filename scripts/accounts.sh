#!/usr/bin/env bash
# Plan or apply every account baseline under live/accounts/, after the
# organization. Prints a Markdown summary on stdout (resources only, never their
# attributes: the logs of a public repository are public).
#
#   scripts/accounts.sh plan    read-only, through each account's platform-landing-zone-read role
#   scripts/accounts.sh apply   through OrganizationAccountAccessRole, after approval
#
# Needs STATE_BUCKET, AWS_REGION and the TF_VAR_* values in the environment.
set -euo pipefail

mode=${1:?usage: accounts.sh plan|apply}
# shellcheck disable=SC2016 # $c and $counts are jq variables, not shell ones
summary='[.resource_changes[] | select(.change.actions != ["no-op"]) | {a: (.change.actions | join(" and ")), r: .address}] as $c
  | if ($c | length) == 0 then "No changes."
    else ($c | group_by(.a) | map("\(length) to \(.[0].a)") | join(", ")) as $counts
      | "**\($counts)**\n\n<details><summary>Resources</summary>\n\n```text\n" + ($c | map("\(.a): \(.r)") | join("\n")) + "\n```\n</details>"
    end'

for dir in live/accounts/*/; do
  dir=${dir%/}
  name=$(basename "$dir")
  printf 'bucket = "%s"\nregion = "%s"\n' "$STATE_BUCKET" "$AWS_REGION" > "$dir/backend.hcl"
  terraform -chdir="$dir" init -backend-config=backend.hcl -input=false -no-color > /dev/null
  echo "### Account baseline: $name"
  echo

  if [[ $mode == plan ]]; then
    export TF_VAR_member_role_name=platform-landing-zone-read
    if ! terraform -chdir="$dir" plan -lock=false -input=false -no-color -out=tfplan > "$dir/plan.log" 2>&1; then
      # A new account has no read role yet: its first baseline is applied by the
      # approved apply job, and planned on pull requests from then on.
      if grep -q 'platform-landing-zone-read' "$dir/plan.log" && grep -qiE 'AssumeRole|not authorized' "$dir/plan.log"; then
        echo "Not set up yet: the first baseline is applied after approval, with OrganizationAccountAccessRole. Pull requests plan it from then on."
        echo
        continue
      fi
      grep -E '^(Error|│)' "$dir/plan.log" >&2 || cat "$dir/plan.log" >&2
      exit 1
    fi
    terraform -chdir="$dir" show -json tfplan | jq -r "$summary"
  else
    export TF_VAR_member_role_name=OrganizationAccountAccessRole
    if ! terraform -chdir="$dir" apply -auto-approve -input=false -no-color > "$dir/apply.log" 2>&1; then
      grep -E '^(Error|│)' "$dir/apply.log" >&2 || true
      exit 1
    fi
    grep -E '^Apply complete' "$dir/apply.log"
  fi
  echo
done
