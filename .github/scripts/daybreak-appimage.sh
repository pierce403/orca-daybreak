#!/usr/bin/env bash
set -euo pipefail

repo=pierce403/orca-daybreak
root="${DAYBREAK_INSTALL_ROOT:-$HOME/.local/opt/orca-daybreak}"
link="${DAYBREAK_LAUNCH_LINK:-$HOME/.local/bin/orca-daybreak.AppImage}"
profile="$root/profile"

die() {
  echo "$*" >&2
  exit 1
}

running_app() {
  python3 - <<'PY'
import os
from pathlib import Path

for process in Path('/proc').iterdir():
    if not process.name.isdigit() or int(process.name) == os.getpid():
        continue
    try:
        args = (process / 'cmdline').read_bytes().split(b'\0')
    except (OSError, PermissionError):
        continue
    if not args:
        continue
    executable = args[0].decode(errors='replace')
    if executable.endswith('/orca-linux.AppImage') or '/.mount_orca' in executable:
        print(f'Orca AppImage process {process.name}: {executable}', file=os.sys.stderr)
        raise SystemExit(0)
raise SystemExit(1)
PY
}

require_idle() {
  if running_app; then
    die 'An Orca AppImage is running. Close live work before changing the Daybreak launcher.'
  fi
}

latest_tag() {
  gh api "repos/$repo/releases?per_page=30" --jq '[.[] | select(.draft == false and .prerelease == true and (.tag_name | startswith("daybreak-")))][0].tag_name // empty'
}

stage() {
  local tag="$1" release source run_id run source_ref dest temp checksum workflow_sha artifact_id artifact_digest artifact_attempt artifact
  [[ "$tag" =~ ^daybreak-[0-9]+-[0-9a-f]{12}$ ]] || die 'Expected a Daybreak release tag.'
  release="$(gh api "repos/$repo/releases/tags/$tag")" || die 'Release not found.'
  [[ "$(jq -r '.draft' <<<"$release")" == false && "$(jq -r '.prerelease' <<<"$release")" == true ]] || die 'Release is not published as a Daybreak prerelease.'
  [[ "$(jq -r '.author.login' <<<"$release")" == pierce403 ]] || die 'Release was not published by the owner.'
  source="$(jq -r '.body | capture("Source-Commit: (?<sha>[0-9a-f]{40})").sha' <<<"$release")" || die 'Release source commit is missing.'
  run_id="$(jq -r '.body | capture("Workflow-Run: (?<id>[0-9]+)").id' <<<"$release")" || die 'Release workflow run is missing.'
  workflow_sha="$(jq -r '.body | capture("Workflow-Commit: (?<sha>[0-9a-f]{40})").sha' <<<"$release")" || die 'Release workflow commit is missing.'
  artifact_id="$(jq -r '.body | capture("Artifact-ID: (?<id>[0-9]+)").id' <<<"$release")" || die 'Release artifact ID is missing.'
  artifact_digest="$(jq -r '.body | capture("Artifact-Digest: (?<digest>sha256:[0-9a-f]{64})").digest' <<<"$release")" || die 'Release artifact digest is missing.'
  artifact_attempt="$(jq -r '.body | capture("Artifact-Attempt: (?<attempt>[0-9]+)").attempt' <<<"$release")" || die 'Release artifact attempt is missing.'
  [[ "$(jq -r '.body | capture("PR-Head: (?<sha>[0-9a-f]{40})").sha' <<<"$release")" == bea712a8872e0ab179fc8b0e3fb9cb34f98ce54d ]] || die 'Release PR head differs from the pinned review.'
  [[ "$tag" == "daybreak-$run_id-${source:0:12}" ]] || die 'Release tag does not match its source and run.'
  [[ "$(jq -r '.target_commitish' <<<"$release")" == "$source" ]] || die 'Release target does not match its source.'
  source_ref="$(gh api "repos/$repo/git/ref/tags/$tag" --jq '.object.sha')" || die 'Release tag is missing.'
  [[ "$source_ref" == "$source" ]] || die 'Release tag does not point to its source commit.'
  run="$(gh api "repos/$repo/actions/runs/$run_id")" || die 'Release workflow run is unavailable.'
  [[ "$(jq -r '.name' <<<"$run")" == 'Release Daybreak Linux AppImage' && "$(jq -r '.event' <<<"$run")" == workflow_dispatch && "$(jq -r '.conclusion' <<<"$run")" == success ]] || die 'Release workflow did not complete successfully.'
  [[ "$(jq -r '.head_repository.full_name' <<<"$run")" == "$repo" && "$(jq -r '.head_sha' <<<"$run")" == "$workflow_sha" && "$(jq -r '.run_attempt' <<<"$run")" == "$artifact_attempt" ]] || die 'Release workflow source or attempt differs.'
  artifact="$(gh api "repos/$repo/actions/artifacts/$artifact_id")" || die 'Release build artifact is unavailable.'
  [[ "$(jq -r '.workflow_run.id' <<<"$artifact")" == "$run_id" && "$(jq -r '.workflow_run.head_sha' <<<"$artifact")" == "$workflow_sha" && "$(jq -r '.name' <<<"$artifact")" == "daybreak-linux-$run_id-$artifact_attempt" && "$(jq -r '.digest' <<<"$artifact")" == "$artifact_digest" && "$(jq -r '.expired' <<<"$artifact")" == false ]] || die 'Release artifact provenance differs from the successful workflow.'
  [[ "$(gh api "repos/$repo/branches/daybreak" --jq '.commit.sha')" == "$source" ]] || die 'Release is not built from the current Daybreak branch.'

  mkdir -p -m 700 "$root/releases"
  dest="$root/releases/$tag"
  if [[ -e "$dest" ]]; then
    (cd "$dest" && sha256sum --check --status orca-linux.AppImage.sha256) || die 'Existing staged AppImage failed its checksum.'
    printf '%s\n' "$dest/orca-linux.AppImage"
    return
  fi
  temp="$(mktemp -d "$root/releases/.stage.XXXXXXXX")"
  trap 'rm -rf -- "$temp"' RETURN
  gh release download "$tag" --repo "$repo" --pattern orca-linux.AppImage --pattern orca-linux.AppImage.sha256 --dir "$temp"
  checksum="$(cat "$temp/orca-linux.AppImage.sha256")"
  [[ "$checksum" =~ ^[0-9a-f]{64}[[:space:]][[:space:]]orca-linux\.AppImage$ ]] || die 'Invalid checksum manifest.'
  (cd "$temp" && sha256sum --check --status orca-linux.AppImage.sha256) || die 'AppImage checksum mismatch.'
  [[ "$(head -c 4 "$temp/orca-linux.AppImage" | od -An -tx1 | tr -d ' \n')" == 7f454c46 ]] || die 'Downloaded asset is not an ELF AppImage.'
  chmod 755 "$temp/orca-linux.AppImage"
  mv -- "$temp" "$dest"
  trap - RETURN
  printf '%s\n' "$dest/orca-linux.AppImage"
}

