# Build Identity, TCC, and Verification Limits

Non-derivable build, signing, and native-verification constraints.

## Build Metadata and Signing

- Deployment target (`minos 14.0`) and build SDK (`xcrun --sdk macosx --show-sdk-version`) are separate values. AppKit control rendering (including Liquid Glass chrome) depends on the linked SDK in `LC_BUILD_VERSION`, not merely runtime OS version or signature; plain `swift build` without shared SDK options stamps the wrong SDK and falls back to compatibility rendering.
- Rebuild and re-verify both main executable and Trash helper `LC_BUILD_VERSION` before comparing measurements across changes.
- Retain the installed Apple Development signing identity across daily reinstalls so macOS Accessibility and Screen Recording permissions survive updates; back up daily user state before replacing the running app, and quit it cooperatively before swapping bundles.

## Proof Modes, TCC, and Observation Boundaries

- Custom state-directory isolation flags isolate file paths, not UserDefaults suites or live desktop focus; never run two interactive E2E hosts concurrently against the same defaults suite, and snapshot daily state before running GUI proofs.
- Separate proof bundles carry separate bundle IDs and therefore need their own Accessibility / UI Automation permissions; headless harnesses never request TCC permissions on their own, and UI Automation prompts require operator authentication on an unlocked Mac.
- XCUITest cannot reliably screenshot accessory panels on secondary displays, and live runtime test suites move real AppKit windows across Spaces — run GUI proofs serially and avoid touching the machine while they run.
- Distinguish display-link callbacks, submitted poses, encoded timestamps, and physically displayed frames: callback cadence, `cacheDisplay`, or replayed contacts do not prove displayed FPS, input-to-photon latency, or physical trackpad feel. Separate video encoding from profiling runs and keep the same live process when testing repeat-use leaks.
- Intentionally left to manual/native verification rather than XCTest: Settings visual layout, tint/contour visual styling, folder naming UX, launch latency, and physical trackpad/multi-display/IME/VoiceOver/HDR behavior.
