# Mac Taskbar project notes

## Testing references

When planning or implementing E2E, fixture, animation, or performance validation, consult the installed `$mac-taskbar-tests` skill when available. On this machine its entrypoint is `/Users/developer/.codex/skills/mac-taskbar-tests/SKILL.md`.

The skill is a reference toolbox, not a required full test pipeline. Reuse relevant methods; adapt or create ad hoc tests for new behavior. Choose scope from the current request and do not run every catalog case automatically. The skill's current field guide and animation laboratory cover native drag fixtures, magnified frame inspection, SDR validation, and repeated-cycle investigation.

If the local skill is unavailable, start from current `scripts/*/README.md`, `Tests/TaskbarCoreTests`, and `Tests/ShelfRuntimeTests`. Historical artifacts and archived recipes may need adaptation. Verify the authoritative checkout/branch, source and installed executable before reusing a build or comparing measurements; a detached worktree can contain older source.
