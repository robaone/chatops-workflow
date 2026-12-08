#!/usr/bin/env bash
# Rebuild develop_auto from scratch: origin/main + every open PR previously deployed
# to develop (found in develop's history since main) + the PR being deployed.
# On success, replace develop with develop_auto by force push (skipped when DRY_RUN=true).
#
# Env: PR_NUMBER, PR_BRANCH (required); DRY_RUN (default false); GITHUB_OUTPUT (optional)
set -euo pipefail

: "${PR_NUMBER:?PR_NUMBER is required}"
: "${PR_BRANCH:?PR_BRANCH is required}"
DRY_RUN="${DRY_RUN:-false}"
OUT="${GITHUB_OUTPUT:-/dev/stdout}"

git config user.name "github-actions[bot]"
git config user.email "github-actions[bot]@users.noreply.github.com"
git fetch origin --prune

# Harvest PR numbers from merge commits this workflow created on develop since main.
harvested=()
if git rev-parse --verify -q origin/develop >/dev/null; then
  while IFS= read -r n; do
    [ -n "$n" ] && harvested+=("$n")
  done < <(git log origin/main..origin/develop --merges --format=%s |
    sed -n 's/^chore: merge PR #\([0-9][0-9]*\) .*/\1/p')
fi

# Resolve the deploy set in ascending PR order, keeping only open PRs with a live branch.
declare -a deploy_nums=() deploy_branches=()
while IFS= read -r n; do
  [ -n "$n" ] || continue
  if [ "$n" = "$PR_NUMBER" ]; then
    branch="$PR_BRANCH"
  else
    if ! info="$(gh pr view "$n" --json state,headRefName --jq '[.state,.headRefName]|@tsv')"; then
      echo "Could not look up PR #$n on GitHub, refusing to rebuild develop without it" >&2
      exit 1
    fi
    state="${info%%$'\t'*}"
    branch="${info#*$'\t'}"
    if [ "$state" != "OPEN" ]; then
      echo "Skipping PR #$n (state: $state)"
      continue
    fi
  fi
  if ! git rev-parse --verify -q "origin/$branch" >/dev/null; then
    if [ "$n" = "$PR_NUMBER" ]; then
      echo "Branch $branch for PR #$n not found on origin" >&2
      exit 1
    fi
    echo "Skipping PR #$n (branch $branch not found on origin)"
    continue
  fi
  deploy_nums+=("$n")
  deploy_branches+=("$branch")
done < <(printf '%s\n' "${harvested[@]+"${harvested[@]}"}" "$PR_NUMBER" | sort -nu)

echo "Deploy set: ${deploy_nums[*]+"${deploy_nums[*]}"}"

git checkout -q -B develop_auto origin/main
for i in "${!deploy_nums[@]}"; do
  n="${deploy_nums[$i]}"
  branch="${deploy_branches[$i]}"
  if ! git merge --no-ff --no-edit \
    -m "chore: merge PR #$n ($branch) into develop_auto for deploy [auto]" "origin/$branch"; then
    files="$(git diff --name-only --diff-filter=U | paste -sd, -)"
    earlier_prs=()
    if [ "$i" -gt 0 ]; then
      while IFS= read -r f; do
        [ -n "$f" ] || continue
        while IFS= read -r ep; do
          [ -n "$ep" ] && earlier_prs+=("$ep")
        done < <(git log --first-parent --format=%s origin/main..HEAD -- "$f" |
          sed -n 's/^chore: merge PR #\([0-9][0-9]*\) .*/\1/p')
      done < <(git diff --name-only --diff-filter=U)
    fi
    conflict_with="$(printf '%s\n' ${earlier_prs[@]+"${earlier_prs[@]}"} | sort -nu | paste -sd, -)"
    git merge --abort
    {
      echo "success=false"
      echo "conflict_pr=$n"
      echo "conflict_branch=$branch"
      echo "conflict_files=$files"
      echo "conflict_with=$conflict_with"
    } >>"$OUT"
    echo "Conflict merging PR #$n ($branch) with ${conflict_with:-main}: $files" >&2
    exit 1
  fi
done

sha="$(git rev-parse HEAD)"
{
  echo "success=true"
  echo "sha=$sha"
  echo "dry_run=$DRY_RUN"
  echo "included_prs=${deploy_nums[*]+"${deploy_nums[*]}"}"
} >>"$OUT"

if [ "$DRY_RUN" = "true" ]; then
  echo "Dry run: built develop_auto at $sha, nothing pushed"
  exit 0
fi

# Leases protect against a concurrent push by anyone else.
lease_auto=()
if git rev-parse --verify -q origin/develop_auto >/dev/null; then
  lease_auto=("--force-with-lease=develop_auto:$(git rev-parse origin/develop_auto)")
fi
git push origin develop_auto ${lease_auto[@]+"${lease_auto[@]}"}

lease_dev=()
if git rev-parse --verify -q origin/develop >/dev/null; then
  lease_dev=("--force-with-lease=develop:$(git rev-parse origin/develop)")
fi
git push origin develop_auto:develop ${lease_dev[@]+"${lease_dev[@]}"}
echo "develop replaced by develop_auto at $sha"
