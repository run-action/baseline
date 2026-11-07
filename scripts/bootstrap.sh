#!/usr/bin/env bash
#
# Sets a repository up to stay maintained: Renovate keeps every dependency
# current (actions, runner labels, flake inputs, ...) and merges what passes
# CI; run-action/gh-settings provides the repo settings that make that safe.
# Run it from a checkout of the target repository. It:
#
#   1. writes renovate.json, extending run-action/baseline's preset
#   2. flags Dependabot version updates, which would duplicate Renovate's PRs
#      (--replace-dependabot deletes .github/dependabot.yml)
#   3. prepares .github/settings.yml for gh-settings: "Allow auto-merge" on,
#      Dependabot alerts on (Renovate opens the security PRs from them), and
#      the checks from the default branch's latest commit as required checks,
#      so nothing merges before CI passes
#   4. checks whether Renovate is active and links the app install if not
#   5. warns about actionlint steps that would reject new runner labels
#   6. with --scaffold, copies in the flake template's files that are missing
#      (dev shell, Makefile, CI, editor and lint config)
#
# Existing files are left alone. Nothing is committed or pushed; settings are
# only applied with --apply.
#
# Usage: bootstrap.sh [-C DIR] [--scaffold] [--apply] [--replace-dependabot]
#   -C DIR                target checkout (default: current directory)
#   --scaffold            add the template files that are missing
#   --apply               run `gh-settings sync` after writing settings.yml
#   --replace-dependabot  delete .github/dependabot.yml

set -euo pipefail

here="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
templates="$here/templates"
[[ -z "${BASELINE_TEMPLATES:-}" ]] || templates="$BASELINE_TEMPLATES"
PRESET='github>run-action/baseline//renovate/default'

usage() { sed -n '2,28p' "${BASH_SOURCE[0]}" | sed 's/^# \{0,1\}//'; }

dir=. scaffold=false apply=false replace_dependabot=false
while [[ $# -gt 0 ]]; do
  case "$1" in
    -C)
      shift
      dir="${1:?-C needs a directory}"
      ;;
    --scaffold) scaffold=true ;;
    --apply) apply=true ;;
    --replace-dependabot) replace_dependabot=true ;;
    -h | --help)
      usage
      exit 0
      ;;
    *)
      echo "Unknown argument: $1" >&2
      usage >&2
      exit 2
      ;;
  esac
  shift
done

for tool in gh git jq yq; do
  command -v "$tool" >/dev/null || {
    echo "bootstrap: $tool is required but not on PATH" >&2
    exit 1
  }
done

cd "$dir"
cd "$(git rev-parse --show-toplevel)"

step() { printf '\n== %s\n' "$*"; }

# yq -i that keeps blank lines (yq drops them) by parking them as comments.
yq_edit() {
  local expr="$1" file="$2" tmp
  tmp="$(mktemp)"
  sed 's/^$/#__blank__/' "$file" >"$tmp"
  yq -i "$expr" "$tmp"
  sed 's/^#__blank__$//' "$tmp" >"$file"
  rm -f "$tmp"
}
note() { printf '   %s\n' "$*"; }

read -r repo default_branch < <(gh repo view \
  --json nameWithOwner,defaultBranchRef \
  --jq '"\(.nameWithOwner) \(.defaultBranchRef.name)"')
echo "Bootstrapping $repo (default branch $default_branch)."

# 1. Renovate config ----------------------------------------------------------
step "Renovate config"
existing=""
for f in renovate.json renovate.json5 .renovaterc .renovaterc.json \
  .github/renovate.json .github/renovate.json5 .gitlab/renovate.json; do
  [[ -f "$f" ]] && existing="$f" && break
done
if [[ -z "$existing" ]]; then
  cp "$templates/default/renovate.json" renovate.json
  note "Wrote renovate.json, extending $PRESET."
elif grep -qF "$PRESET" "$existing"; then
  note "$existing already extends the baseline preset."
else
  note "$existing exists without the baseline preset; add to its extends:"
  note "  \"$PRESET\""
fi

# 2. Dependabot ---------------------------------------------------------------
step "Dependabot"
dependabot=""
for f in .github/dependabot.yml .github/dependabot.yaml; do
  [[ -f "$f" ]] && dependabot="$f" && break
done
if [[ -z "$dependabot" ]]; then
  note "No version updates configured; Renovate handles them."
elif [[ "$replace_dependabot" == true ]]; then
  rm "$dependabot"
  note "Deleted $dependabot; Renovate handles version updates."
else
  note "$dependabot would open the same PRs as Renovate. Delete it, or rerun"
  note "with --replace-dependabot. (Dependabot alerts stay on either way.)"
fi

# 3. Settings -------------------------------------------------------------------
step "Repository settings (run-action/gh-settings)"
settings=.github/settings.yml
if command -v gh-settings >/dev/null; then
  gh_settings=(gh-settings)
elif command -v nix >/dev/null; then
  gh_settings=(nix run github:run-action/gh-settings --)
else
  gh_settings=()
fi

