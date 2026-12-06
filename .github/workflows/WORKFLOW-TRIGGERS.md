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
gh pr create --base main --title "My Feature" --body "Description of changes"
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
| Open PR | `gh pr create --base main` | build |
| Release | `git tag v1.0.0 && git push origin v1.0.0` | build, publish, release |
| Manual | `gh workflow run "CI/CD Pipeline"` | build |

### 5. Weekly OpenIntuneBaseline Parity Check

Runs every Monday and compares bundled `Templates/OpenIntuneBaseline/` content with the upstream OpenIntuneBaseline repository. If differences are found, the workflow creates an issue titled **Update bundled OpenIntuneBaseline templates** or comments on the existing open issue.

```bash
gh workflow run "OpenIntuneBaseline Parity Check" --ref main
```

| Scenario | Command | Jobs Run |
|----------|---------|----------|
| Weekly schedule | Automatic Mondays at 13:00 UTC | compare |
| Manual parity check | `gh workflow run "OpenIntuneBaseline Parity Check"` | compare |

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
