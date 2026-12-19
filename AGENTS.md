# Mac Taskbar

## Build, lint, and test

- Build bundle (verifies `LC_BUILD_VERSION` minos 14.0 + SDK and runs lints): `bash scripts/build.sh`
- Run structural and invariant lints: `python3 scripts/repo_lint.py`
- Run XCTest groups: `python3 scripts/testing/catalog.py unit <group>` (discover groups via `catalog.py list`)
- For custom SwiftPM invocations, source `scripts/swift-sdk-options.sh` and pass `"${taskbar_sdk_options[@]}"` (plus `"${taskbar_swift_sandbox_options[@]+"${taskbar_swift_sandbox_options[@]}"}"` when `MTB_SANDBOXED=1`). For standalone `swiftc` fixtures, pass `-sdk "$taskbar_sdk_path" -target "$(uname -m)-apple-macosx14.0" -Xlinker -platform_version -Xlinker macos -Xlinker 14.0 -Xlinker "$taskbar_sdk_version"`.

## Compatibility

Mac Taskbar has never been publicly released. Do not add or retain compatibility layers: treat old formats, settings, names, flags, and interfaces as if they never existed. Replace them outright and update all callers, tests, and active docs in the same change. Retain current-version recovery for invalid or corrupt payloads without accepting older formats of our own.

## Simplicity and boundaries

- Validate once at trust boundaries (disk/`UserDefaults` decoding, live AppKit/AX/WindowServer/SkyLight/ScreenCapture state, external app bundles/paths, and public `TaskbarCore` APIs); distinguish missing files (`CocoaError.fileReadNoSuchFile`) from corrupt/IO errors instead of swallowing failures with `try?`.
- Avoid defensive internal theater: use non-optional or `unowned` references when ownership is guaranteed instead of `weak var x: T? = nil` plus `x?.y ?? fallback`, and do not duplicate `Settings` clamps/normalization, redundant `refresh()` calls, impossible-state fallbacks, or unreachable error cases.
- Avoid speculative seams: do not add injectable clock/pointer/service closures (for example `() -> TimeInterval` or `() -> NSPoint`), optional DI `init` parameters, unused default arguments, single-conformer protocols, or helper abstractions without an active production or existing-test caller.
- Keep normal runs free of unrequested machinery: no always-on tracing, unconditional `status.json` writes, per-launch backup files, or E2E/proof paths outside `#if TASKBAR_E2E` or explicit opt-in flags.

## Animation, testing, and review

- Use Core Animation first for animation work; validate layer effects and keep content geometry fixed during playback.
- Keep tests as lean, broad regressions through the production setup without restating constants/styling or adding test-only accessors to `Sources/`. Compiling, mirroring implementation, or preserving test count is not a reason to keep a test; retire superseded tests when behavior changes.
- For substantive product-code changes (WindowServer/Spaces/AX, persistence, Shelf gesture/motion, or multi-file refactors), run Track 1 native diff review (`codex-reviewer`, `gpt-6.3-astra`, `xhigh`, no `--prompt`/`--adversarial`). Auto-fix only verified P0/P1 bugs/regressions, cap at 2 rounds (re-check only after P0/P1 fixes), and report P2/P3 without looping. Note what you ran and skipped.

## Documentation discipline

Keep documentation in English and encode new invariants, CLI usage, and recurring bug classes in `scripts/repo_lint.py`, types, `--help`, or tests rather than prose. Keep `AGENTS.md` and `docs/notes` within their `scripts/repo_lint.py` byte budgets, reserve `docs/notes` for non-derivable OS, WindowServer, graphics, or build constraints, and update or delete affected lines in `docs/notes` in the same change only when one of those constraints changes.

## Domain notes

- [macOS, Spaces, AX, and WindowServer](docs/notes/macos-and-windowserver.md)
- [Motion, Liquid Glass, and CAMeshTransform](docs/notes/motion-and-glass.md)
- [Build identity, TCC, and verification limits](docs/notes/build-and-verification.md)
