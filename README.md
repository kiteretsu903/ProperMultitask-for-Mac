# Mac Taskbar

A native macOS taskbar with a button for each window, snapshot previews, and a bar on each independent display. Swift + AppKit; deployment target macOS 14+.

**Status:** local development prototype. Normal mode uses standard macOS materials and SDR artwork. On macOS 26+, an opt-in Liquid Glass switch uses Apple native glass and allows system HDR highlights; Settings retains its native design. The focused mode/preview/App Panel regression suite passed **93 tests** (3 skipped), with isolated GUI and calibrated HDR checks recorded in [verification scope](docs/VERIFICATION.md).

## Implemented

- [App Shelf](docs/LAUNCHER.md): a compact launcher before the first window capsule, with horizontal pages, folders, search and native app launching.

- Left or Center alignment for window capsules; Center is the default on each display, with a 250 ms glide as existing items relocate when windows appear or disappear.
- Shared capsule sizes and outer margins, with separately adjustable spacing between floating capsules. Standard blur and Frosted work with either choice.
- Window and app-group buttons support Fixed and Adaptive widths in both layouts (Settings → Taskbar → Item width). Fixed is the default; Adaptive fits the title, icon and indicators up to Maximum width (80–400 pt, default 164 pt). Keep item widths stable is enabled by default in Adaptive: title text updates without resizing the item. Turn it off to follow titles after a 500 ms settling delay.
- Separate window buttons until crowded, then same-app grouping and overflow.
- Current-desktop filtering by default, with an all-desktops toggle.
- Original native blur by default; optional [experimental live blur across desktops](docs/PRODUCT.md#desktop-switch-background) on macOS 27+ (private API, off by default).
- Snapshot previews with window-title capsules, flexible widths and a shared adjustable image height (120–320 pt; default 180). Hover a thumbnail for an on-demand full-size capture; minimized windows also attempt capture, falling back to a matching retained full-size image if unavailable.
- Preview images stay in memory, with a 128 MiB cache by default. Settings → Previews offers Off, 128, 256, or 512 MiB; usage, clearing and lifespan controls appear when caching is enabled. Minimized windows' valid images receive eviction priority, with their thumbnails kept before full-size images; the limit remains a hard bound. Thumbnails and full-size images share unused capacity. Closed windows and unused images under memory pressure are released. Capturing uses SkyLight on macOS 14–15, and ScreenCaptureKit on macOS 26+: the new screenshot API for ordinary windows and sample-buffer capture for native fullscreen. Failed or transparent captures preserve an existing valid fallback image.
- Compact colored Quit, Close, Minimize and New Window controls; enabled symbols appear on group hover.
- Eased opening/collapse and smooth sliding between already-open previews.
- Experimental selected-window corner parking toward the taskbar, with recovery safeguards.

![Current preview components at rest, rendered with synthetic window content](docs/assets/preview-compact-idle.png)

Production-component render using synthetic content. [Symbols revealed on hover](docs/assets/preview-compact-hover.png). This is a rendering check, not a live-window capture.

## Build and run

From the repository root, with Xcode's Swift toolchain installed:

```sh
bash scripts/build.sh
open 'dist/Mac Taskbar.app'
```

Accessibility enables window control. Screen Recording enables snapshots and corner animations. Open Settings from the taskbar gear or menu-bar item to grant permissions and change appearance.

The build script uses an available Apple Development signing identity to help preserve permissions across rebuilds, falling back to ad-hoc signing if none is available. Set `MAC_TASKBAR_SIGN_IDENTITY` to select an identity. These debug bundles are not notarized release artifacts.

## Documentation

Start with the [documentation index](docs/README.md).

| Document | Purpose |
| --- | --- |
| [Product](docs/PRODUCT.md) | Features, defaults, interactions and known limits |
| [Design decisions](docs/DESIGN.md) | Rationale, alternatives, visual and motion specifications |
| [Architecture](docs/ARCHITECTURE.md) | Code ownership, data flow and state |
| [Verification](docs/VERIFICATION.md) | Evidence, coverage gaps and reproduction commands |
| [SDR/HDR](docs/HDR.md) | Rendering requirement and measurement limits |
| [GitHub references](docs/GITHUB_REFERENCES.md) | Upstream projects and their role in the implementation/research |
| [History](docs/history/README.md) | Superseded experiments and iteration notes |

Component reuse, exact revisions and notices: [THIRD_PARTY.md](THIRD_PARTY.md). License: [GPL-3.0-only](LICENSE).

Optional **Keep maximized and tiled windows clear** in Settings corrects detected fill/zoom/snap size changes. Position-only moves can overlap the bar. It defaults off and pauses during auto-hide/fullscreen. See the [Apple/GitHub research and live maximize tests](docs/RESERVED_WORK_AREA_RESEARCH.md).

Optional **Rectangle compatibility** sets Rectangle’s bottom gap before its tiling/maximize actions. It backs up the existing gap, preserves outside edits, and matches the current bar height while enabled. Auto-hide or disabling compatibility restores the saved baseline. Gap-affecting changes save immediately. Clicking **Done** or the Settings close button offers **Restart Rectangle** or **Later** when an update is pending; **Restart Rectangle…** remains available within Settings.

**Outer margins** sets equal top, bottom, left and right gaps (0–24 pt, default 3) in both modes. **Between capsules** independently sets floating capsule spacing (0–16 pt in 1-point steps, default 5). Both are independent of bar size. Changing between-capsule spacing or switching layouts preserves capsule size and the reserved work area. Changing size or outer margins can require Rectangle’s explicit restart action.
