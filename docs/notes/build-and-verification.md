# Build Identity, TCC, and Verification Limits

Non-derivable build, signing, and native-verification constraints.

## Build Metadata and Signing

- Deployment target (`minos 14.0`) and build SDK (`xcrun --sdk macosx --show-sdk-version`) are separate values. AppKit control rendering (including Liquid Glass chrome) depends on the linked SDK in `LC_BUILD_VERSION`, not merely runtime OS version or signature; plain `swift build` without shared SDK options stamps the wrong SDK and falls back to compatibility rendering.
- Rebuild and re-verify both main executable and Trash helper `LC_BUILD_VERSION` (via `scripts/build.sh` / `scripts/bundle.py`) before comparing measurements across changes.
- Daily builds default to Apple Development even with release optimization. Keep the same identity for TCC continuity. Back up state and quit cooperatively before swapping bundles.
- Set `PROPERMULTITASK_SIGN_IDENTITY` to a certificate fingerprint or full name to pin it, `Developer ID Application` for timestamped distribution, or `-` for ad-hoc tests. Both Apple signing modes need a matching Xcode profile for the app's private Data Protection Keychain group. Ad-hoc builds lack that access.

## Runtime Tests, TCC, and Observation Boundaries

- `--state-dir` isolates on-disk state paths, not `UserDefaults` suites or live desktop focus; back up daily state before launching manual test instances against the normal app bundle.
- Headless XCTest hosts never request TCC permissions on their own, and live `RuntimeTests` manipulate real AppKit windows and focus. Run `scripts/test.sh` serially (`--no-parallel`) and avoid touching the machine during live runtime verification.
- Distinguish display-link callbacks, submitted poses, encoded timestamps, and physically displayed frames: callback cadence, `cacheDisplay`, or replayed contacts do not prove displayed FPS, input-to-photon latency, or physical trackpad feel. Separate video encoding from profiling runs and keep the same live process when testing repeat-use leaks.
- Intentionally left to manual/native verification rather than XCTest: Settings visual layout, tint/contour visual styling, folder naming UX, launch latency, and physical trackpad/multi-display/IME/VoiceOver/HDR behavior.
