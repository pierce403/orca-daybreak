#!/usr/bin/env bash
set -euo pipefail

repo=pierce403/orca-daybreak
root="${DAYBREAK_INSTALL_ROOT:-$HOME/.local/opt/orca-daybreak}"
link="${DAYBREAK_DAILY_LAUNCHER:-$HOME/.local/bin/orca-daybreak}"
legacy_sha=bf25441f3c0cefa1bdabd13120479bbb7090d61ccec8df9d080f54ebc7e42999

die() {
  echo "$*" >&2
  exit 1
}

[[ "$root" == /* && "$link" == /* ]] || die 'Install root and daily launcher must be absolute paths.'

require_idle() {
  local status
  status="$(timeout 8s "$HOME/.local/bin/orca-ide" status --json)" || die 'Cannot inspect Orca work; refusing launcher cutover.'
  jq -e '.result.app.running == false' <<<"$status" >/dev/null || die 'Orca is running; save and close live work before changing the daily launcher.'
  python3 - "$root" <<'PY'
import os
import sys
from pathlib import Path

root = Path(sys.argv[1]).resolve()
for process in Path('/proc').iterdir():
    if not process.name.isdigit() or int(process.name) == os.getpid():
        continue
    try:
        executable = (process / 'exe').resolve()
        args = (process / 'cmdline').read_bytes().split(b'\0')
    except (OSError, PermissionError):
        continue
    paths = [str(executable), *(part.decode(errors='replace') for part in args)]
    prefixes = (str(root / 'pr-77770-bea712a8872e') + '/', str(root / 'releases') + '/')
    if any(path.startswith(prefixes) for path in paths):
        print(f'Orca work still uses the Daybreak installation (PID {process.name}).', file=sys.stderr)
        raise SystemExit(1)
PY
}

latest_tag() {
  gh api "repos/$repo/releases?per_page=30" --jq '[.[] | select(.draft == false and .prerelease == true and (.tag_name | startswith("daybreak-")))][0].tag_name // empty'
}

verify_staged() {
  local dir="$1" source="$2" asset_digest="$3" manifest_digest="$4" metadata offset file
  [[ -f "$dir/orca-linux.AppImage" && -f "$dir/orca-linux.AppImage.sha256" && -x "$dir/app/AppRun" && -x "$dir/launcher" ]] || die 'Staged release is incomplete.'
  [[ "sha256:$(sha256sum "$dir/orca-linux.AppImage" | cut -d' ' -f1)" == "$asset_digest" ]] || die 'Staged AppImage differs from its release asset digest.'
  [[ "sha256:$(sha256sum "$dir/orca-linux.AppImage.sha256" | cut -d' ' -f1)" == "$manifest_digest" ]] || die 'Staged manifest differs from its release asset digest.'
  (cd "$dir" && sha256sum --check --status orca-linux.AppImage.sha256) || die 'Staged AppImage checksum mismatch.'
  metadata="$dir/app/resources/app.asar.unpacked/out/package.json"
  [[ "$(jq -r '.commit' "$metadata")" == "$source" ]] || die 'Extracted AppDir commit differs from the release source.'
  [[ "$(jq -r '.version' "$metadata")" == "$(cat "$dir/version")" ]] || die 'Extracted AppDir version differs from its launcher.'
  offset="$(ORCA_BACKGROUND_LAUNCH=1 "$dir/orca-linux.AppImage" --appimage-offset)" || die 'Cannot inspect the staged AppImage.'
  [[ "$offset" =~ ^[0-9]+$ ]] || die 'Invalid staged AppImage payload offset.'
  for file in AppRun resources/app.asar resources/app.asar.unpacked/out/package.json; do
    [[ "$(unsquashfs -quiet -offset "$offset" -cat "$dir/orca-linux.AppImage" "$file" 2>/dev/null | sha256sum | cut -d' ' -f1)" == "$(sha256sum "$dir/app/$file" | cut -d' ' -f1)" ]] || die "Extracted $file differs from the verified AppImage."
  done
  bash -n "$dir/launcher" || die 'Staged launcher has invalid shell syntax.'
}

stage() {
  local tag="$1" release source run_id run source_ref dest temp checksum workflow_sha artifact_id artifact_digest artifact_attempt artifact asset_digest manifest_digest offset metadata version current_head pr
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
  if artifact="$(gh api "repos/$repo/actions/artifacts/$artifact_id" 2>/dev/null)"; then
    [[ "$(jq -r '.workflow_run.id' <<<"$artifact")" == "$run_id" && "$(jq -r '.workflow_run.head_sha' <<<"$artifact")" == "$workflow_sha" && "$(jq -r '.name' <<<"$artifact")" == "daybreak-linux-$run_id-$artifact_attempt" && "$(jq -r '.digest' <<<"$artifact")" == "$artifact_digest" ]] || die 'Available build artifact provenance differs from the release.'
  fi
  current_head="$(gh api "repos/$repo/branches/daybreak" --jq '.commit.sha')" || die 'Cannot check the current Daybreak branch.'
  if [[ "$current_head" != "$source" ]]; then
    printf 'Published release %s is older than the current Daybreak branch %s; verified source is %s.\n' "$tag" "$current_head" "$source" >&2
  fi
  pr="$(gh api repos/stablyai/orca/pulls/77770)" || die 'Cannot check upstream PR #77770.'
  if [[ "$(jq -r '.head.sha' <<<"$pr")" != bea712a8872e0ab179fc8b0e3fb9cb34f98ce54d || "$(jq -r '.state' <<<"$pr")" != open ]]; then
    printf 'Published release %s refers to an earlier PR #77770 head or state; current state=%s head=%s.\n' "$tag" "$(jq -r '.state' <<<"$pr")" "$(jq -r '.head.sha' <<<"$pr")" >&2
  fi
  [[ "$(jq -r '[.assets[] | select(.name == "orca-linux.AppImage" and .uploader.login == "pierce403") ] | length' <<<"$release")" == 1 ]] || die 'Expected one owner AppImage asset.'
  [[ "$(jq -r '[.assets[] | select(.name == "orca-linux.AppImage.sha256" and .uploader.login == "pierce403") ] | length' <<<"$release")" == 1 ]] || die 'Expected one owner checksum asset.'
  asset_digest="$(jq -r '.assets[] | select(.name == "orca-linux.AppImage") | .digest' <<<"$release")"
  manifest_digest="$(jq -r '.assets[] | select(.name == "orca-linux.AppImage.sha256") | .digest' <<<"$release")"
  [[ "$asset_digest" =~ ^sha256:[0-9a-f]{64}$ && "$manifest_digest" =~ ^sha256:[0-9a-f]{64}$ ]] || die 'Release asset digests are invalid.'

  mkdir -p -m 700 "$root/releases"
  dest="$root/releases/$tag"
  if [[ -e "$dest" ]]; then
    verify_staged "$dest" "$source" "$asset_digest" "$manifest_digest"
    printf '%s\n' "$dest/app/AppRun"
    return
  fi
  temp="$(mktemp -d "$root/releases/.stage.XXXXXXXX")"
  trap 'rm -rf -- "$temp"' RETURN
  gh release download "$tag" --repo "$repo" --pattern orca-linux.AppImage --pattern orca-linux.AppImage.sha256 --dir "$temp"
  checksum="$(cat "$temp/orca-linux.AppImage.sha256")"
  [[ "$checksum" =~ ^[0-9a-f]{64}[[:space:]][[:space:]]orca-linux\.AppImage$ ]] || die 'Invalid checksum manifest.'
  (cd "$temp" && sha256sum --check --status orca-linux.AppImage.sha256) || die 'AppImage checksum mismatch.'
  [[ "sha256:$(sha256sum "$temp/orca-linux.AppImage" | cut -d' ' -f1)" == "$asset_digest" ]] || die 'AppImage differs from the published release asset digest.'
  [[ "sha256:$(sha256sum "$temp/orca-linux.AppImage.sha256" | cut -d' ' -f1)" == "$manifest_digest" ]] || die 'Manifest differs from the published release asset digest.'
  [[ "$(head -c 4 "$temp/orca-linux.AppImage" | od -An -tx1 | tr -d ' \n')" == 7f454c46 ]] || die 'Downloaded asset is not an ELF AppImage.'
  command -v unsquashfs >/dev/null || die 'unsquashfs is required to preserve the existing extracted AppDir launcher.'
  chmod 755 "$temp/orca-linux.AppImage"
  offset="$(ORCA_BACKGROUND_LAUNCH=1 "$temp/orca-linux.AppImage" --appimage-offset)" || die 'Cannot read the AppImage payload offset.'
  [[ "$offset" =~ ^[0-9]+$ ]] || die 'Invalid AppImage payload offset.'
  unsquashfs -quiet -offset "$offset" -dest "$temp/app" "$temp/orca-linux.AppImage" >/dev/null || die 'Cannot extract the verified AppImage.'
  metadata="$temp/app/resources/app.asar.unpacked/out/package.json"
  [[ -x "$temp/app/AppRun" && -f "$metadata" ]] || die 'Extracted AppDir is incomplete.'
  [[ "$(jq -r '.commit' "$metadata")" == "$source" ]] || die 'Extracted AppDir commit differs from the release source.'
  version="$(jq -er '.version | select(test("^[0-9A-Za-z.+-]+$"))' "$metadata")" || die 'Extracted AppDir version is invalid.'
  printf '%s\n' "$version" > "$temp/version"
  cat > "$temp/launcher" <<'LAUNCHER'
#!/usr/bin/env bash
set -euo pipefail

release_dir="$(dirname -- "$(readlink -f -- "${BASH_SOURCE[0]}")")"
expected="$(cat "$release_dir/version")"
app="$release_dir/app/AppRun"
status="$(timeout 8s "$HOME/.local/bin/orca-ide" status --json)" || {
  echo 'Cannot check the current Orca runtime; refusing to launch Daybreak.' >&2
  exit 1
}
if ! python3 -c 'import json,sys; s=json.load(sys.stdin)["result"]; r=s.get("runtime") or {}; running=s["app"]["running"]; version=r.get("appVersion"); sys.exit(0 if not running or version==sys.argv[1] else 1)' "$expected" <<<"$status"; then
  echo 'Another Orca build is running. Quit it after saving active work, then launch Daybreak again.' >&2
  exit 1
fi
exec env -u APPIMAGE -u APPDIR -u ORCA_CLI_COMMAND "$app" "$@"
LAUNCHER
  chmod 755 "$temp/launcher"
  verify_staged "$temp" "$source" "$asset_digest" "$manifest_digest"
  chmod -R a-w "$temp/app"
  mv -- "$temp" "$dest"
  trap - RETURN
  printf '%s\n' "$dest/app/AppRun"
}

current_launcher() {
  local target
  if [[ -L "$link" ]]; then
    target="$(readlink "$link")"
    [[ "$target" == "$root/releases/"*/launcher || "$target" == "$root/legacy/orca-daybreak" ]] || die 'Daily launcher points outside managed Daybreak releases.'
    [[ -f "$target" ]] || die 'Daily launcher target is missing.'
    printf '%s\n' "$target"
  elif [[ -f "$link" ]]; then
    [[ "$(sha256sum "$link" | cut -d' ' -f1)" == "$legacy_sha" ]] || die 'Unrecognized daily launcher; refusing to replace it.'
    printf '%s\n' "$root/legacy/orca-daybreak"
  else
    die 'Normal Orca desktop launcher is missing.'
  fi
}

