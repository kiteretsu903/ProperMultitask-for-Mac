# macOS, Spaces, AX, and WindowServer Pitfalls

Non-derivable OS and WindowServer behaviors distilled from project investigations.

## Window Identity, Discovery, and Eligibility

- Launch Services `launchDate` caches are unreliable across PID reuse; pair PID and window ID with kernel process start time rather than app names, titles, or sizes (multiple valid windows share titles).
- Finder's desktop surface presents as `AXScrollArea` without a window ID or frame; inspect AX role before requiring a window ID/frame so Finder scans are not marked incomplete.
- Legitimate self-drawn windows can expose empty AX children, no standard buttons, or blank titles; missing AX metadata stays unknown rather than proving auxiliary status. Only positive AX attachment/auxiliary capabilities exclude.
- Probing `invalidUIElement` on cached windows of a hanging app blocks the AX queue per cached window; run closure probes only after that app's enumeration succeeded.
- `AXFullScreen` is absent from macOS 27.2 SDK public headers; treat literal string use as private and dynamic symbol presence as non-proof of cross-OS behavior.

## Concurrency and Resource Ownership

- System AX notification calls and ScreenCaptureKit captures can block indefinitely inside OS RPCs; keep notification registration off the serial AX scan queue and keep logical request timeouts/cancellations separate from physical concurrency slots (wait for slots to drain rather than reusing them early).
- Keep unknown evidence distinct from empty evidence: incomplete AX scans cannot retire windows, unknown Space membership is not a confirmed move, and stale scan generations must never overwrite newer ones.

## Spaces, Fullscreen, and Stage Manager

- On macOS 27.3, SkyLight connection events 1325/1326/1508 accompanied Mission Control transitions only after subscribing a window. One hidden panel sufficed. These signals also fire outside Mission Control and did not cover thumbnail reflow after closing a different window. Confirm via AX and recheck live geometry while open.

- Reusing a single ordinary panel across Spaces caused late/incorrect content flashes on Space arrival; keep one prepared persistent panel per ordinary Space and keep fullscreen overlays separate.
- Do not set `.canJoinAllSpaces` on `ShelfPanel`: WindowServer composites `.canJoinAllSpaces` windows onto both outgoing and incoming Spaces during a Space slide (duplicating the App Panel) and drops behind-window blur when fading mid-slide. Keep `[.fullScreenAuxiliary, .ignoresCycle]` at rest, apply `.moveToActiveSpace` in `ShelfPanel.orderFrontRegardless()` when hidden or off-Space, and restore on a subsequent main-loop turn (synchronous restoration can defeat the Space move).
- Space switches must read active Space state on a lightweight transport independent of the AX queue so slow AX scans cannot stall desktop reprojection.
- AppKit `NSWindow.isVisible` alone does not prove WindowServer on-screen Space membership.
- Native `AXFullScreen` is authoritative even without full-display geometry; live VLC can report `AXUnknown` and `AXFullScreen == false`, requiring a narrow explicit exception without misclassifying arbitrary maximized/borderless windows.
- On macOS 26+, ScreenCaptureKit one-shot screenshots fail for inactive native-fullscreen windows; use the sample-buffer branch there.
- Under Stage Manager, WindowServer compresses sidebar windows along either axis while returning valid pixel buffers; compare logical WindowServer vs AX dimensions before and after capture to detect transformed surfaces. Protected thumbnails (not full-size captures) use an independent 64 MiB cap (unaffected by disabling regular preview caching or 30 s idle clearing) and yield non-displayed items on critical memory pressure.

## Work Area, Shortcuts, and Lifecycle

- AX does not report which command caused a resize (native Fill vs manual drag); work-area correction must recognize fill/tile geometry conservatively and stay heuristic.
- Private Dock-rectangle setters (`SLSSetDockRect*`) were ignored by native Fill and Rectangle and clobbered by Dock on macOS 27; use explicit AX post-resize shortening and Rectangle preference ownership instead.
- External ownership discipline: never overwrite later external user edits to Rectangle's bottom-gap or Launchpad's symbolic hotkey. Keep enabled Rectangle config on normal quit; restore on explicit disable.
- On macOS 27.3, Dock's `AXExpose*` notifications attach cleanly but stay silent during Show Desktop; probe target-display `WindowManager` layer-18 `ShowDesktopOverlay` (covers empty desktops too) and layer-0 window bounds against `CGSGetWindowTransform` (`displaced > 0 && normal == 0`). A dedicated-thread `.cgSessionEventTap` swallows signed `DockSwipe` Scale packets (`progress < 0` inward, `> 0` outward) without disabling system Apps/Launchpad settings.
- Login startup must treat `ServiceManagement` as authority (never re-register over a user's System Settings disablement, and keep App Panel/Settings closed on login-origin launch).
- AppKit shutdown must be asynchronous (`terminateLater`) so the main run loop keeps servicing async saves, failure dialogs, and worker drains without deadlocking.
- App Store receipt detection is only an explanatory text hint; never infer which macOS permission caused a trash failure.
- On macOS 27+, AppKit hides NSMenuItem images by default unless preferredImageVisibility == .visible (set by SwiftUI .labelStyle(.titleAndIcon) on menu Labels); SwiftUI MenuBarExtra also ignores @Published properties on an @NSApplicationDelegateAdaptor delegate unless observed via @StateObject/@ObservedObject.
