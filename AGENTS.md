# Mac Taskbar

## Where to look

| Task | Start here |
|---|---|
| Find project knowledge | [docs/wiki/index.md](docs/wiki/index.md) |
| Update project knowledge | [docs/wiki/SCHEMA.md](docs/wiki/SCHEMA.md) |
| Build, package, make a native fixture or install | [docs/BUILDING.md](docs/BUILDING.md) |
| Plan or run tests, E2E, animation or performance checks | [docs/wiki/testing/README.md](docs/wiki/testing/README.md) |
| Use or change a private macOS API | [docs/wiki/topics/private-apis.md](docs/wiki/topics/private-apis.md) |

## Project knowledge

When a change affects what the wiki says, update those pages in the same change,
following SCHEMA. Source and tests show what the app does; if the wiki disagrees,
find out which one is wrong and record the answer.

Keep the records in `docs/raw/` and `docs/archive/` as filed. Describe each result
by what was actually run: its revision, environment, skips and limits.

## Animation

Use Core Animation first for animation work. Follow the
[animation ownership and selection principles](docs/wiki/topics/architecture.md#product-ui-and-animation-ownership),
including validation of layer effects and the evidence required for another path.

## Compatibility

Mac Taskbar has never been publicly released. Before its first public release, do not
add or retain compatibility layers: treat old formats, settings, names, flags and
interfaces as if they never existed. Replace them outright, and update their callers,
tests and current docs in the same change. Local tags, build numbers and private
installs are not public releases.

After that, add only the compatibility a named, publicly released and still-supported
version needs, and name that version beside the code.

Supported macOS versions, external integrations, input validation, first-run behavior
and current-version recovery remain real requirements. They do not justify accepting
older formats of our own.

## Build and install

Read [docs/BUILDING.md](docs/BUILDING.md) first. Use `scripts/build.sh`. For custom
SwiftPM builds and tests, source `scripts/swift-sdk-options.sh` and pass all of its
options. For standalone fixtures, use BUILDING's `swiftc` form.

Check `LC_BUILD_VERSION` in the actual main app and helper before installation, and
in the installed copies afterward: minimum macOS 14.0, SDK equal to the selected
Xcode SDK. Signature and source checks are separate and do not cover this.

Before reusing a binary or comparing measurements, verify the checkout, source and
build identity, including the installed executable when it is involved.

## Testing

Tests and fixtures verify current supported behavior through the current production
setup: its selected modes, configuration and live routes. Focus on important behavior,
meaningful regressions and realistic failures. Keep a test because it would catch a
distinct problem there; compiling, finding its symbols in source or preserving the
test count is not a reason.

Combine duplicate cases and assertions. Retire tests that only mirror the
implementation or add little, while keeping meaningful behavior covered. When behavior
changes, rewrite useful regressions for the current contract and retire superseded
cases, fixture modes and experiments. Update the
[coverage map](docs/wiki/testing/coverage.md) in the same change.

By default, test the important behavior the change affects. Expand when the change's
scope, a failure or remaining uncertainty calls for it. Shared test tools are in
`scripts/testing/`.

## Complete an update

1. Finish the implementation and the wiki pages it affects.
2. Get an independent review from a fresh-context `gpt-6-astra` subagent at `xhigh`
   effort. Give it the request, checkout and base revision, and final diff.
3. Fix actionable findings and recheck the affected logic. Request a follow-up
   review when the fixes warrant it.
4. After the review and fixes, run E2E scoped to the changed behavior.
5. Report the review, fixes and E2E separately, including anything not run.

Step 4 depends on what changed:

- **Docs only** (no product code, tests, executable helpers or build configuration):
  check navigation, links and consistency with source.
- **Executable helpers:** run the changed tool on a relevant case.