activate() {
  local target="$1" previous temp
  [[ -x "$target" ]] || die 'Target launcher is missing.'
  previous="$(current_launcher)"
  [[ "$previous" != "$target" ]] || die 'That Daybreak launcher is already active.'
  require_idle
  if [[ ! -L "$link" ]]; then
    mkdir -p -m 700 "$root/legacy"
    if [[ -e "$previous" ]]; then
      cmp -s "$link" "$previous" || die 'Legacy launcher backup differs from the live launcher.'
    else
      install -m 755 "$link" "$previous"
    fi
  fi
  temp="$link.new.$$"
  printf '%s\n' "$previous" > "$root/previous.new.$$"
  ln -s "$target" "$temp"
  require_idle
  mv -f "$root/previous.new.$$" "$root/previous"
  mv -Tf "$temp" "$link"
  printf 'Activated normal daily launcher: %s\n' "$target"
}

case "${1:-}" in
  stage|preview|update)
    tag="${2:-latest}"
    [[ "$tag" != latest ]] || tag="$(latest_tag)"
    [[ -n "$tag" ]] || die 'No published Daybreak prerelease exists.'
    app="$(stage "$tag")"
    if [[ "$1" == preview ]]; then
      printf 'Would switch %s to %s\n' "$link" "$root/releases/$tag/launcher"
      printf 'Current launcher rollback target: %s\n' "$(current_launcher)"
      printf 'Preserved default daily profile: %s\n' "$HOME/.config/orca"
      printf 'Verified extracted AppDir: %s\n' "$app"
    elif [[ "$1" == update ]]; then
      activate "$root/releases/$tag/launcher"
    else
      printf '%s\n' "$app"
    fi
    ;;
  rollback)
    [[ -f "$root/previous" ]] || die 'No previous Daybreak launcher recorded.'
    previous="$(cat "$root/previous")"
    [[ "$previous" == "$root/releases/"*/launcher || "$previous" == "$root/legacy/orca-daybreak" ]] || die 'Previous launcher path is invalid.'
    activate "$previous"
    ;;
  *) die 'Usage: daybreak-appimage.sh stage|preview|update [latest|TAG] | rollback' ;;
esac
