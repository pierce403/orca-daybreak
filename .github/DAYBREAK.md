# Daybreak owner fork

The owner fork is `pierce403/orca-daybreak`. Its default branch is `main`; the `daybreak` branch carries the changes from [upstream PR #77770](https://github.com/stablyai/orca/pull/77770). The daily [check workflow](workflows/daybreak-sync.yml) runs from the fork's default branch, rebases in the runner, then checks changed code and builds Linux desktop and mobile web. It has read-only repository permission and never pushes. It fails visibly on conflicts, dropped commits, a moved PR head, or a merged or closed PR.

The [local sync script](scripts/sync-daybreak-local.sh) uses the existing Guandao `gh` login to update the fork. Run this one command from a clean child worktree of Orca; an Orca daily automation can run it at the desired time:

```bash
bash -c 'set -o pipefail; git fetch fork main && git show fork/main:.github/scripts/sync-daybreak-local.sh | bash'
```

It checks the pinned PR, fetches both remotes, creates a review branch, rebases without skipping commits, installs pinned dependencies, typechecks mobile, builds the release, and runs `pnpm check:changed` immediately before a lease push to the owner fork. It leaves conflicts and failed gates in the child worktree for review. The script refuses a primary checkout, dirty worktree, CI token, moved fork head, or unexpected `gh` account; it never pushes upstream. The PR head is pinned in the check workflow, release workflow, and local script. When the PR changes, review its diff and update all three pins before syncing.

The automation host needs a clean child worktree with HTTPS `origin` at `stablyai/orca`, HTTPS `fork` at `pierce403/orca-daybreak`, Docker, Node/Corepack, Python 3, `git`, `gh`, and `jq`. The local `gh` login must be `pierce403` with `repo` and `workflow` scopes; the script refuses `GH_TOKEN`, `GITHUB_TOKEN`, and GitHub Actions. Its background flag prevents test windows from taking desktop focus. A failed gate or rebase leaves a review branch instead of pushing.

The [Linux release workflow](workflows/daybreak-linux-release.yml) is a separate manual build. Supply the validated Daybreak source SHA and the upstream main SHA that the local build contained; the workflow checks both pins against the fork branch and upstream history, then runs mobile typecheck, changed-code checks, the release build, and AppImage packaging. It uploads an immutable run artifact with the AppImage, SHA-256 manifest, and source provenance. The workflow has read-only repository permission and cannot create a release targeting Daybreak's workflow changes.

```bash
gh workflow run daybreak-linux-release.yml --repo pierce403/orca-daybreak --ref main -f source_sha=DAYBREAK_SHA -f upstream_sha=TESTED_UPSTREAM_SHA
```

From a clean, current checkout of fork `main`, stage and verify the successful run artifact with the [local publisher](scripts/publish-daybreak-local.sh). It checks the run, PR, fork branch, upstream ancestry, artifact archive digest, AppImage checksum, and ELF header before printing the exact `gh release create` draft command. The separate `publish` command rechecks everything, refuses an existing tag or release, uploads a draft with both assets, verifies their release digests, then publishes the prerelease. Only run it after reviewing the staged asset.

```bash
bash .github/scripts/publish-daybreak-local.sh stage RUN_ID
bash .github/scripts/publish-daybreak-local.sh publish RUN_ID
```

On Guandao, the dedicated detached fork-main worktree at `/home/pierce/orca/workspaces/orca/daybreak-updater` supplies a stable entrypoint symlinked as `/home/pierce/.local/bin/orca-daybreak-update`. It checks its own and the updater's bytes against the checked-out Git commit, verifies the fork remote and local `pierce403` login, fetches fork main, and refuses to execute if main has moved beyond that reviewed pin. It never executes freshly fetched code. `rollback` uses the already verified local script without requiring the network. Review a future fork-main change and explicitly repin the dedicated worktree before using a new updater version.

`gh`, `jq`, `unsquashfs`, Python 3, and the local `orca-ide` CLI must be available. The update script verifies the owner-published prerelease, successful workflow run and attempt, immutable tag target, pinned reviewed PR head in the release, GitHub release asset digests, checksum manifest, and the extracted AppDir's commit and version. It validates an Actions artifact when that artifact is still available, but published assets remain installable after artifact expiration or a Daybreak branch rebase. When the branch or PR has advanced, it reports that the selected published release is older while continuing to validate its pinned source and build provenance. The published release and its owner remain the durable provenance source.

```bash
/home/pierce/.local/bin/orca-daybreak-update stage latest
/home/pierce/.local/bin/orca-daybreak-update preview latest
/home/pierce/.local/bin/orca-daybreak-update update latest
/home/pierce/.local/bin/orca-daybreak-update rollback
```

`stage` downloads, verifies, and extracts an AppDir without changing the normal launcher. `preview` additionally shows the exact cutover and rollback paths. For an isolated dry run, set `DAYBREAK_INSTALL_ROOT` and `DAYBREAK_DAILY_LAUNCHER` to disposable paths and copy the current launcher into the latter path; neither command changes the live app or profile. `update` stages first, then switches the actual `~/.local/bin/orca-daybreak` path used by `orca-ide.desktop` only after the Orca CLI reports no running app and no processes use the installed Daybreak tree. The known original launcher is backed up and can be restored with `rollback`; later updates preserve the prior version for rollback. The replacement launcher runs the extracted AppDir through the same version guard and with no `--user-data-dir` override, so the existing daily profile remains in use. Cutover is intentionally manual and refuses an unrecognized launcher. The stock `~/.local/bin/orca-linux.AppImage` remains untouched. Orca's in-app update feed remains pointed at upstream releases.
