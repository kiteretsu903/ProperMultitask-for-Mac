# ProperMultitask

## Build, lint, and test

- Build bundle (verifies `LC_BUILD_VERSION` minos 14.0 + SDK and runs lints): `bash scripts/build.sh`
- Run structural and invariant lints: `python3 scripts/repo_lint.py`
- Run XCTests serially with shared SDK options: `bash scripts/test.sh` (optional target/suite filter args, e.g. `bash scripts/test.sh TaskbarCoreTests` or `bash scripts/test.sh RuntimeTests`)
- For custom SwiftPM builds, source `scripts/swift-sdk-options.sh` and pass `"${taskbar_sdk_options[@]}"` (plus `"${taskbar_swift_sandbox_options[@]+"${taskbar_swift_sandbox_options[@]}"}"` when `PROPERMULTITASK_SANDBOXED=1`).

During development edit only English in `en.lproj`. For public releases follow `.agents/skills/public-release/SKILL.md`, complete all 12 languages and run `bash scripts/test.sh --release`.

## Compatibility

The app is unreleased. Never add or retain compatibility layers: replace old formats, settings, names, flags, and interfaces outright and update all callers, tests, and active docs in the same change. Retain current-version recovery for invalid or corrupt payloads without accepting older formats of our own.

## Simplicity and boundaries

- Validate once at trust boundaries (disk/`UserDefaults` decoding, live AppKit/AX/WindowServer/SkyLight/ScreenCapture state, external app bundles/paths, and public `TaskbarCore` APIs); distinguish missing files (`CocoaError.fileReadNoSuchFile`) from corrupt/IO errors instead of swallowing failures with `try?`.
- Use non-optional or `unowned` references when ownership is guaranteed. Avoid duplicate `Settings` clamps/normalization, redundant `refresh()` calls, and unreachable fallbacks or errors.
- Avoid speculative seams: do not add injectable clock/pointer/service closures (e.g. `() -> TimeInterval` or `() -> NSPoint`), optional DI `init` parameters, unused default arguments, single-conformer protocols, or helpers without an active production or existing-test caller.
- No per-launch backups. Require explicit opt-in for tracing, `status.json` writes and diagnostics (`--status-file`, `--refresh-trace`).
- Scope listeners to data or interaction lifetimes.
- Prefer events and one-shot deadlines. Poll only when events cannot reliably confirm state or completion. Limit scope and duration.

## UI consistency

- Before designing or changing UI, inspect comparable surfaces and interactions in the app. Follow established patterns for visual hierarchy, layout, materials, motion, and interaction feedback.
- Prefer existing components and design values where they fit. Keep equivalent actions and states consistent across features. Allow differences justified by user needs or platform conventions.
- Visually compare changed UI with related surfaces. Check whether users can recognize controls, understand states, and predict behavior from prior experience.

## Animation, testing, and review

- Measure representative workloads before and after optimization. Verify responsiveness, correctness and missed-event recovery in real workflows.
- Use Core Animation first for animation work; validate layer effects and keep content geometry fixed during playback.
- Test each concrete user-visible failure or safety invariant once, at the lowest layer that exercises the real behavior. Use production setup. Reserve live AppKit tests for behavior that needs it. Never add test-only accessors to `Sources/`.
- Pick representative flows. Keep distinct failure modes separate and remove superseded coverage. Avoid exhaustive permutations, unrelated checks in one test, and assertions about constants, view structure, or animation internals. Verify visual styling in the app.
- For substantive product-code changes (WindowServer/Spaces/AX, persistence, Shelf gesture/motion, or multi-file refactors), implementing agents must run a fresh read-only P0-P3 diff review (skip if already reviewing): use `codex-reviewer` Track 1 (`gpt-6.3-astra`, `xhigh`, no `--prompt`/`--adversarial`) if installed; inside Codex, spawn an unforked read-only subagent (`gpt-6.3-astra`, `xhigh` when supported) without calling `codex` CLI. Auto-fix only verified P0/P1 bugs/regressions, cap at 2 rounds (re-check only after P0/P1 fixes), and report P2/P3 without looping. Note what you ran and skipped.

## Documentation discipline

Write docs in English and encode invariants, CLI usage, and recurring bug classes in `scripts/repo_lint.py`, types, `--help`, or tests instead of prose. Keep `AGENTS.md` and `docs/notes` within `scripts/repo_lint.py` byte budgets, reserve `docs/notes` for non-derivable OS, WindowServer, graphics, or build constraints, and update or delete affected `docs/notes` lines in the same change only when those constraints change.

## Domain notes

- [macOS, Spaces, AX, and WindowServer](docs/notes/macos-and-windowserver.md)
- [Motion, Liquid Glass, and CAMeshTransform](docs/notes/motion-and-glass.md)
- [Build identity, TCC, and verification limits](docs/notes/build-and-verification.md)
