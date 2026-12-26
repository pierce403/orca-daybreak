# Daybreak owner fork

The owner fork is `pierce403/orca-daybreak`. Its default branch is `main`; the `daybreak` branch carries the changes from [upstream PR #77770](https://github.com/stablyai/orca/pull/77770). The daily [check workflow](workflows/daybreak-sync.yml) runs from the fork's default branch, rebases in the runner, then checks changed code and builds Linux desktop and mobile web. It has read-only repository permission and never pushes. It fails visibly on conflicts, dropped commits, a moved PR head, or a merged or closed PR.

The [local sync script](scripts/sync-daybreak-local.sh) uses the existing Guandao `gh` login to update the fork. Run this one command from a clean child worktree of Orca; an Orca daily automation can run it at the desired time:

```bash
bash -c 'set -o pipefail; git fetch fork main && git show fork/main:.github/scripts/sync-daybreak-local.sh | bash'
```

It checks the pinned PR, fetches both remotes, creates a review branch, rebases without skipping commits, installs pinned dependencies, typechecks mobile, builds the release, and runs `pnpm check:changed` immediately before a lease push to the owner fork. It leaves conflicts and failed gates in the child worktree for review. The script refuses a primary checkout, dirty worktree, CI token, moved fork head, or unexpected `gh` account; it never pushes upstream. The PR head is pinned in the check workflow, release workflow, and local script. When the PR changes, review its diff and update all three pins before syncing.

The [Linux release workflow](workflows/daybreak-linux-release.yml) is a separate manual action. Supply the validated Daybreak source SHA and the upstream main SHA that the local build contained; the workflow checks both pins against the fork branch and upstream history, and refuses to publish if Daybreak moves during the build. It builds and publishes an AppImage and SHA-256 file as a fork prerelease. A failed build leaves no published update; a failed upload leaves a draft.

```bash
gh workflow run daybreak-linux-release.yml --repo pierce403/orca-daybreak --ref main -f source_sha=DAYBREAK_SHA -f upstream_sha=TESTED_UPSTREAM_SHA
```

On Guandao, use a trusted checkout of the fork's `main` branch. `gh` and `jq` must be installed and `gh` must be authenticated to GitHub. The update script verifies the published release, workflow result, tag target, current Daybreak commit, and asset checksum before changing the Daybreak launcher. It never writes the stock `~/.local/bin/orca-linux.AppImage` or Orca's existing profile.

```bash
bash .github/scripts/daybreak-appimage.sh stage latest
bash .github/scripts/daybreak-appimage.sh update latest
bash .github/scripts/daybreak-appimage.sh launch
bash .github/scripts/daybreak-appimage.sh rollback
```

`stage` downloads and verifies without changing the launcher. A dry run can set `DAYBREAK_INSTALL_ROOT` to a new temporary directory and run `stage TAG`; this still validates the release provenance and checksum. `update` stages and switches `~/.local/bin/orca-daybreak.AppImage` only while no Orca AppImage is running. `launch` uses a separate profile under `~/.local/opt/orca-daybreak/profile`. `rollback` switches the Daybreak launcher back to the previous staged release; it does not modify either profile. Use the script for Daybreak updates; Orca's in-app update feed remains pointed at upstream releases.
