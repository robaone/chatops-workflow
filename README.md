# chatops-workflow

A reference for a trunk-based monorepo branching model with ChatOps deploys to a shared `develop` branch and an approval-gated release pipeline. It contains only the branching and GitHub Actions workflow. The services and tool are empty placeholders to show where real projects plug in.

## Layout

- `services/<name>/`: one folder per service. Each carries composite actions under `.github/actions/`.
- `tools/<name>/`: standalone tools with a `unit-test` action only.
- `version`: the release version on `main`, in `x.y.z` form.
- `.github/workflows/`: CI, develop deploys, and the release pipeline.
- `.github/scripts/build-develop-auto.sh`: rebuilds `develop_auto`. `test-build-develop-auto.sh` tests it locally against a bare origin and a stubbed `gh`.
- `.github/release-approvers.json`: engineering managers, teams, and service ownership used by the production approval gate.
- `.github/CODEOWNERS`: replace `@OWNER` with your handle.

## Branching model

- `main` is the trunk. Feature branches come from `main`: `git switch -c feature/<name> main`.
- Pull requests target `main`.
- `develop` is disposable. It is always rebuilt from `main` plus the open PRs that were deployed to it, then force-pushed. Never commit to it directly.
- Releases are cut from `main` onto `release/v<x.y.0>` branches.

## Service and tool actions

- `unit-test`: pull requests to `main`, and pushes to `main` and `develop`.
- `feature-test`: runs in CI alongside the unit tests.
- `deploy`: `develop` and `production`, selected by an `environment` input.
- `integration`: `develop`, after a successful develop deploy.
- `smoke`: production, after a successful production deploy.
- `canary`: once when a release branch is created, against production configuration. Non-blocking.

Tools only have `unit-test`. Every action here is a placeholder that prints a skip message.

### Adding a service

1. Create `services/<name>/.github/actions/{unit-test,feature-test,deploy,integration,smoke,canary}/action.yml`.
2. Add an `if`-gated step for the service in `ci.yml`, `deploy-services.yml`, `create-release-branch.yml` (canary), and `deploy-production.yml` (smoke). Steps are hardcoded, so a service with no step is discovered but never run.
3. Map the service to its owning team under `services` in `.github/release-approvers.json`. A service with no mapping accepts a developer approval from any team.

## Pull requests and develop

- Draft pull requests skip CI unless they carry the `test` label.
- Comment `develop deploy` (also `deploy develop`, `deploy dev`, `deploy to develop`) on a pull request to publish it to `develop`. Add `dry-run` to build without pushing.
  - The commenter needs write access. Pull requests from forks are rejected. Both rejections are posted as a PR comment.
  - The comment must match a listed command (ignoring leading/trailing whitespace and capitalization).
  - The workflow rebuilds `develop_auto` from `main`, every open PR already deployed to `develop`, and this PR, then force-pushes it over `develop`.
  - A merge conflict leaves `develop` unchanged and comments on the PR with the conflicting files.
  - On success, CI runs on `develop`, deploys each service, then runs integration checks.

## Releasing

1. Run **Create release branch** in the Actions tab. It creates `release/v<next minor>` from `main`, bumps `version`, and opens a draft PR.
2. Canary jobs run against production configuration. A failing canary does not block the release.
3. Mark the release PR ready for review. When CI passes, the pipeline tags `v<version>`, creates a GitHub release, and comments a what-ships summary.
4. Production deploy waits for approval of the release commit:
   - One engineering manager from `engineering_managers`.
   - One developer from each changed service's owning team, or any team if no service changed.
   - A manager approval counts only toward the manager requirement. The PR author's approval does not count.
   - Approvals count only on the release commit. A new push resets them.
5. After approval, the deploy runs, then smoke tests. The `release/production` commit status records the result.
6. Merge the release PR with a merge commit once production is deployed. This brings the version bump and the tagged commit into `main`. If it is not merged, the next **Create release branch** run computes the same version and fails because the branch or tag already exists.

Notes:

- The `version` file on a `release/v*` branch must match the branch name.
- Events from `GITHUB_TOKEN` do not start workflows, so the version check does not run on the bot-opened draft PR. It runs when the PR is marked ready for review, on later pushes, and when the PR is reopened.
- Release PRs must be merged with a merge commit, never squashed or rebased. The approval gate and the what-ships summary find the previous release with `git describe --tags` from the release commit's parent. After a squash or rebase the tagged commit is not in `main`'s history, so the next release treats every service as changed and requires approval from every team.
- If tag `v<version>` already points at a different commit, the cut fails. Bump the version instead.
- A failed smoke test does not roll back production. Only a `pending` or `success` status blocks a new deploy of the same commit.
- `release-approvers.json` is always read from the default branch. `deploy-develop.yml` also always runs from the default branch, and so do other `issue_comment` and `workflow_run` workflows. Changes to them take effect only after they merge to `main`.

