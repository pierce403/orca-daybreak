#!/usr/bin/env bash
set -euo pipefail

export ORCA_BACKGROUND_LAUNCH=1 GIT_TERMINAL_PROMPT=0 GH_PROMPT_DISABLED=1
expected_pr_head=bea712a8872e0ab179fc8b0e3fb9cb34f98ce54d

die() {
  echo "$*" >&2
  exit 1
}

[[ -z "${GITHUB_ACTIONS:-}${GH_TOKEN:-}${GITHUB_TOKEN:-}" ]] || die 'Use the local gh login, not a CI or environment token.'
[[ "$(gh api user --jq .login)" == pierce403 ]] || die 'The active local gh login must be pierce403.'
root="$(git rev-parse --show-toplevel)"
primary="$(git worktree list --porcelain | sed -n '1s/^worktree //p')"
[[ "$root" != "$primary" ]] || die 'Run only in an isolated child worktree.'
[[ -z "$(git status --porcelain)" ]] || die 'The child worktree must be clean.'
[[ "$(git remote get-url origin)" =~ ^https://github.com/stablyai/orca(\.git)?$ ]] || die 'origin must be upstream Orca.'
[[ "$(git remote get-url fork)" =~ ^https://github.com/pierce403/orca-daybreak(\.git)?$ ]] || die 'fork must be the owner fork.'
command -v corepack >/dev/null || die 'corepack is required for the pinned pnpm version.'

check_pr() {
  local pr
  pr="$(gh api repos/stablyai/orca/pulls/77770)" || die 'Could not read upstream PR #77770.'
  [[ "$(jq -r '.state' <<<"$pr")" == open ]] || die 'Upstream PR #77770 is closed.'
  [[ "$(jq -r '.head.sha' <<<"$pr")" == "$expected_pr_head" ]] || die 'Upstream PR #77770 moved; review the new diff before syncing.'
}

check_pr
git fetch --no-tags origin +refs/heads/main:refs/remotes/origin/main
git fetch --no-tags fork +refs/heads/daybreak:refs/remotes/fork/daybreak
old_head="$(git rev-parse refs/remotes/fork/daybreak)"
base="$(git merge-base refs/remotes/origin/main "$old_head")" || die 'Daybreak has no common ancestor with upstream main.'
before="$(git rev-list --count "$base..$old_head")"
[[ "$before" -gt 0 ]] || die 'Daybreak has no fork commits to preserve.'
if git merge-base --is-ancestor refs/remotes/origin/main "$old_head"; then
  echo "Daybreak $old_head already contains the fetched upstream main."
  exit 0
fi

review_branch="daybreak-sync-$(date -u +%Y%m%dT%H%M%SZ)-$$"
git switch --create "$review_branch" "$old_head"
git rebase --reapply-cherry-picks --empty=stop --onto refs/remotes/origin/main "$base" || die "Rebase stopped; inspect $review_branch in $root and resolve the conflict manually."
after="$(git rev-list --count refs/remotes/origin/main..HEAD)"
[[ "$before" == "$after" ]] || die "Rebase changed the fork commit count ($before to $after); $review_branch is left for review."
git merge-base --is-ancestor refs/remotes/origin/main HEAD || die 'The result does not contain the fetched upstream main.'

corepack pnpm install --frozen-lockfile --ignore-scripts
corepack pnpm rebuild bun
corepack pnpm run postinstall
corepack pnpm -C mobile install --frozen-lockfile
corepack pnpm -C mobile typecheck
corepack pnpm build:release
corepack pnpm check:changed

check_pr
[[ "$(git ls-remote fork refs/heads/daybreak | cut -f1)" == "$old_head" ]] || die "Daybreak moved during validation; $review_branch is left for review."
new_head="$(git rev-parse HEAD)"
git push --force-with-lease="refs/heads/daybreak:$old_head" fork HEAD:refs/heads/daybreak
[[ "$(git ls-remote fork refs/heads/daybreak | cut -f1)" == "$new_head" ]] || die 'The remote Daybreak head did not match the validated commit.'
echo "Updated fork daybreak from $old_head to $new_head; review branch $review_branch remains available."
