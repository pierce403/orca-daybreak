#!/usr/bin/env bash
set -euo pipefail

die() {
  echo "::error::$*" >&2
  exit 1
}

[[ "${GITHUB_REPOSITORY:-}" == pierce403/orca-daybreak ]] || die 'This job may run only in pierce403/orca-daybreak.'
[[ "${GITHUB_REF:-}" == refs/heads/main ]] || die 'This job must run from the fork default branch.'
[[ "${EXPECTED_PR_HEAD:-}" =~ ^[0-9a-f]{40}$ ]] || die 'Expected PR head is missing or invalid.'
[[ "$(git remote get-url origin)" =~ ^https://github.com/pierce403/orca-daybreak(\.git)?$ ]] || die 'origin is not the owner fork.'

check_pr() {
  local pr state head
  pr="$(gh api repos/stablyai/orca/pulls/77770)" || die 'Could not read upstream PR #77770.'
  state="$(jq -r '.state' <<<"$pr")"
  head="$(jq -r '.head.sha' <<<"$pr")"
  [[ "$state" == open ]] || die "Upstream PR #77770 is $state; sync stopped."
  [[ "$head" == "$EXPECTED_PR_HEAD" ]] || die "Upstream PR #77770 moved to $head; review and update the pinned head before syncing."
}

check_pr
git remote add upstream https://github.com/stablyai/orca.git
git fetch --no-tags upstream +refs/heads/main:refs/remotes/upstream/main
git fetch --no-tags origin +refs/heads/daybreak:refs/remotes/origin/daybreak

old_head="$(git rev-parse refs/remotes/origin/daybreak)"
base="$(git merge-base refs/remotes/upstream/main "$old_head")" || die 'Daybreak has no common ancestor with upstream main.'
before="$(git rev-list --count "$base..$old_head")"
git config user.name 'github-actions[bot]'
git config user.email '41898282+github-actions[bot]@users.noreply.github.com'
git switch --create daybreak-sync "$old_head"
git rebase --reapply-cherry-picks --empty=stop --onto refs/remotes/upstream/main "$base" || die 'Rebase stopped on a conflict; the remote branch was not changed.'

after="$(git rev-list --count refs/remotes/upstream/main..HEAD)"
[[ "$before" == "$after" ]] || die "Rebase changed the fork commit count ($before to $after); the remote branch was not changed."
git merge-base --is-ancestor refs/remotes/upstream/main HEAD || die 'Rebase result does not contain upstream main.'
check_pr

if [[ "$(git rev-parse HEAD)" == "$old_head" ]]; then
  echo 'Daybreak already contains upstream main.'
  exit 0
fi

git push --force-with-lease="refs/heads/daybreak:$old_head" origin HEAD:refs/heads/daybreak