activate() {
  local target="$1" previous temp
  require_idle
  [[ -f "$root/releases/$target/orca-linux.AppImage" ]] || die 'Stage that release before activation.'
  mkdir -p "$(dirname "$link")"
  previous=''
  if [[ -L "$link" ]]; then
    previous="$(readlink "$link")"
    [[ "$previous" == "$root/releases/"*/orca-linux.AppImage ]] || die 'Launcher points outside the Daybreak release directory.'
  elif [[ -e "$link" ]]; then
    die 'Launcher exists and is not a symlink.'
  fi
  temp="$link.new.$$"
  ln -s "$root/releases/$target/orca-linux.AppImage" "$temp"
  mv -Tf "$temp" "$link"
  printf '%s\n' "$previous" > "$root/previous.new.$$"
  mv -f "$root/previous.new.$$" "$root/previous"
  printf 'Activated %s\n' "$target"
}

case "${1:-}" in
  stage)
    tag="${2:-latest}"
    [[ "$tag" != latest ]] || tag="$(latest_tag)"
    [[ -n "$tag" ]] || die 'No published Daybreak release exists.'
    stage "$tag"
    ;;
  update)
    tag="${2:-latest}"
    [[ "$tag" != latest ]] || tag="$(latest_tag)"
    [[ -n "$tag" ]] || die 'No published Daybreak release exists.'
    require_idle
    stage "$tag" >/dev/null
    activate "$tag"
    ;;
  rollback)
    require_idle
    [[ -f "$root/previous" ]] || die 'No previous Daybreak release recorded.'
    previous="$(cat "$root/previous")"
    [[ "$previous" == "$root/releases/"*/orca-linux.AppImage && -f "$previous" ]] || die 'Previous release path is invalid.'
    activate "$(basename "$(dirname "$previous")")"
    ;;
  launch)
    [[ -L "$link" ]] || die 'No active Daybreak AppImage.'
    mkdir -p -m 700 "$profile"
    exec "$link" "--user-data-dir=$profile" "${@:2}"
    ;;
  *) die 'Usage: daybreak-appimage.sh stage [latest|TAG] | update [latest|TAG] | rollback | launch [APP_ARGS...]' ;;
esac
