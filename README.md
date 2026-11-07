# baseline

What every repository starts from, so none of them ends up with unmaintained
dependencies. Works for repositories in any org or account.

- **Renovate preset:** keeps actions, runner labels (`runs-on: ubuntu-XX.XX`),
  flake inputs and the rest of a repo's dependencies current, and merges
  non-major updates once the required checks pass.
- **Bootstrap:** wires a repository up to use the preset, with
  [run-action/gh-settings](https://github.com/run-action/gh-settings) for the
  repo settings that make auto-merging safe.
- **Template:** a nix dev shell, Makefile and CI to start new repositories
  from.

## Set up a repository

From a checkout of it:

```console
$ nix run github:run-action/baseline                # add --scaffold for the template files
$ git add -A && git commit -m 'chore: adopt run-action/baseline' && git push
$ nix run github:run-action/gh-settings -- sync     # needs admin on the repo
```

Then install the [Renovate app](https://github.com/apps/renovate/installations/new)
for the repository's org or account, if it isn't already. The app installs once
per owner, and needs no token or secret in the repository.

The bootstrap:

1. writes `renovate.json`, extending the preset below
2. flags `.github/dependabot.yml`, whose version updates would duplicate
   Renovate's PRs (`--replace-dependabot` deletes it)
3. prepares `.github/settings.yml` (`gh-settings init` if there is none):
   "Allow auto-merge" on; Dependabot alerts on but Dependabot security PRs off,
   since Renovate opens those from the alerts; and the checks from the last
   merged PR as required checks, so nothing merges before CI passes
4. tells you whether Renovate is active and links the app install if not
5. warns about actionlint steps that would reject new runner labels
6. with `--scaffold`, adds the template files that are missing (CI only if the
   repository has no workflows yet)

It leaves existing files alone and never commits, pushes or changes
settings unless asked (`--apply` runs `gh-settings sync`). Run it with
`--help` for the options. Without nix: `make bootstrap DIR=path/to/repo`
from a checkout of this repository, with `gh`, `git`, `jq` and `yq` on PATH.

## Start a new repository

```console
$ nix flake init -t github:run-action/baseline
$ nix run github:run-action/baseline -- --apply
```

The template has a dev shell with shellcheck, shfmt, yamllint, actionlint and
zizmor; a Makefile (`make check`, `lint`, `test`, `fmt`) that runs inside it;
CI running `lint` and `test`; and `renovate.json`. Once the template is in,
each repository owns its copy, and Renovate keeps the pinned versions in it
current.

## The Renovate preset

```json
{ "extends": ["github>run-action/baseline//renovate/default"] }
```

[`renovate/default.json`](renovate/default.json) builds on Renovate's
`config:best-practices` (actions pinned to SHAs, and more):

- updates wait 7 days after release (`minimumReleaseAge`), for supply-chain
  caution; flake inputs are exempt, since git refs have no release dates
- minor, patch and digest updates, runner label bumps and the weekly
  `flake.lock` refresh merge on their own once the required checks pass
- majors wait for review; the Dependency Dashboard issue lists everything
  pending

The preset is read from `main` on every Renovate run, so a change here reaches
every repository that extends it at once. CI validates it with
`renovate-config-validator`, and `main` only takes changes that passed.

## Development

```console
$ make check   # lint (incl. the preset) + tests, what CI runs
$ make test    # bats; no token, no network
$ make fmt
```

`make` runs each target inside `nix develop`; `NIX=0` uses your PATH. The tests
stub `gh` and `gh-settings` (`tests/stubs`), and one lints a fresh copy of the
template.
