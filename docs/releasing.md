<!-- Copyright 2026, GenieTerm. Apache-2.0. -->

# Releasing GenieTerm

GenieTerm 2 releases are built, tested, packaged, and published for Apple silicon macOS (`arm64`, macOS 13+) by GitHub Actions (`.github/workflows/release.yml`). `package.json` holds the single source of truth for the version via `version.cjs`.

## Release Artifacts

Every release publishes:
- `GenieTerm-darwin-arm64-X.Y.Z.dmg` — compressed macOS disk image with `GenieTerm.app` and an `/Applications` symlink.
- `GenieTerm-darwin-arm64-X.Y.Z.zip` — archive verified by GenieTerm's in-app **Check for Updates…** flow.
- `SHA256SUMS.txt` — SHA-256 digests for both artifacts.

The app bundle and helpers are ad-hoc signed (`codesign --force --sign -`) without Apple notarization.

## Release Steps

1. Write `docs/releases/vX.Y.Z.md` with a concise summary and a `## Highlights` bulleted section (bundled into `ReleaseNotes.md` and shown in-app via **Help → What's New** after an upgrade).
2. Bump the version in `package.json` (`npm version X.Y.Z --no-git-tag-version`) and increment `CFBundleVersion` in `native/macos/Info.plist`.
3. Run `task check` and `task package` locally on Apple silicon to verify Go tests, Rust tests, Swift workspace/SSH tests, `.dmg` and `.zip` integrity, and launch smoke.
4. Push to `main` and wait for `.github/workflows/ci.yml` to pass on that exact commit.
5. Publish via workflow dispatch or an annotated tag:

```sh
gh workflow run release.yml --ref main -f publish=true -f tag=vX.Y.Z
```

6. Prepare the versioned download links in `site/index.html` and run `npm run site:verify`. The Pages workflow keeps the current site live until GitHub lists the matching DMG in the latest public stable release. After publication, dispatch `gh workflow run site.yml --ref main`.
7. Verify the deployed homepage and its DMG link. Run `native/target/window-test --published-update <older-version> X.Y.Z <temporary-directory>` to exercise the native client against the public update feed and ZIP. Compare the published files with `SHA256SUMS.txt`.
