---
name: public-release
description: Prepare or publish a ProperMultitask release only on explicit request.
---

Use the shared macos-direct-release skill and release.toml. Keep private keys and notary credentials in the local Keychain. Run from the repository root with Python 3.11 or later.

1. Confirm the version and increment the integer build in scripts/bundle.py. Translate the remaining 11 app locales from English, including changed usage descriptions. Remove obsolete entries. Check layout in representative languages including Arabic.
2. Write docs/releases/v<version>.md as the single changelog entry for GitHub, Sparkle and the website. Keep it short and user-facing. In the sibling ProperMultitask-Website checkout on dev, prepend the version and release date (America/New_York) to RELEASES in build.py. Translate the date and new text in all 11 locale files. Run `python3 build.py ../mac-taskbar` against the release checkout and check all 12 changelogs. Show the exact final wording including translations and obtain approval before packaging or signing.
3. Review changes since the previous release. The package command runs the full test suite with strict localization checks before building with Developer ID. It runs the smoke test and signature checks, notarizes and staples the app and DMG, and signs the update ZIP and feed. Run with create-dmg installed and Finder available.

   ```sh
   release="$HOME/.agents/skills/macos-direct-release/scripts/release_macos.py"
   python3 "$release" package
   ```

4. Verify fresh DMG installation, replacement of a running copy and a real Sparkle upgrade in a disposable macOS account. Check cancellation on failed saves and preservation of permissions, settings, App Panel layout, stickies and encrypted clipboard history using test data.
5. Only on explicit publication approval, push the release commit and annotated version tag. Keep repository visibility unchanged unless specifically authorized. Set `tag` to the release tag including the v. Stage the fixed-name download from the final stapled DMG and generate its matching checksum.

   ```sh
   stage=$(mktemp -d) &&
     (cd dist && shasum -a 256 -c "ProperMultitask-${tag}.dmg.sha256") &&
     cp "dist/ProperMultitask-${tag}.dmg" "$stage/ProperMultitask.dmg" &&
     (cd "$stage" && shasum -a 256 ProperMultitask.dmg > ProperMultitask.dmg.sha256)
   ```

6. Attach the versioned DMG and ZIP, their SHA-256 files and both staged files to the draft GitHub Release. Check all six before publishing it as Latest. Run `python3 "$release" verify-published --assets-only` and require six assets and an OK [Latest] result. This checks the permanent redirect, anonymously downloads the DMG and checksum and compares them with the verified versioned DMG. Then deploy the signed dist/appcast.xml at the configured feed URL. Run `python3 "$release" verify-published` with Sparkle's sign_update available to repeat the asset checks and verify both signatures.
7. Publish the website changelog as part of the release. Confirm the publication date, merge the reviewed website changes into main and push dev and main. Follow the website README production instructions to build from app main and deploy to Cloudflare Pages. Verify all 12 live changelogs against the approved entries and check that all three download buttons on each homepage link to /download. Follow https://proper-multitask.com/download anonymously and compare the downloaded DMG with the staged file before reporting completion.
