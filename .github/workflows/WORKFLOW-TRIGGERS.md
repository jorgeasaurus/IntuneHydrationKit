# CI/CD Workflow Triggers

How to trigger the CI/CD pipeline from the command line.

## Prerequisites

- Git installed and configured
- GitHub CLI (`gh`) installed (optional, for manual triggers)

## Trigger Scenarios

### 1. Push to Any Branch

Runs the **build** job (test + build on all 3 OS platforms).

```bash
git add .
git commit -m "Your commit message"
git push origin <branch-name>
```

### 2. Create a Pull Request

Runs the **build** job.

```bash
# Create a new branch and push it
git checkout -b feature/my-feature
git add .
git commit -m "Add new feature"
git push -u origin feature/my-feature

# Create PR via GitHub CLI
gh pr create --base dev --title "My Feature" --body "Description of changes"
```

### 3. Push a Version Tag (Full Release)

Runs **build**, **publish** (to PSGallery), and **create-release** (GitHub release) jobs.

```bash
# Ensure you're on main with latest changes
git checkout main
git pull origin main

# Create and push a version tag
git tag v0.7.0
git push origin v0.7.0
```

Annotated tag with a message:

```bash
git tag -a v0.2.3 -m "Release v0.2.3 - Description of changes"
git push origin v0.2.3
```

### 4. Manual Trigger

Runs the **build** job.

```bash
# Using GitHub CLI
gh workflow run "CI/CD Pipeline" --ref main

# Run from a specific branch
gh workflow run "CI/CD Pipeline" --ref feature/my-branch
```

## Quick Reference

| Scenario | Command | Jobs Run |
|----------|---------|----------|
| Push to any branch | `git push origin <branch>` | build |
| Open PR | `gh pr create --base dev` | build |
| Release | `git tag v1.0.0 && git push origin v1.0.0` | build, publish, release |
| Manual | `gh workflow run "CI/CD Pipeline"` | build |

### 5. Weekly OpenIntuneBaseline Parity Check

Runs every Monday and compares bundled `Templates/OpenIntuneBaseline/` content with the upstream OpenIntuneBaseline repository: the `main` branch for every platform, then overlays each pinned beta branch recorded in `Templates/OpenIntuneBaseline/releases.json` (currently `macos-v2.0-beta` and `ios-v1.0-beta`). If differences are found, the workflow creates an issue titled **Update bundled OpenIntuneBaseline templates** or comments on the existing open issue.

```bash
gh workflow run "OpenIntuneBaseline Parity Check" --ref main
```

| Scenario | Command | Jobs Run |
|----------|---------|----------|
| Weekly schedule | Automatic Mondays at 13:00 UTC | compare |
| Manual parity check | `gh workflow run "OpenIntuneBaseline Parity Check"` | compare |

## Main Source Guard (`main-source-guard.yml`)

Feature pull requests target `dev`. A pull request into `main` fails the **Require dev source** check unless its head branch is in this repository (not a fork) and is one of these:

| Head branch | Use |
|---|---|
| `dev` | Release merge from `dev` into `main` |
| `hotfix/<name>` | Urgent fix straight to `main`. Back-merge it into `dev` the same day. |
| `backmerge/<name>` | Back-merge branch that has to land on `main` |

Branch names are case-sensitive: `Dev`, `hotfix/` with nothing after the slash, and `hotfixfoo` fail. The check runs on `opened`, `synchronize`, `reopened`, and `edited`, so changing the base of an open pull request to `main` also runs it. To fix a failed check, change the base to `dev` (Edit > base: `dev`).

The rules are in `scripts/ci/Test-MainPrSource.ps1`. The job runs the script from the pull request merge commit. If the script is missing there, the check fails. With `pull_request`, GitHub runs the workflow file and the script from the pull request itself, so a pull request that edits `main-source-guard.yml` or `Test-MainPrSource.ps1` could weaken the guard. Reviewers should check changes to those two files.

## Monitoring Workflow Runs

```bash
# List recent workflow runs
gh run list

# Watch a specific run
gh run watch

# View run details
gh run view <run-id>
```

## Web App Template Sync (`notify-webapp.yml`)

The web app ([IntuneHydrationKit-WebApp](https://github.com/jorgeasaurus/IntuneHydrationKit-WebApp)) copies `Templates/` from this repository at a pinned commit. A push to `main` that changes `Templates/**` runs `notify-webapp.yml`, which sends a `repository_dispatch` event of type `module-templates-changed` to the web app. The web app workflow `sync-templates.yml` then opens a pull request that moves its pin to the new commit.

The default `GITHUB_TOKEN` cannot send an event to a different repository, so the workflow needs one secret:

| Secret | Where | Value |
|--------|-------|-------|
| `WEBAPP_DISPATCH_TOKEN` | This repository: Settings > Secrets and variables > Actions > New repository secret | A fine-grained personal access token. Resource owner: `jorgeasaurus`. Repository access: only `IntuneHydrationKit-WebApp`. Repository permissions: **Contents: Read and write** (GitHub requires this permission for `repository_dispatch`). No other permission. |

Without the secret, the workflow shows a warning and stops with a success status. The web app also runs the sync each week, so a template change is found in a maximum of seven days.

To send the event manually:

```bash
gh workflow run notify-webapp.yml
```

## Tenant Smoke Test (`tenant-smoke.yml`)

Creates and deletes the templates of the module and the web app in the dev tenant, then checks that nothing else changed. Details in `smoke/README.md`.

- **Schedule:** Mondays 11:23 UTC (`23 11 * * 1`), which is 03:23 in Los Angeles in winter (PST) and 04:23 in summer (PDT). A scheduled run is always `live`, both tools, slices `core,apps,cis`, web app ref `dev`.
- **Manual run:**

```bash
gh workflow run tenant-smoke.yml -f mode=dry-run -f tools=both -f slices=core
```

| Input | Values | Default |
|---|---|---|
| `mode` | `offline` (fake Graph, no credential), `inventory` (read only), `dry-run` (both tools in preview), `live` | `dry-run` |
| `tools` | `both`, `module`, `webapp` | `both` |
| `slices` | comma list of `core`, `apps`, `cis` | `core` |
| `categories` | module import keys for a small run, for example `deviceFilters` (module only) | empty |
| `webapp_ref` | `dev`, `main` | `dev` |
| `keep_objects` | keep the created objects for debugging; the next live run removes them | `false` |

Tenant modes need the `dev-tenant-smoke` environment (deployment branch `main`, variables `SMOKE_TENANT_ID` and `SMOKE_CLIENT_ID`) and the federated credential on the smoke app registration. Delete the federated credential to switch the test off.
