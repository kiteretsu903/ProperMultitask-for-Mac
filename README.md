# Mac Taskbar

A small native macOS taskbar with a button for each window. Swift + AppKit, macOS 14 or later.

The default bar is 32 points high, with a native black/white background. Window buttons remain separate until crowded; same-app windows then group, with an overflow chooser if needed. Each independent display has its own bar. Liquid Glass is the default on macOS 26+; Settings → Effect switches between Liquid Glass and standard macOS blur. Liquid Glass mode uses native glass window capsules and circular utility controls. Its default is the continuous 32-point bar; Settings → Glass layout also offers optional Floating capsules (32-point controls with 8-point surrounding clearance). macOS 27 enables Apple’s native interactive glass feedback. Standard blur retains the compact Windows-style controls. Older macOS versions use standard blur. Liquid Glass opacity is managed entirely by macOS, including the system Clear/Tinted preference on macOS 26 and the system slider on macOS 27. There is no app opacity control in Liquid Glass mode. Standard blur retains its own Tint opacity slider, defaulting to 0%. Native effect views stay at full alpha; icons and text remain fully opaque. Settings switch between current and all desktops. Hover previews use cached ScreenCaptureKit snapshots.

## Build and run locally

Requires Xcode's Swift toolchain:

```sh
bash scripts/build.sh
open 'dist/Mac Taskbar.app'
```

Grant Accessibility to **Mac Taskbar** in System Settings → Privacy & Security → Accessibility (called **Device Control and Data Access** on this macOS 27 test system). Screen Recording enables snapshot previews and corner animations. The app has a settings button at the right of every bar and a menu-bar item with a recovery action.

These are local development builds, not a public release. The build script uses an available Apple Development identity to preserve permissions across rebuilds; otherwise it falls back to ad-hoc signing, which can require reauthorization. Set `MAC_TASKBAR_SIGN_IDENTITY` to choose a specific signing identity (or `-` for ad-hoc).

## Corner hiding experiment

Click a window's button to activate it. Click the active window again to park it at a lower screen corner while animating a snapshot into its button. Click again to restore it. Only the selected window is moved; sibling windows are not hidden. The app saves recovery information before moving anything and restores parked windows on quit, display changes, and next launch. A watchdog attempts recovery if the taskbar crashes.

macOS may leave a narrow edge visible at the corner. Windows that cannot be parked safely must be restored instead. Without capture permission or a safe corner, the app uses native minimization. The yellow minimize button and Command-M retain native macOS animation. Full-screen windows do not use corner parking.

The bar overlays the bottom edge. It does not change Dock preferences or resize maximized applications automatically. Experimental Space queries use private APIs with defensive fallback. Unknown membership remains accessible instead of removing the window.

## Verification

```sh
swift test --disable-sandbox --cache-path .build/cache
mkdir -p .artifacts/e2e
open 'dist/Mac Taskbar.app' --args --e2e --state-dir "$PWD/.artifacts/e2e"
```

The native E2E mode opens a separate **Taskbar Fixture** app. It filters the taskbar to those fixture windows, supplies real mouse clicks and hover events, and compares results with frames reported independently by the fixture process. Tests begin after both permissions are available. Results and screenshot evidence are written to `.artifacts/e2e/`. Close the E2E taskbar before launching the normal app.

Recovery can also be requested using the same signed executable:

```sh
'dist/Mac Taskbar.app/Contents/MacOS/MacTaskbar' --recover --state-dir "$PWD/.artifacts/e2e"
```

See [the design and research record](docs/DESIGN.md), [verification results and limits](docs/VERIFICATION.md), and [third-party attribution](THIRD_PARTY.md). License: GPL-3.0-only.
