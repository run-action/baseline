#!/usr/bin/env bats
#
# scripts/bootstrap.sh: what it writes into a checkout and what it leaves
# alone. gh and gh-settings are stubs (tests/stubs); no token, no network.

setup() {
  ROOT="$(cd "$BATS_TEST_DIRNAME/.." && pwd)"
  SCRIPT="$ROOT/scripts/bootstrap.sh"
  PATH="$ROOT/tests/stubs:$PATH"
  export STUB_DIR="$BATS_TEST_TMPDIR/stub"
  export STUB_LOG="$STUB_DIR/calls.log"
  export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1
  mkdir -p "$STUB_DIR"
  : >"$STUB_LOG"
  printf 'lint\ntest\n' >"$STUB_DIR/checks"
  echo 0123abcd >"$STUB_DIR/pr_head"

  cd "$BATS_TEST_TMPDIR"
  git init --quiet repo
  cd repo
  mkdir -p .github/workflows
}

checks_in() {
  yq '.rulesets[] | select(.conditions.ref_name.include[] == "~DEFAULT_BRANCH")
    | .rules[] | select(.type == "required_status_checks")
    | .parameters.required_status_checks[].context' .github/settings.yml | paste -sd' ' -
}

@test "sets up a fresh repo: renovate.json and settings" {
  run "$SCRIPT"
  [ "$status" -eq 0 ]
  [ "$(jq -r '.extends[]' renovate.json)" = 'github>run-action/baseline//renovate/default' ]
  grep -qF 'gh-settings init owner/repo' "$STUB_LOG"
  [ "$(yq .repository_extra.allow_auto_merge .github/settings.yml)" = true ]
  [ "$(yq .repository.enable_vulnerability_alerts .github/settings.yml)" = true ]
  [ "$(yq .repository.enable_automated_security_fixes .github/settings.yml)" = false ]
  [ "$(checks_in)" = "lint test" ]
  # The rules gh-settings init wrote survive.
  [ "$(yq '.rulesets[0].rules[0].type' .github/settings.yml)" = deletion ]
  [[ "$output" == *"apps/renovate/installations/new"* ]]
  ! grep -qF 'gh-settings sync' "$STUB_LOG"
  [ ! -e Makefile ]
}

@test "leaves a renovate config that already extends the preset alone" {
  printf '{"extends": ["github>run-action/baseline//renovate/default", "x"]}\n' >.github/renovate.json
  before="$(cat .github/renovate.json)"
  run "$SCRIPT"
  [ "$status" -eq 0 ]
  [ ! -e renovate.json ]
  [ "$(cat .github/renovate.json)" = "$before" ]
  [[ "$output" == *"already extends"* ]]
}

@test "points at the preset when a renovate config lacks it" {
  printf '{"extends": ["config:recommended"]}\n' >renovate.json
  run "$SCRIPT"
  [ "$status" -eq 0 ]
  [ "$(jq -r '.extends[]' renovate.json)" = 'config:recommended' ]
  [[ "$output" == *"without the baseline preset"* ]]
}

@test "flags dependabot.yml, and deletes it only with --replace-dependabot" {
  printf 'version: 2\nupdates: []\n' >.github/dependabot.yml
  run "$SCRIPT"
  [ "$status" -eq 0 ]
  [ -f .github/dependabot.yml ]
  [[ "$output" == *"same PRs as Renovate"* ]]
  run "$SCRIPT" --replace-dependabot
  [ "$status" -eq 0 ]
  [ ! -e .github/dependabot.yml ]
}

@test "adds checks to an existing settings.yml without dropping what is there" {
  cat >.github/settings.yml <<'YAML'
repository:
  description: keep me
rulesets:
  - name: protect main
    target: branch
    enforcement: active
    conditions:
      ref_name:
        include: ["~DEFAULT_BRANCH"]
    rules:
      - type: required_status_checks
        parameters:
          strict_required_status_checks_policy: true
          required_status_checks:
            - context: build
            - context: lint
YAML
  run "$SCRIPT"
  [ "$status" -eq 0 ]
  ! grep -qF 'gh-settings init' "$STUB_LOG"
  [ "$(yq .repository.description .github/settings.yml)" = "keep me" ]
  [ "$(yq '.rulesets | length' .github/settings.yml)" = 1 ]
  [ "$(checks_in)" = "build lint test" ]
}

