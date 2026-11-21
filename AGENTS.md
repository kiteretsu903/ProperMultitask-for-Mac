# Mac Taskbar project notes

## Build and installation reference

Read [docs/BUILDING.md](docs/BUILDING.md) before building, packaging, creating a
native fixture, or installing an update. Use `scripts/build.sh`, or source
`scripts/swift-sdk-options.sh` and pass its complete options for custom SwiftPM
builds and tests. Standalone `swiftc` fixtures need the documented equivalent
`-sdk`, explicit `-target` and linker platform-version options; do not pass the
SwiftPM array directly to `swiftc`. Verify the candidate's actual main/helper
`LC_BUILD_VERSION` before installation and check the installed copies again after
replacement:
the minimum is macOS 14.0 and the SDK must match the selected Xcode SDK. A valid
signature or matching source revision does not replace this check; an incorrect
SDK marker can silently select legacy AppKit controls and break Liquid Glass.

## Update review and validation order

For every completed update in this project:

1. Finish the implementation, then spin up an independent review subagent using
   `gpt-6.2-astra` with `xhigh` reasoning effort (GPT-6.2 Astra Extra High). Give it
   the requested behavior, relevant checkout/base revision and final diff to
   review. Use a fresh context rather than inheriting the implementation discussion.
2. Review its findings and fix actionable issues before proceeding. Recheck
   affected logic after fixes; request a follow-up review when the changes warrant it.
3. Run the relevant E2E validation after the review and fixes. Choose coverage
   from the update's behavior and the testing references below.

Development builds and focused unit checks may run during implementation; they
do not replace the independent review or the subsequent E2E. Report the review,
fixes and E2E outcomes separately.

## Testing references

When planning or implementing E2E, fixture, animation, or performance validation, consult the installed `$mac-taskbar-tests` skill when available. On this machine its entrypoint is `/Users/developer/.codex/skills/mac-taskbar-tests/SKILL.md`.

The skill is a reference toolbox, not a required full test pipeline. Reuse relevant methods; adapt or create ad hoc tests for new behavior. Choose scope from the current request and do not run every catalog case automatically. The skill's current field guide and animation laboratory cover native drag fixtures, magnified frame inspection, SDR validation, and repeated-cycle investigation.

If the local skill is unavailable, start from current `scripts/*/README.md`, `Tests/TaskbarCoreTests`, and `Tests/ShelfRuntimeTests`. Historical artifacts and archived recipes may need adaptation. Verify the authoritative checkout/branch, source and installed executable before reusing a build or comparing measurements; a detached worktree can contain older source.