if [[ ! -f "$settings" ]]; then
  if [[ ${#gh_settings[@]} -gt 0 ]]; then
    "${gh_settings[@]}" init "$repo" | sed 's/^/   /'
  else
    note "gh-settings not found; writing a minimal $settings."
    mkdir -p .github
    printf 'repository_extra:\n  allow_auto_merge: true\n' >"$settings"
  fi
fi

# Renovate raises security PRs from Dependabot alerts; Dependabot's own
# security PRs would duplicate them.
yq_edit '
  .repository_extra.allow_auto_merge = true
  | .repository.enable_vulnerability_alerts = true
  | .repository.enable_automated_security_fixes = false
' "$settings"

# The checks a Renovate PR will get are those that ran on the last merged PR.
# (The default branch's own checks also include scheduled and push-only
# workflows, which never report on a PR and would block it forever.)
pr_head="$(gh pr list --repo "$repo" --state merged --limit 1 \
  --json headRefOid --jq '.[0].headRefOid // ""' 2>/dev/null || true)"
checks=""
if [[ -n "$pr_head" ]]; then
  checks="$(gh api "repos/$repo/commits/$pr_head/check-runs?per_page=100" \
    --jq '[.check_runs[].name] | unique | .[]' 2>/dev/null || true)"
fi
if [[ -z "$checks" ]]; then
  note "Warning: no merged PR with checks to learn from. Without required"
  note "checks auto-merge lands PRs at once; add them to $settings later."
else
  # Into the default-branch ruleset gh-settings init writes (a new one if
  # there is none), next to any checks already listed.
  on_default='.conditions.ref_name.include // [] | any_c(. == "~DEFAULT_BRANCH")'
  i="$(yq "(.rulesets // []) | to_entries | map(select(.value | $on_default)) | .[0].key // \"\"" "$settings")"
  if [[ -z "$i" ]]; then
    yq_edit '.rulesets += [{"name": "default branch protection", "target": "branch",
      "enforcement": "active",
      "conditions": {"ref_name": {"include": ["~DEFAULT_BRANCH"], "exclude": []}},
      "rules": []}]' "$settings"
    i="$(yq '.rulesets | length - 1' "$settings")"
  fi
  rules=".rulesets[$i].rules"
  j="$(yq "($rules // []) | to_entries | map(select(.value.type == \"required_status_checks\")) | .[0].key // \"\"" "$settings")"
  if [[ -z "$j" ]]; then
    yq_edit "$rules += [{\"type\": \"required_status_checks\", \"parameters\": {
      \"strict_required_status_checks_policy\": true, \"required_status_checks\": []}}]" "$settings"
    j="$(yq "$rules | length - 1" "$settings")"
  fi
  CHECKS="$checks" yq_edit "${rules}[$j].parameters.required_status_checks |=
    ((. // []) + (strenv(CHECKS) | split(\"\\n\") | map({\"context\": .})) | unique_by(.context))" "$settings"
  note "Required checks (from the last merged PR) for $default_branch: $(echo "$checks" | paste -sd, - | sed 's/,/, /g')."
fi

if [[ "$apply" == true ]]; then
  if [[ ${#gh_settings[@]} -eq 0 ]]; then
    echo "bootstrap: --apply needs gh-settings (or nix) on PATH" >&2
    exit 1
  fi
  "${gh_settings[@]}" sync "$repo" --settings "$settings"
else
  note "Review $settings, then apply it with admin rights:"
  note "  ${gh_settings[*]:-gh-settings} sync --dry-run && ${gh_settings[*]:-gh-settings} sync"
fi

# 4. Renovate app ---------------------------------------------------------------
step "Renovate app"
if [[ -n "$(gh issue list --repo "$repo" --author app/renovate --state all \
  --limit 1 --json number --jq '.[].number' 2>/dev/null)" ]]; then
  note "Renovate is active here."
else
  note "No Renovate activity yet. Install the app once per org or account and"
  note "include $repo (it needs read access to Dependabot alerts):"
  note "  https://github.com/apps/renovate/installations/new"
fi

# 5. actionlint -----------------------------------------------------------------
step "actionlint"
missing=""
while IFS= read -r f; do
  grep -qF 'is unknown' "$f" || missing+=" $f"
done < <(grep -l actionlint .github/workflows/*.y*ml Makefile 2>/dev/null || true)
if [[ -n "$missing" ]]; then
  note "These run actionlint without ignoring unknown runner labels:$missing"
  note "Add: -ignore 'label \"ubuntu-[0-9]+\\.[0-9]+\" is unknown'"
  note "or runner label bumps can fail before actionlint learns the new label."
else
  note "Nothing to change."
fi

# 6. Scaffold -------------------------------------------------------------------
step "Template files"
if [[ "$scaffold" != true ]]; then
  note "Skipped; --scaffold adds the dev shell, Makefile and CI."
else
  added=0
  has_workflows=false
  for f in .github/workflows/*.yml .github/workflows/*.yaml; do
    [[ -e "$f" ]] && has_workflows=true
  done
  while IFS= read -r f; do
    [[ -e "$f" ]] && continue
    if [[ "$f" == .github/workflows/* && "$has_workflows" == true ]]; then
      note "Skipped $f; this repo already has workflows."
      continue
    fi
    mkdir -p "$(dirname "$f")"
    cp "$templates/default/$f" "$f"
    note "Added $f"
    added=$((added + 1))
  done < <(cd "$templates/default" && find . -type f | sed 's|^\./||' | sort)
  [[ $added -gt 0 ]] || note "All template files already exist."
fi

step "Done"
note "Commit and push the changes, e.g.:"
note "  git add -A && git commit -m 'chore: adopt run-action/baseline'"
