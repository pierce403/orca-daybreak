#!/usr/bin/env bash
set -euo pipefail

repo=pierce403/orca-daybreak
expected_pr_head=bea712a8872e0ab179fc8b0e3fb9cb34f98ce54d
mode="${1:-}"
run_id="${2:-}"

die() {
  echo "$*" >&2
  exit 1
}

[[ "$mode" == stage || "$mode" == publish ]] || die 'Usage: publish-daybreak-local.sh stage|publish RUN_ID'
[[ "$run_id" =~ ^[0-9]+$ ]] || die 'A numeric workflow run ID is required.'
[[ -z "${GITHUB_ACTIONS:-}${GH_TOKEN:-}${GITHUB_TOKEN:-}" ]] || die 'Use the local gh login, not a CI or environment token.'
[[ "$(gh api user --jq .login)" == pierce403 ]] || die 'The active local gh login must be pierce403.'
[[ "$(git remote get-url fork)" =~ ^https://github.com/pierce403/orca-daybreak(\.git)?$ ]] || die 'fork must be the owner fork.'
[[ "$(git remote get-url origin)" =~ ^https://github.com/stablyai/orca(\.git)?$ ]] || die 'origin must be upstream Orca.'
[[ -z "$(git status --porcelain)" ]] || die 'The publisher worktree must be clean.'
workflow_sha="$(git rev-parse HEAD)"
[[ "$workflow_sha" == "$(git ls-remote fork refs/heads/main | cut -f1)" ]] || die 'Use the current trusted fork main checkout.'

run="$(gh api "repos/$repo/actions/runs/$run_id")" || die 'The build run is unavailable.'
run_attempt="$(jq -r '.run_attempt' <<<"$run")"
[[ "$run_attempt" =~ ^[0-9]+$ ]] || die 'The build run attempt is invalid.'
[[ "$(jq -r '.name' <<<"$run")" == 'Release Daybreak Linux AppImage' &&
   "$(jq -r '.event' <<<"$run")" == workflow_dispatch &&
   "$(jq -r '.status' <<<"$run")" == completed &&
   "$(jq -r '.conclusion' <<<"$run")" == success &&
   "$(jq -r '.head_branch' <<<"$run")" == main &&
   "$(jq -r '.head_repository.full_name' <<<"$run")" == "$repo" &&
   "$(jq -r '.head_sha' <<<"$run")" == "$workflow_sha" ]] || die 'The successful build did not run this fork main workflow.'

pr="$(gh api repos/stablyai/orca/pulls/77770)" || die 'Could not read upstream PR #77770.'
[[ "$(jq -r '.state' <<<"$pr")" == open && "$(jq -r '.head.sha' <<<"$pr")" == "$expected_pr_head" ]] || die 'Upstream PR #77770 changed or closed.'

artifact_name="daybreak-linux-$run_id-$run_attempt"
artifacts="$(gh api "repos/$repo/actions/runs/$run_id/artifacts?per_page=100")" || die 'Could not list build artifacts.'
[[ "$(jq --arg name "$artifact_name" '[.artifacts[] | select(.name == $name)] | length' <<<"$artifacts")" == 1 ]] || die 'Expected exactly one artifact for this run attempt.'
artifact="$(jq --arg name "$artifact_name" '.artifacts[] | select(.name == $name)' <<<"$artifacts")"
artifact_id="$(jq -r '.id' <<<"$artifact")"
artifact_digest="$(jq -r '.digest' <<<"$artifact")"
[[ "$artifact_id" =~ ^[0-9]+$ && "$artifact_digest" =~ ^sha256:[0-9a-f]{64}$ ]] || die 'Artifact identity or digest is invalid.'
[[ "$(jq -r '.expired' <<<"$artifact")" == false && "$(jq -r '.workflow_run.id' <<<"$artifact")" == "$run_id" &&
   "$(jq -r '.workflow_run.head_sha' <<<"$artifact")" == "$workflow_sha" ]] || die 'Artifact does not belong to the successful build.'

root="$(git rev-parse --show-toplevel)"
publish_root="${DAYBREAK_PUBLISH_ROOT:-$root/.build/daybreak-publish}"
mkdir -p -m 700 "$publish_root"
stage_dir="$publish_root/$run_id-$run_attempt"
if [[ -e "$stage_dir" ]]; then
  [[ -d "$stage_dir" ]] || die 'An unexpected file occupies the stage path.'
else
  temp="$(mktemp -d "$publish_root/.stage.XXXXXXXX")"
  trap 'rm -rf -- "$temp"' EXIT
  gh api "repos/$repo/actions/artifacts/$artifact_id/zip" > "$temp/artifact.zip"
  [[ "$(sha256sum "$temp/artifact.zip" | cut -d ' ' -f1)" == "${artifact_digest#sha256:}" ]] || die 'The downloaded artifact archive digest does not match GitHub.'
  python3 - "$temp/artifact.zip" "$temp" <<'PY'
from pathlib import Path
from shutil import copyfileobj
from sys import argv
from zipfile import ZipFile

expected = {'orca-linux.AppImage', 'orca-linux.AppImage.sha256', 'daybreak-provenance.json'}
with ZipFile(argv[1]) as archive:
    if set(archive.namelist()) != expected or len(archive.namelist()) != len(expected):
        raise SystemExit('Artifact contents differ from the three expected files.')
    for name in expected:
        with archive.open(name) as source, (Path(argv[2]) / name).open('wb') as target:
            copyfileobj(source, target)
PY
  mv -- "$temp" "$stage_dir"
  trap - EXIT
fi

[[ "$(sha256sum "$stage_dir/artifact.zip" | cut -d ' ' -f1)" == "${artifact_digest#sha256:}" ]] || die 'The staged artifact archive digest changed.'
python3 - "$stage_dir/artifact.zip" "$stage_dir" <<'PY'
from hashlib import sha256
from pathlib import Path
from sys import argv
from zipfile import ZipFile

expected = {'orca-linux.AppImage', 'orca-linux.AppImage.sha256', 'daybreak-provenance.json'}
def digest(stream):
    value = sha256()
    for chunk in iter(lambda: stream.read(1024 * 1024), b''):
        value.update(chunk)
    return value.digest()

with ZipFile(argv[1]) as archive:
    if set(archive.namelist()) != expected or len(archive.namelist()) != len(expected):
        raise SystemExit('Staged artifact contents differ from the expected files.')
    for name in expected:
        with archive.open(name) as source, (Path(argv[2]) / name).open('rb') as staged:
            if digest(source) != digest(staged):
                raise SystemExit(f'Staged {name} differs from the verified archive.')
PY
provenance="$stage_dir/daybreak-provenance.json"
source_sha="$(jq -r '.source_sha' "$provenance")"
upstream_sha="$(jq -r '.upstream_sha' "$provenance")"
[[ "$source_sha" =~ ^[0-9a-f]{40}$ && "$upstream_sha" =~ ^[0-9a-f]{40}$ ]] || die 'Artifact provenance commits are invalid.'
jq -e --arg pr "$expected_pr_head" --arg workflow "$workflow_sha" --argjson run "$run_id" --argjson attempt "$run_attempt" \
  '.pr_head == $pr and .workflow_sha == $workflow and .run_id == $run and .run_attempt == $attempt' \
  "$provenance" >/dev/null || die 'Artifact provenance does not match this run and PR.'
[[ "$(git ls-remote fork refs/heads/daybreak | cut -f1)" == "$source_sha" ]] || die 'Daybreak moved since the build; review the artifact before publishing.'
git fetch --no-tags origin +refs/heads/main:refs/remotes/origin/main
git fetch --no-tags fork +refs/heads/daybreak:refs/remotes/fork/daybreak
git merge-base --is-ancestor "$upstream_sha" refs/remotes/origin/main || die 'The tested upstream commit left main.'
git merge-base --is-ancestor "$upstream_sha" "$source_sha" || die 'The source does not contain the tested upstream commit.'

manifest="$stage_dir/orca-linux.AppImage.sha256"
[[ "$(cat "$manifest")" =~ ^[0-9a-f]{64}[[:space:]][[:space:]]orca-linux\.AppImage$ ]] || die 'The checksum manifest is invalid.'
(cd "$stage_dir" && sha256sum --check --status orca-linux.AppImage.sha256) || die 'The AppImage checksum does not match.'
[[ "$(head -c 4 "$stage_dir/orca-linux.AppImage" | od -An -tx1 | tr -d ' \n')" == 7f454c46 ]] || die 'The AppImage is not an ELF executable.'
tag="daybreak-$run_id-${source_sha:0:12}"
body="$stage_dir/release-body.md"
printf 'Source-Commit: %s\nUpstream-Commit: %s\nWorkflow-Commit: %s\nWorkflow-Run: %s\nArtifact-Attempt: %s\nArtifact-ID: %s\nArtifact-Digest: %s\nPR-Head: %s\n' \
  "$source_sha" "$upstream_sha" "$workflow_sha" "$run_id" "$run_attempt" "$artifact_id" "$artifact_digest" "$expected_pr_head" > "$body"
printf 'Verified artifact: %s\nAppImage SHA-256: %s\nArchive digest: %s\nRelease tag: %s\n' \
  "$stage_dir" "$(cut -d ' ' -f1 "$manifest")" "$artifact_digest" "$tag"

if [[ "$mode" == stage ]]; then
  printf 'To publish after review: bash .github/scripts/publish-daybreak-local.sh publish %s\n' "$run_id"
  printf 'Verified draft command: gh release create %q %q %q --repo %q --target %q --title %q --notes-file %q --draft --prerelease\n' \
    "$tag" "$stage_dir/orca-linux.AppImage" "$manifest" "$repo" "$source_sha" "$tag" "$body"
  exit 0
fi

if gh release view "$tag" --repo "$repo" >/dev/null 2>&1; then
  die "Release $tag already exists; refusing a duplicate."
fi
if gh api "repos/$repo/git/ref/tags/$tag" >/dev/null 2>&1; then
  die "Tag $tag already exists; refusing a duplicate."
fi
gh release create "$tag" "$stage_dir/orca-linux.AppImage" "$manifest" \
  --repo "$repo" --target "$source_sha" --title "$tag" --notes-file "$body" --draft --prerelease
release="$(gh api "repos/$repo/releases/tags/$tag")" || die 'The draft release could not be read back.'
[[ "$(jq -r '.draft' <<<"$release")" == true && "$(jq -r '.target_commitish' <<<"$release")" == "$source_sha" ]] || die 'The draft release target differs from the verified source.'
for name in orca-linux.AppImage orca-linux.AppImage.sha256; do
  local_digest="$(sha256sum "$stage_dir/$name" | cut -d ' ' -f1)"
  [[ "$(jq --arg name "$name" '[.assets[] | select(.name == $name)] | length' <<<"$release")" == 1 ]] || die "The draft release lacks $name."
  [[ "$(jq -r --arg name "$name" '.assets[] | select(.name == $name) | .digest' <<<"$release")" == "sha256:$local_digest" ]] || die "The uploaded $name digest differs; the release remains a draft."
done
gh release edit "$tag" --repo "$repo" --draft=false --prerelease
echo "Published verified Daybreak prerelease $tag."
