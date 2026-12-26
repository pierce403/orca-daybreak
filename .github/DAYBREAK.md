# Daybreak owner fork

The owner fork is `pierce403/orca-daybreak`. Its default branch is `main`; the `daybreak` branch carries the changes from [upstream PR #77770](https://github.com/stablyai/orca/pull/77770). The daily [sync workflow](workflows/daybreak-sync.yml) runs from the fork's default branch and rebases `daybreak` onto upstream `main`. It stops on conflicts, an empty or dropped commit, a moved PR head, or a merged or closed PR. The remote branch changes only after all checks pass, using a lease on its old commit.

The PR head is pinned in both workflows. When the PR changes, review the new diff and update both pins before running sync. A conflict needs a manual port and review; do not resolve it by skipping fork commits. The [Linux release workflow](workflows/daybreak-linux-release.yml) is a separate manual action. It builds only a `daybreak` commit containing current upstream `main`, checks that the PR is still open and pinned, and publishes the AppImage and SHA-256 file as a fork prerelease. A failed build leaves no published update; a failed upload leaves a draft.

On Guandao, use a trusted checkout of the fork's `main` branch. `gh` and `jq` must be installed and `gh` must be authenticated to GitHub. The update script verifies the published release, workflow result, tag target, current Daybreak commit, and asset checksum before changing the Daybreak launcher. It never writes the stock `~/.local/bin/orca-linux.AppImage` or Orca's existing profile.

```bash
bash .github/scripts/daybreak-appimage.sh stage latest
bash .github/scripts/daybreak-appimage.sh update latest
bash .github/scripts/daybreak-appimage.sh launch
bash .github/scripts/daybreak-appimage.sh rollback
```

`stage` downloads and verifies without changing the launcher. `update` stages and switches `~/.local/bin/orca-daybreak.AppImage` only while no Orca AppImage is running. `launch` uses a separate profile under `~/.local/opt/orca-daybreak/profile`. `rollback` switches the Daybreak launcher back to the previous staged release; it does not modify either profile. Use the script for Daybreak updates; Orca's in-app update feed remains pointed at upstream releases.
