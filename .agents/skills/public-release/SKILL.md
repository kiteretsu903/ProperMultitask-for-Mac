---
name: public-release
description: Prepare or publish a ProperMultitask release only on explicit request.
---

Use the shared macos-direct-release skill and release.toml. Keep private keys and notary credentials in the local Keychain. Run from the repository root with Python 3.11 or later.

1. Confirm the version and increment the integer build in scripts/bundle.py. Translate the remaining 11 app locales from English, including changed usage descriptions. Remove obsolete entries. Check layout in representative languages including Arabic.
2. Write docs/releases/v<version>.md as the single changelog entry for GitHub and Sparkle. Show the exact final wording and obtain approval before packaging or signing. Keep it short and user-facing.
3. Review changes since the previous release. The package command runs the full test suite with strict localization checks before building with Developer ID. It runs the smoke test and signature checks, notarizes and staples the app and DMG, and signs the update ZIP and feed. Run with create-dmg installed and Finder available.

   ```sh
   release="$HOME/.agents/skills/macos-direct-release/scripts/release_macos.py"
   python3 "$release" package
   ```

4. Verify fresh DMG installation, replacement of a running copy and a real Sparkle upgrade in a disposable macOS account. Check cancellation on failed saves and preservation of permissions, settings, App Panel layout, stickies and encrypted clipboard history using test data.
5. Only on explicit publication approval, push the release commit and annotated version tag, then publish the DMG, ZIP and both SHA-256 files to GitHub Releases. Run `python3 "$release" verify-published --assets-only` before deploying the signed dist/appcast.xml at the configured feed URL. Run `python3 "$release" verify-published` with Sparkle's sign_update available and verify both signatures. Keep repository visibility unchanged unless specifically authorized.
