#!/usr/bin/env bash
# Local test for build-develop-auto.sh using a bare origin and a stubbed gh.
set -euo pipefail
SCRIPT="$(cd "$(dirname "$0")" && pwd)/build-develop-auto.sh"
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
export GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@t GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@t

mkdir "$T/bin"
cat > "$T/bin/gh" <<'STUB'
#!/usr/bin/env bash
# gh pr view N ...: prints "<STATE>\t<branch>" from $PR_FIXTURE lines "N STATE branch"
n="$3"; line="$(grep "^$n " "$PR_FIXTURE")" || exit 1
set -- $line; printf '%s\t%s\n' "$2" "$3"
STUB
chmod +x "$T/bin/gh"; export PATH="$T/bin:$PATH" PR_FIXTURE="$T/prs"

git init -q --bare -b main "$T/origin.git"
git clone -q "$T/origin.git" "$T/w" 2>/dev/null; cd "$T/w"
git checkout -q -b main
mkdir services tools; echo a > services/a.txt; echo b > tools/b.txt
git add .; git commit -qm init; git push -q origin main
for pair in "5 feat-a services/a.txt" "6 feat-b tools/b.txt" "7 feat-c services/a.txt"; do
  # shellcheck disable=SC2086
  set -- $pair
  git checkout -q -b "$2" main; echo "$2" >> "$3"; git commit -qam "$2"; git push -q origin "$2"
done
git checkout -q main
printf '5 OPEN feat-a\n6 OPEN feat-b\n7 OPEN feat-c\n' > "$T/prs"

run() { PR_NUMBER="$1" PR_BRANCH="$2" GITHUB_OUTPUT="$T/out" DRY_RUN="${3:-false}" "$SCRIPT" >"$T/log" 2>&1; }
fail() { echo "FAIL: $1"; cat "$T/log"; exit 1; }
rm -f "$T/out"

# 1. fresh deploy of 5
run 5 feat-a || fail "deploy 5"
[ "$(git rev-parse origin/develop)" = "$(git rev-parse origin/develop_auto)" ] || fail "develop != develop_auto"
grep -q 'included_prs=5$' "$T/out" || fail "included 5"

# 2. deploy 6: carries 5
run 6 feat-b || fail "deploy 6"
grep -q 'included_prs=5 6$' "$T/out" || fail "included 5 6"
grep -q feat-a <(git show origin/develop:services/a.txt) || fail "5 content missing"

# 3. PR 5 closed: dropped on next deploy
printf '5 CLOSED feat-a\n6 OPEN feat-b\n7 OPEN feat-c\n' > "$T/prs"
run 7 feat-c || fail "deploy 7"
grep -q 'included_prs=6 7$' "$T/out" || fail "5 should be dropped"

# 4. dry run does not move develop
before="$(git ls-remote origin develop)"
run 7 feat-c true || fail "dry run"
[ "$before" = "$(git ls-remote origin develop)" ] || fail "dry run moved develop"

# 5. conflict (5 and 7 both edit services/a.txt) leaves develop untouched and names earlier PR
printf '5 OPEN feat-a\n6 OPEN feat-b\n7 OPEN feat-c\n' > "$T/prs"
before="$(git ls-remote origin develop)"
: > "$T/out"
if run 5 feat-a; then fail "expected conflict"; fi
grep -q 'conflict_files=services/a.txt' "$T/out" || fail "conflict files"
grep -q 'conflict_pr=7' "$T/out" || fail "conflict pr"
grep -q 'conflict_with=5' "$T/out" || fail "conflict with"
[ "$before" = "$(git ls-remote origin develop)" ] || fail "conflict moved develop"

# 6. conflict directly with main leaves conflict_with empty
git checkout -q -b feat-main-conflict main
echo "conflict with main" >> services/a.txt
git commit -qam "feat-main-conflict"
git push -q origin feat-main-conflict
git checkout -q main
echo "main change" >> services/a.txt
git commit -qam "main change"
git push -q origin main
printf '5 CLOSED feat-a\n6 CLOSED feat-b\n7 CLOSED feat-c\n8 OPEN feat-main-conflict\n' > "$T/prs"
: > "$T/out"
if run 8 feat-main-conflict; then fail "expected conflict with main"; fi
grep -q 'conflict_pr=8' "$T/out" || fail "conflict pr 8"
grep -q '^conflict_with=$' "$T/out" || fail "conflict with main should be empty"

# 7. a failed GitHub lookup stops the deploy instead of silently dropping the PR
printf '9 OPEN feat-a\n' > "$T/prs"
before="$(git ls-remote origin develop)"
: > "$T/out"
if run 5 feat-a; then fail "expected lookup failure to stop the deploy"; fi
grep -q 'Could not look up PR' "$T/log" || fail "lookup failure message"
[ "$before" = "$(git ls-remote origin develop)" ] || fail "lookup failure moved develop"

# 8. a missing branch for the requested PR fails instead of rebuilding develop without it
printf '5 OPEN feat-missing\n6 OPEN feat-b\n' > "$T/prs"
before="$(git ls-remote origin develop)"
: > "$T/out"
if run 5 feat-missing; then fail "expected missing branch to stop the deploy"; fi
grep -q 'not found on origin' "$T/log" || fail "missing branch message"
[ "$before" = "$(git ls-remote origin develop)" ] || fail "missing branch moved develop"

echo "all passed"
