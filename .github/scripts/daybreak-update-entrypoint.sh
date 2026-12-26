#!/usr/bin/env bash
set -euo pipefail

die() {
  echo "$*" >&2
  exit 1
}

case "${1:-}" in
  stage|preview|update|rollback) ;;
  *) die 'Usage: orca-daybreak-update stage|preview|update [latest|TAG] | rollback' ;;
esac

self="$(readlink -f -- "${BASH_SOURCE[0]}")"
checkout="$(git -C "$(dirname "$self")" rev-parse --show-toplevel)" || die 'The dedicated fork checkout is unavailable.'
[[ "$self" == "$checkout/.github/scripts/daybreak-update-entrypoint.sh" ]] || die 'Entrypoint is outside the dedicated fork checkout.'
[[ "$checkout" != "$(git -C "$checkout" worktree list --porcelain | sed -n '1s/^worktree //p')" ]] || die 'Refusing to run from the primary checkout.'
if git -C "$checkout" symbolic-ref -q HEAD >/dev/null; then
  die 'The dedicated fork checkout must be detached at its reviewed commit.'
fi
[[ "$(git -C "$checkout" remote get-url origin)" =~ ^https://github.com/stablyai/orca(\.git)?$ ]] || die 'origin is not upstream Orca.'
[[ "$(git -C "$checkout" remote get-url fork)" =~ ^https://github.com/pierce403/orca-daybreak(\.git)?$ ]] || die 'fork is not the owner fork.'
pin="$(git -C "$checkout" rev-parse HEAD)"
git -C "$checkout" show "$pin:.github/scripts/daybreak-update-entrypoint.sh" | cmp -s - "$self" || die 'Entrypoint differs from its pinned commit.'
git -C "$checkout" show "$pin:.github/scripts/daybreak-appimage.sh" | cmp -s - "$checkout/.github/scripts/daybreak-appimage.sh" || die 'Updater differs from its pinned commit.'

if [[ "$1" != rollback ]]; then
  [[ -z "$(git -C "$checkout" status --porcelain)" ]] || die 'The dedicated fork checkout has local changes.'
  [[ -z "${GITHUB_ACTIONS:-}${GH_TOKEN:-}${GITHUB_TOKEN:-}" ]] || die 'Use the local gh login, not a CI or environment token.'
  [[ "$(gh api user --jq .login)" == pierce403 ]] || die 'The local gh login must be pierce403.'
  git -C "$checkout" fetch --no-tags fork +refs/heads/main:refs/remotes/fork/main
  [[ "$(git -C "$checkout" rev-parse refs/remotes/fork/main)" == "$pin" ]] || die 'Fork main advanced; review and repin the dedicated checkout before running its updater.'
  [[ "$(git -C "$checkout" ls-remote fork refs/heads/main | cut -f1)" == "$pin" ]] || die 'Fork main moved during verification.'
fi

exec bash "$checkout/.github/scripts/daybreak-appimage.sh" "$@"