@test "adds a default-branch ruleset when settings.yml has none" {
  printf 'repository:\n  has_wiki: false\n' >.github/settings.yml
  run "$SCRIPT"
  [ "$status" -eq 0 ]
  [ "$(checks_in)" = "lint test" ]
  [ "$(yq .repository.has_wiki .github/settings.yml)" = false ]
}

@test "warns when there is no merged PR to learn checks from" {
  rm "$STUB_DIR/pr_head"
  run "$SCRIPT"
  [ "$status" -eq 0 ]
  [[ "$output" == *"no merged PR with checks"* ]]
  [ "$(yq '[.rulesets[].rules[] | select(.type == "required_status_checks")] | length' .github/settings.yml)" = 0 ]
}

@test "applies settings only with --apply" {
  run "$SCRIPT" --apply
  [ "$status" -eq 0 ]
  grep -qF 'gh-settings sync owner/repo --settings .github/settings.yml' "$STUB_LOG"
}

@test "skips the install link when Renovate is already active" {
  echo 12 >"$STUB_DIR/issues"
  run "$SCRIPT"
  [ "$status" -eq 0 ]
  [[ "$output" == *"Renovate is active here."* ]]
  [[ "$output" != *"installations/new"* ]]
}

@test "flags actionlint steps that would reject new labels" {
  printf 'jobs:\n  a:\n    steps:\n      - run: actionlint\n' >.github/workflows/lint.yml
  printf 'jobs:\n  a:\n    steps:\n      - run: actionlint -ignore '"'"'label "x" is unknown'"'"'\n' \
    >.github/workflows/ok.yml
  run "$SCRIPT"
  [ "$status" -eq 0 ]
  [[ "$output" == *"labels: .github/workflows/lint.yml"* ]]
  [[ "$output" != *"ok.yml"* ]]
}

@test "--scaffold adds missing template files and keeps existing ones" {
  echo 'mine' >Makefile
  run "$SCRIPT" --scaffold
  [ "$status" -eq 0 ]
  [ "$(cat Makefile)" = mine ]
  [ -f flake.nix ]
  [ -f .github/workflows/ci.yml ]
  [ -f .editorconfig ]
  [[ "$output" == *"Added flake.nix"* ]]
  [[ "$output" != *"Added Makefile"* ]]
}

@test "the template passes its own lint" {
  command -v actionlint >/dev/null || skip "actionlint not on PATH (run in nix develop)"
  cp -R "$ROOT/templates/default/." .
  printf '#!/usr/bin/env bash\necho hi\n' >hello.sh
  git add -A
  # CI blanks the tokens, and zizmor rejects an empty one even offline.
  run env -u GH_TOKEN -u GITHUB_TOKEN make lint NIX=0
  [ "$status" -eq 0 ]
}

@test "takes required checks from the last merged PR's head commit" {
  run "$SCRIPT"
  [ "$status" -eq 0 ]
  grep -qF 'api repos/owner/repo/commits/0123abcd/check-runs' "$STUB_LOG"
}

@test "keeps blank lines and comments in settings.yml" {
  printf '# top\nrepository:\n  has_wiki: false\n\n# extra\nrepository_extra:\n  allow_update_branch: true\n' \
    >.github/settings.yml
  run "$SCRIPT"
  [ "$status" -eq 0 ]
  grep -qx '# top' .github/settings.yml
  grep -qx '# extra' .github/settings.yml
  [ "$(grep -c '^$' .github/settings.yml)" -ge 1 ]
  ! grep -qF __blank__ .github/settings.yml
}

@test "--scaffold skips CI when the repo already has workflows" {
  printf 'on: push\njobs: {}\n' >.github/workflows/test.yml
  run "$SCRIPT" --scaffold
  [ "$status" -eq 0 ]
  [ ! -e .github/workflows/ci.yml ]
  [[ "$output" == *"Skipped .github/workflows/ci.yml"* ]]
}
