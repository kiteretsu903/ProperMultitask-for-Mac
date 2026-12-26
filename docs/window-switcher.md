# Window Switcher

## Interaction

Replace Command-Tab while enabled. A quick press returns to the previous eligible window without flashing UI. Holding Command for 100 ms after Tab shows a centered, nonactivating panel. Use WindowServer stacking order at launch, then track focused windows. Freeze order for the session. Group windows by application in recent-use order, but select the actual previous window first even when it belongs to another group. Subsequent Tab and Shift-Tab follow visual order. Command-Option-Left/Right jumps to the most recent window of the adjacent application. Command-grave cycles within the group. Arrows navigate spatially.

Only actual mouse movement changes hover selection. A stationary pointer cannot override the keyboard. Leaving the panel retains selection. Click commits immediately. Releasing the final Command key always dismisses and commits, even over a card. Escape cancels. Command-W closes the selected window and Command-Q requests normal application termination.

## Appearance and scope

Use the taskbar material and tint. Place each application on its own translucent light plate with a shared icon and name. Show titled thumbnails, preserve image aspect ratios and distinguish minimized and off-desktop windows. Give the selection a stronger translucent white fill and fine light edge, without an accent stroke or thumbnail scaling. Move the highlight within a group and crossfade between groups over 90 ms. Open from 96% scale over 140 ms. Commit immediately on release and fade out over 100 ms. Respect Reduce Motion. Never open a full-size preview.

Fit groups into about 90% of screen width and 80% of height. Keep a group together when it fits a row. Show complete rows and scroll overflow to reveal the keyboard selection. Show cached previews first and refresh asynchronously. Represent running foreground applications with no windows by their icons. Keep takeover off by default for new installations. Default to all desktops with independent Shortcuts settings for current desktop only, minimized windows and hidden apps.

## Implementation and acceptance

- [x] Connect shortcut takeover and automatic release to app lifecycle and permissions.
- [x] Integrate window inventory, recency, grouping, desktop filtering and activation.
- [x] Implement keyboard and pointer behavior, layout, materials and preview loading.
- [x] Localize Shortcuts settings.
- [x] Run regression tests, repository checks and bundle build.
- [x] Review the diff independently for defects and unnecessary complexity.
- [x] Inspect native appearance, selection, group spacing and overflow.
- [x] Check live switching, cancellation, disabled behavior and recovery.
- [x] Check switching between a desktop and a native fullscreen Space, including the current-desktop filter.
- [ ] Verify placement on a second physical display.
- [x] Back up daily state, install with the existing identity, verify and commit locally.

## Verification notes

Live checks used synthetic keyboard and pointer events with separate AppKit applications on one built-in display. They covered rapid switching, a manual focus change between presses, cancellation, spatial and group navigation, stationary and moving pointers, release over a card, clicking, minimized and hidden windows, and cooperative close and quit. The desktop test used a native fullscreen Space. The switcher was inspected in light and dark appearances, including the last row of a scrolling grid. Cold thumbnails can show the app icon until capture finishes.

The final serial test run passed 59 XCTest cases and skipped one unavailable Tahoe button glass test. All 12 script tests passed. The signed release bundle passed repository and build metadata checks.

Two read-only reviews identified these remaining P2 cases.

- The first target may be out of order after toggling takeover back on or activating an app during the first inventory scan.
- Revoking Accessibility while running does not explicitly tear down an already installed event tap.
- Finder without windows uses the generic application quit path.
- Clicking a grouped taskbar button while holding Command can open the taskbar’s separate preview. Simply moving across the taskbar no longer triggers it.