## Setup checklist

- Set the default branch to `main` and require the CI checks on it.
- Enable **Allow GitHub Actions to create and approve pull requests** under Settings > Actions > General. **Create release branch** opens its PR with `GITHUB_TOKEN` and fails without it.
- Allow force pushes to `develop` and `develop_auto` from GitHub Actions, and do not protect them against force pushes.
- Create a `test` label. Draft pull requests run CI only when they carry it.
- Restrict merging to merge commits for release PRs (or for the whole repo) so release tags stay reachable from `main`.
- Replace `@OWNER` in CODEOWNERS and the placeholder handles in `release-approvers.json`.
- Workflows use `robaone/initialize-action` to discover changed projects.

## Pipeline sequence

```mermaid
sequenceDiagram
    title Branching and workflow CI/CD

    participant Dev
    participant GitHub
    participant CI
    participant DevelopDeploy
    participant ReleaseBranch
    participant VersionCheck
    participant ProdPipeline
    participant Approvers
    participant DeployServices
    participant Prod

    Note over Dev,CI: Feature work and develop
    Dev->>GitHub: Open or update PR to main
    GitHub->>CI: pull_request (skipped while draft unless labeled test)
    CI->>CI: Initialize, unit tests, service feature tests
    CI-->>GitHub: Required checks on PR
    Dev->>GitHub: Comment develop deploy
    GitHub->>DevelopDeploy: issue_comment
    DevelopDeploy->>DevelopDeploy: Gate: write access, PR open, not a fork
    DevelopDeploy->>GitHub: Rebuild develop_auto from main and open PRs, replace develop
    alt Merge conflict
        DevelopDeploy->>GitHub: Comment conflict, develop unchanged
    else Build succeeds
        DevelopDeploy->>CI: Dispatch ci.yml on develop
        CI->>CI: Tests pass, then deploy each service to develop
        CI->>CI: Integration check each service on develop, after its deploy
    end

    Note over ReleaseBranch,Prod: Release
    Dev->>ReleaseBranch: Run create-release-branch (workflow_dispatch)
    ReleaseBranch->>GitHub: Push release/vX.Y.0 from main with bumped version, open draft PR
    Note over ReleaseBranch,GitHub: Draft PR opened by GITHUB_TOKEN does not trigger CI or release.yml
    ReleaseBranch->>ReleaseBranch: Canary each service in production config, no approval, non-blocking
    opt Later push to release/v branch, or PR reopened
        GitHub->>VersionCheck: pull_request (synchronize, reopened)
        VersionCheck->>GitHub: Fail if version file does not match branch name
    end
    Dev->>GitHub: Mark release PR ready for review
    GitHub->>CI: ready_for_review
    GitHub->>VersionCheck: pull_request (ready_for_review)
    VersionCheck->>GitHub: Fail if version file does not match branch name
    CI->>CI: Initialize, unit tests, service feature tests
    CI->>ProdPipeline: workflow_run (CI completed, success, release/v branch)
    ProdPipeline->>GitHub: Create tag and release at head SHA, or verify existing tag
    ProdPipeline->>GitHub: Post what-ships summary on release PR
    ProdPipeline->>ProdPipeline: Gate: EM and developer approvals on release SHA
    opt Approvals missing
        ProdPipeline->>GitHub: Job summary lists missing approvals
        Approvers->>GitHub: Approve release PR
        GitHub->>ProdPipeline: pull_request_review submitted, gate re-runs
    end
    ProdPipeline->>GitHub: Set release/production status pending
    ProdPipeline->>DeployServices: deploy-services.yml (environment production, ref SHA)
    DeployServices->>Prod: Deploy each service (matrix)
    ProdPipeline->>Prod: Smoke each service (matrix, after deploy succeeds)
    ProdPipeline->>GitHub: Record release/production success if deploy and smoke pass, else failure
    Dev->>GitHub: Merge release PR with a merge commit
```

Pushes made with `GITHUB_TOKEN` do not start workflows. That is why `deploy-develop.yml` dispatches `ci.yml` explicitly, and why CI for a release starts when the PR is marked ready rather than when the branch is created.
