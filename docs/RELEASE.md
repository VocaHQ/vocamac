# VocaMac Release Process

## Overview

VocaMac uses GitHub Actions for CI/CD. Releases are triggered by pushing a version tag (e.g., `v0.1.0`). The release workflow builds the app, creates a DMG and ZIP archive, generates checksums, and publishes a draft GitHub Release.

## Versioning

We follow [Semantic Versioning](https://semver.org/):

```
vMAJOR.MINOR.PATCH
```

- **MAJOR** - Breaking changes or significant redesigns
- **MINOR** - New features, backward compatible
- **PATCH** - Bug fixes, minor improvements

Pre-release versions use suffixes: `v0.1.0-alpha`, `v0.1.0-beta.1`

## Release Checklist

### Before Tagging

1. **Ensure all PRs are merged** into `main`
2. **Verify CI passes** on the latest `main` commit
3. **Update version number** in all locations:
   - `scripts/build.sh` — both `CFBundleVersion` and `CFBundleShortVersionString` in the Info.plist template
   - `web/data/product.toml` — the whole `[stable]` block: `version`, `tag`, `status`, `released`, `releaseURL`, and the `Verified:` comment at the top. Hugo renders the JSON-LD `softwareVersion` and the hero badge from these, so nothing in `web/layouts/` needs editing.
   - `web/data/product.toml` — `[[releaseModels]]`: add the speech models new in this release, and only those. The homepage lists them as available in the stable version, so a model merged after the last tag waits for the release that ships it.
   - `README.md` — the platform table row for macOS (status and version)
   - _(No Swift change needed — Settings › About reads the version from `Info.plist` via `CalmSettingsMenu.appVersion` in `CalmWindowView.swift`.)_
   - `homebrew/Casks/vocamac.rb` — version and sha256 (if doing a manual tap update)
   - **Do NOT** create a `docs/RELEASE_NOTES_vX.Y.Z.md` file — release notes live out-of-tree (see [Release Notes (out-of-tree)](#release-notes-out-of-tree) below)
4. **Test locally**:
   ```bash
   ./scripts/build.sh release
   open VocaMac.app
   ```
5. **Verify core functionality**:
   - App appears in menu bar
   - Push-to-talk recording works
   - Transcription produces correct text
   - Text injection works at cursor
   - Settings dialog opens and all tabs function
   - Model download and switching works
   - Sound effects play on start/stop
6. **Review README** for accuracy

### Creating a Release

1. **Tag the release**:
   ```bash
   git tag -a v0.2.0 -m "VocaMac v0.2.0"
   git push origin v0.2.0
   ```

2. **GitHub Actions automatically**:
   - Imports the Developer ID certificate from repository secrets
   - Builds the release binary with Developer ID signing
   - Creates a beautiful branded DMG (`VocaMac-0.5.0-arm64.dmg`)
   - Notarizes with Apple and staples the ticket
   - Packages as ZIP (`VocaMac-0.5.0-arm64.zip`)
   - Generates SHA-256 checksums
   - Creates a **draft** GitHub Release with all artifacts

3. **Review the draft release** at https://github.com/VocaHQ/vocamac/releases
   - Edit release notes if needed
   - Verify artifacts are attached
   - **Publish** the release when ready

4. **Homebrew tap auto-updates** — The `update-homebrew-cask.yml` workflow runs automatically on release publish, updating the custom tap with the new version and SHA. If it fails, update manually (see `docs/HOMEBREW.md`).

5. **Website auto-deploys** when the release is published (via `deploy-website.yml`)

## Release Notes (out-of-tree)

**We do not commit per-version release notes to this repository.** Files like `docs/RELEASE_NOTES_v0.6.1.md` should never appear in the source tree. The single source of truth for shipped notes is the **GitHub Release page**, which is also what `UpdateChecker` surfaces inside the app.

### Why out-of-tree?

- Release notes are written for end users and rarely re-edited after publish — they don't benefit from version control.
- Per-version files accumulate over time, cluttering `docs/` and producing stale content (e.g. notes for an unreleased version sitting on `main` for weeks).
- The PR description for the version-bump PR already provides the changelog context that reviewers need.
- The GitHub Release editor renders the same Markdown and is editable post-publish for typo fixes.

### Workflow

1. **Draft** the notes in a scratch location *outside* the repo. Recommended locations:
   - `/tmp/RELEASE_NOTES_vX.Y.Z.md` — quick local scratch, wiped on reboot
   - A private Gist — survives reboots, easy to share for review
   - The GitHub Release "Draft a new release" UI — write directly in the final destination
2. **Reuse** the draft for the version-bump PR description (paste the changelog table inline) and any pre-release comms (Slack, Discord, etc.).
3. **Publish** the release with the notes:
   ```bash
   gh release create vX.Y.Z --draft --notes-file /tmp/RELEASE_NOTES_vX.Y.Z.md
   # or just paste into the GitHub UI when promoting the auto-created draft
   ```
4. **Delete** the local scratch file once the release is live:
   ```bash
   rm /tmp/RELEASE_NOTES_vX.Y.Z.md
   ```

### What goes in the version-bump PR

The version-bump PR should only touch *code* files that carry the version string (`scripts/build.sh`, `web/data/product.toml`, `README.md`). The **PR description** is where the changelog table lives — that gives reviewers the context they need without polluting the tree.

### Suggested PR-description template

```markdown
## Summary
Prepares the **vX.Y.Z** patch/minor release.

### Changes since vA.B.C
| PR | Type | Summary |
|---|---|---|
| #N | fix | … |
| #N | feat | … |

### Files updated
- `scripts/build.sh`
- `web/data/product.toml`
- `README.md`

### Release plan after merge
- Tag `vX.Y.Z`, push tag → `release.yml` builds, signs, notarizes, drafts the release
- Paste finalized notes from local scratch into the draft, publish
- Delete local scratch file

### Suggested release-notes line (Homebrew tap migration)
Homebrew: the tap moved to `vocahq/vocamac`. Existing installs keep working via
GitHub redirects; optionally `brew untap jatinkrmalik/vocamac && brew tap vocahq/vocamac`.
```

## In-App Update Integration

VocaMac includes an in-app update checker powered by GitHub Releases:

- Automatic check on launch and while the app runs (at most once every 24 hours)
- A macOS notification the first time an automatic check finds a version
- Manual check via **Settings -> About -> Check for Updates...**
- If a new version is available, VocaMac downloads the latest `arm64` DMG with progress
- Downloaded DMG integrity is verified using GitHub's SHA-256 release digest
- App opens the DMG and guides users to drag/replace in Applications

This implementation reuses existing release artifacts and does not require extra appcast or Sparkle infrastructure.

## Release Artifacts

Each release produces:

| Artifact | Description |
|----------|-------------|
| `VocaMac-X.Y.Z-arm64.dmg` | DMG disk image with drag-to-Applications installer |
| `VocaMac-X.Y.Z-arm64.zip` | ZIP archive of VocaMac.app |
| `checksums.txt` | SHA-256 checksums for verification |

The release and nightly workflows also publish a signed [SLSA build provenance](https://slsa.dev/provenance/) attestation for the DMG and ZIP. It ties each file to the workflow run and commit that built it. To check a download:

```bash
gh attestation verify VocaMac-X.Y.Z-arm64.dmg -R VocaHQ/vocamac
```

The bundled Tiny model is fetched from Hugging Face at fixed commits (`WHISPERKIT_COREML_REVISION` and `WHISPER_TINY_REVISION` in `release.yml` and `nightly.yml`). Bump both workflows together, and only after testing the new model.

## Architecture Support

Currently **Apple Silicon (arm64) only**. The build runs on `macos-15` runners which are arm64.

For universal binary support (arm64 + x86_64) in the future:
```bash
swift build -c release --arch arm64 --arch x86_64
```

## Code Signing

- **Developer ID Application** certificate — auto-detected from Keychain locally, imported from secrets in CI
- **Notarized** with Apple — no Gatekeeper warnings for users
- DMG is stapled so notarization validates offline
- Permissions persist across updates (no more manual re-grants)

## CI Workflows

### `ci.yml` - Build & Test

- **Triggers**: Pull requests to `main`, the merge queue, push to `main`, nightly
- **Pull requests**: Debug build and tests, app bundle verification, SwiftLint
- **Merge queue and nightly**: The same, plus the SPM release build, the App Store bundle and the macOS 27 tests
- **Push to `main`**: Skipped when the merge queue already passed the same commit. A PR merged past the queue gets the pull request jobs and the SPM release build; the App Store bundle and macOS 27 tests wait for the nightly run
- **Caching**: SPM dependencies cached for faster builds
- **Concurrency**: Cancels in-progress runs for the same branch

### `release.yml` - Release

- **Triggers**: Push of version tags (`v*`)
- **Steps**: Build, test, create DMG + ZIP, generate checksums, attest build provenance, create draft release
- **Output**: Draft GitHub Release with downloadable artifacts

### `appstore.yml` - Mac App Store

- **Triggers**: Push of `appstore/v*` tags, manual dispatch
- **Steps**: Build the sandboxed `APP_STORE` variant with the bundled Whisper Tiny, archive it, upload it to App Store Connect
- **Output**: A build in App Store Connect (no GitHub Release). Separate from `release.yml`; see [APP_STORE.md](APP_STORE.md)

### `deploy-website.yml` - Website

- **Triggers**: Release published, manual dispatch
- **Steps**: Deploy `web/` directory to GitHub Pages

### Security workflows

- **`dependency-review.yml`**: fails a PR that adds or bumps a Swift package to a version with a known high or critical advisory. SHA-pinned actions fall outside its version matching; Dependabot and zizmor cover them
- **`workflow-security.yml`**: runs [zizmor](https://docs.zizmor.sh) on workflow changes and reports findings to code scanning (config: `.github/zizmor.yml`)
- **`scorecard.yml`**: weekly and on every push to `main`, runs [OpenSSF Scorecard](https://scorecard.dev) and reports to code scanning
- **`.github/dependabot.yml`**: weekly update PRs for workflow actions and Swift packages, after a 7-day cooldown

Actions are pinned to full commit SHAs with the version in a trailing comment (`uses: actions/checkout@<sha> # v7.0.1`). Pin new actions the same way; Dependabot keeps both current. Workflows default to read-only tokens and grant write scopes per job.

## Manual Release (Without CI)

If you need to create a release locally:

```bash
# Build the app, create signed + notarized DMG
make dmg
# Output: dist/VocaMac-X.Y.Z-arm64.dmg

# Create ZIP from the signed .app
ditto -c -k --sequesterRsrc --keepParent VocaMac.app "dist/VocaMac-X.Y.Z-arm64.zip"

# Generate checksums
cd dist && shasum -a 256 VocaMac-*.dmg VocaMac-*.zip > checksums.txt
```

Then upload the artifacts manually to the GitHub Release page.

## Hotfix Process

For critical bugs in a released version:

1. Create a branch from the release tag: `git checkout -b fix/critical-bug v0.2.0`
2. Fix the bug, commit, push
3. Create a PR to `main`
4. After merge, tag a patch release: `v0.1.1`
5. Push the tag to trigger the release workflow
