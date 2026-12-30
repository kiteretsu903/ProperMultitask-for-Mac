# Window Switcher

## Interaction

Replace Command-Tab by default while enabled, or use Option-Tab (Alt Tab) or a custom shortcut with held Command, Option, Control, or a combination plus a main key (leaving native Command-Tab and Shift-Command-Tab untouched when another shortcut is chosen). A quick press returns to the previous eligible window without flashing UI. Holding the shortcut's modifier(s) after the trigger key reveals a centered, nonactivating panel after 180 ms by default. Pressing the trigger key again, an arrow, or a group command reveals the new selection immediately. Releasing any held modifier before the deadline commits without showing the panel. Use WindowServer stacking order at launch, then track focused windows. Freeze order for the session. Keep windows within each application in recent-use order. On the first forward press, select the most recently used eligible window other than the current one, even across rows. Select a windowless app only if no other window is eligible. Subsequent trigger presses and Shift-reversed presses follow visual order. Adding the group modifier to Left/Right (Command-Option-Left/Right for either preset) jumps to the most recent window of the adjacent application. Held modifier(s) plus grave (and Shift-grave) cycles within the group. Held modifier(s) plus arrows navigate spatially.

Only actual mouse movement changes hover selection. A stationary pointer cannot override the keyboard. Leaving the panel retains selection. Click commits immediately. Releasing the held modifier(s) always dismisses and commits, even over a card. Escape cancels. Held modifier(s) plus W closes the selected window and held modifier(s) plus Q requests normal application termination. For Finder, Q closes Finder browser windows that Accessibility reports or ProperMultitask has already tracked across Spaces, including hidden and minimized windows. It leaves Finder running and does nothing on a windowless Finder entry.

## Appearance and scope

Use a single Regular Liquid Glass backdrop with the taskbar's configured tint. Place top-leading headers directly on it. Clip each preview to the card contour inset by 6 pt and give only the image a light shadow. Use a translucent white selection with a 2 pt native glass rim (Clear in light appearance, Regular in dark). Keep status capsules flat and dark. Normal mode retains flat cards and selection. Use 13 pt medium window titles, semibold for the selection. Keep the other titles secondary and the previews at their original saturation.

Use a 16 pt outer margin and 2 pt between columns, 8 pt between window rows and 12 pt before and between footer rows. Align each 20 pt icon and title to the leading edge of a 34 pt header. Derive the card contour from the icon with 7 pt padding. Extend it by 5 pt for the selection. Match the windowless app control to its icon with a 6 pt offset on the leading, top and bottom edges. Keep the selection free of accent outlines. Slide and resize only the selection plate within a group and crossfade between groups over 90 ms. Keep thumbnails and titles fixed. Open from 96% scale over 140 ms. Commit immediately on release and fade out over 100 ms. Respect Reduce Motion. Never open a full-size preview.

Arrange windows at a common preview height with widths derived from their real aspect ratios. Fit extreme shapes without stretching or cropping. Retain minimized, hidden and other-desktop indicators. Give each status its own capsule along the bottom of a preview. Center the text within each capsule and center each row independently. Wrap whole capsules in reading order. Use 11 pt text, dropping to 10 pt only if a single status is too wide. Truncate long window titles at the end and show the full title on hover. Limit the panel to 90% of the available screen width and 92% of its height. Place each window in the remaining space if it fits, even when the next window of that application will wrap. Expand vertically at the preferred preview height before reducing it by up to 20 pt to show additional windows in complete rows. On short screens cap the height to fit a single row. Scroll overflow to reveal the keyboard selection.

Show cached images immediately, including the last verified Stage Manager thumbnail when the regular cache is empty. While waiting for a first image, leave the inside of the placeholder blank. Use a neutral mist gray at 18% opacity in light mode and graphite at 24% in dark mode. Keep the header visible throughout. Fade in the image in place, prioritizing the selection. If capture finishes without a usable image, center the localized “No Preview” message in 11 pt regular secondary text inside the placeholder. When status capsules are present, center the message between the title bar and the top row of capsules. A failed refresh must leave a usable image visible.

Only an entirely unavailable application uses the compact text grid (C). Center the icon and title in each of two columns, reading left to right and then down. A single window uses one cell. Place status text below the title and separate status labels with whitespace. Highlight only the selected cell. Omit outlines and empty targets. Center each row of groups without stretching the grid into spare space. Decide the presentation before splitting a group into rows. Failures discovered while open affect the group layout on the next invocation, with recovery on successful capture. Keep geometry fixed throughout each session. Represent each running application without windows as a centered 32 pt capsule in the final row, with a 20 pt icon and 13 pt name. Wrap capsules when needed. Leave no empty footer when every application has windows.

## Integrated window cards and application capsules

Keep each application's windows consecutive across row breaks. Wrap at the next window that would exceed the available width and center each row. The first segment of an unavailable group may share the previous row when it fits. Each windowless process is a separate group, even if another process with the same bundle identifier owns windows. The footer scrolls with the document. It shares selection, hit testing and spatial navigation with window cards.

- [x] Check recent-window selection, forward and reverse traversal, group cycling, arrow keys and footer wrapping.
- [x] Check an all-capsule session, a mixed text grid and footer, a split group, and fifty applications.
- [x] Compare a native panel using the video’s eleven window previews and one windowless app in both appearances. Check pointer targeting for every item.
- [x] Check early dismissal, delayed presentation, immediate navigation and zero delay in an isolated command handler.
- [x] Check transparent cards and the selected glass rim, top-leading headers, inset previews and selection in both appearances, Normal mode and the settings illustration.

## Shared preview cache

When both the switcher and preview caching are enabled, keep small in-memory snapshots across the 30-second idle purge. Allow 24 MiB inside the existing 128 MiB budget. Keep the long side at most 480 pixels for eight recent windows and 320 pixels otherwise. The taskbar and switcher use the same first frames. The taskbar can still upgrade to the configured thumbnail quality. Full-size previews remain on demand. Stage Manager keeps its separate verified-image policy.

Prepare ordinary windows serially in the background on enable and after opening, resizing or losing focus. Preserve the last good snapshot while minimized or hidden. Drop closed windows and stop preparing when disabled. Avoid periodic enumeration or capture.

On a memory warning, pause preparation and release unused high-resolution images while retaining compact first frames. Critical pressure also drops the first frames. When pressure returns to normal, on wake, or on unlock, queue only missing eligible first frames from the current inventory. Skip hidden and minimized windows until restored. Keep the existing Stage Manager protections.

During the show delay, prioritize missing previews for the opening viewport, starting with the selected window. On release, cancellation or presentation, remove queued delay-only work. A submitted capture can finish and supply the visible panel. Once a visible card joins the capture, memory warnings must leave its result available to that card. Display available images immediately, fill only visible misses and refresh the selected image at the configured quality after a 150 ms dwell. Crossfade updates over 120 ms. The first frame may show earlier window content.

### Cache verification

- [x] Verify warning retention, critical eviction, recovery, repeated recovery events, disabled caching, closed windows and deferred windows.
- [x] Check first-screen priority, selection-first capture, cancellation and reuse of an in-flight capture.

- [x] Checked the budget with 50 and 100 simulated windows, retirement during a blocked capture, memory pressure and disabling the cache.
- [x] Opened a 170 pt panel with 50 same-process AppKit windows after 31 seconds idle. The final run retained all 50 snapshots (14.65 MiB of image data), with no captures at 80 ms and one selected refresh after dwell. An earlier run prepared only 48, all of which survived idle clearing.
- [x] Reproduced and checked three capture races. A selected tile upgrades after joining a running prewarm. A queued prewarm yields to foreground demand for the same window. A focus change during capture schedules a fresh first frame after the old capture completes.
- [x] Check three full-size rows in a 1440 x 900 work area and reduced rows with scrolling on shorter displays.
- [x] A failed background capture affects the next session’s layout only if a visible request joined it. A later success restores the preview.
- [ ] Verify with multiple applications across Spaces and Stage Manager.

## Window Switcher settings

Under Modules, give Window Switcher its own page with its shared shortcut selector (⌘Tab default, ⌥Tab, or Custom, also editable on the Shortcuts page), a live size illustration, scope filters and dynamic expandable keyboard help. Window Switcher is an independent default-on module and works alone without taskbars via shared window inventory, activation and snapshots. Include all desktops, minimized windows and hidden applications by default. The show delay slider spans 0 to 400 ms and resets to 180 ms. Zero means immediate display. The preview size slider spans 140 to 300 pt, with a default mark and reset at 170 pt. It does not resize taskbar hover previews. Resetting keyboard shortcuts resets the Window Switcher shortcut to ⌘Tab while preserving switcher scope preferences.

## Earlier floating selection checklist (C)

- [x] Check the independent settings page, live size changes, persistence and shortcut reset isolation.
- [x] Verify the default, both ends of the range, scrolling, and short screens.
- [x] Inspect light and dark glass, status labels, Normal mode, rapid retargeting and preview fades.
- [x] Run the full serial suite, repository checks, signed build and independent review.

### Floating selection verification

Inspected the production settings window and switcher in English and Simplified Chinese on a single 1440 x 932 display. Changed the slider from 220 to 174 pt and reset it to 220 pt in both languages. Checked the illustration at 140, 220 and 300 pt. Inspected Normal and Liquid Glass panels, a six-window layout at 220 pt, narrow tiles with wrapped status labels, a simulated 640 x 360 work area and scrolling through 33 unavailable windows. The highlight and its glass matched the final card after six selection changes spaced 24 ms apart.

The live capture service returned eight of eight local AppKit windows. In a separate controlled release of eight sample images, the Chinese light and dark captures showed a staggered reveal without layout movement. All eight images were opaque by the 424 ms and 402 ms samples, respectively, measured from image release. Reopening showed all eight cached previews immediately. This pass did not repeat global keyboard interception or physical Spaces and multi-monitor checks.

The serial suite passed 66 tests and skipped one Tahoe-only glass test. All 12 script tests, repository lint, both localization checks, the release build and strict signature verification passed. The read-only review found no P0 through P2 issues. Two P3 limitations remain. The queued-capture regression depends on enough visible screen area for five windows and may fail at 1280 x 720. During a transition between extremely different widths the selection plate's corners may stretch briefly. The rapid navigation check verified final alignment, not the intermediate corner shape.

## Refined switcher checklist (A)

- [x] Inspect native light and dark glass, Normal appearance, nested corners, group spacing and title contrast.
- [x] Verify blank loading placeholders, localized unavailability, cached refresh failure and recovery without moving the title or obscuring status.
- [x] Check separate status capsules in one, two and three centered rows, including a tile without an image.
- [x] Move selection within and between groups, including mixed availability and a text-only grid. Verify stable titles, hover targets and overflow.
- [x] Check live capture and cached reopening. Inspect cold preview frames in both appearances for a staggered fade with stable geometry and test cancellation.
- [x] Run serial XCTest, script tests, lint, signed build and an independent diff review.

### Refined switcher verification

Inspected the native panel on one 1440 x 932 display in English and Simplified Chinese. Checked groups of 4, 8 and 16 windows, including a missing preview with three status capsules. Checked one, two and three rows. Each row and each label was centered within 0.5 pt. At the minimum 92 x 90 pt size, all three English and Chinese labels fit separately and cleared the missing-preview message. Reducing the common preview height by one step kept the 16-window example on two rows. Checked scrolling through 33 text targets and switching between rows in a simulated 640 x 360 work area.

Production capture returned all eight local AppKit windows. Separately, released eight sample images together after the placeholders appeared. The selected tile was over 99% opaque at the 219 ms light sample and the 221 ms dark sample. All eight were fully opaque by the 367 ms and 362 ms samples respectively. These are sampled animation times after release, excluding capture latency. The missing sibling alone displayed the localized message. The next warm open showed all eight cached images immediately.

The final serial run with the same compiled binaries passed 65 XCTest cases and skipped one Tahoe-only button glass test. App Panel drag, search, category and reduced-motion tests failed intermittently in earlier runs and passed both in the standalone runtime suite and in the final full run. All 12 script tests passed. Repository lint, release signing and both localization checks passed. Independent reviews found two P3 test limitations. The capture queue test assumes all five tiles are visible on the host display, which may fail at 800 x 480. The permanent capsule regression checks row positions and overlap. Minimum-size rendering and text centering were checked separately in the native panel. Global shortcut and Spaces checks remain from the original implementation.

## Compact text grid checklist

- [x] Match the seven-window mock in light and dark Liquid Glass. Check standard material and long titles with status text.
- [x] Verify row-major Tab order, spatial arrows, the unpaired last cell and pointer hit testing.
- [x] Check single windows, mixed availability, recovery, overflow and the short-screen case.
- [x] Run serial XCTest, script tests, lint, signed build and independent review.

On one display, the native panel with sample previews showed all three Chinese status labels below an end-truncated title. The title retained its full tooltip. A later Normal appearance check showed that the third status may truncate in the compact grid. The complete status line is available on hover. The empty eighth position ignored clicks, and scrolling reached all 33 windows in the overflow case.

## Adaptive preview checklist

- [x] Fit landscape, portrait and very wide windows and preserve order on overflow.
- [x] Use concentric corners, lighter plates and equal icon insets.
- [x] Keep mixed groups tiled and use selectable text grids for wholly unavailable groups.
- [x] Verify cold fades, warm cache hits, failure recovery and dismissal during loading.
- [x] Check native appearance in light and dark modes and review animation frames.
- [x] Run the serial suite, script tests, lint, signed build and independent review.

### Adaptive preview verification

The production capture service returned previews for all eight local AppKit test windows. A separate test released eight sample images together to inspect the native panel under a burst of completions. The selected preview finished fading by the 227 ms sample and the last by 359 ms. The panel kept its frames and title positions throughout. These times measure the reveal after image delivery, excluding screen capture latency.

Checked light and dark Liquid Glass, standard material, a missing sibling, selection without previews and hit testing for every target. After the follow-up fixes, the serial run passed 64 XCTest cases and skipped one unavailable Tahoe button glass test. All 12 script tests passed. This pass exercised the panel on one display. Global keyboard and Spaces checks below refer to the original implementation.

### Adaptive preview follow-up

- [x] Verify that seven unavailable windows share one header across two columns. Check directional navigation between columns and overflow with 33 windows.
- [x] In a native panel sized for a 640 × 360 work area, switch repeatedly between two compact groups and a taller tile and verify that the selected plate is fully visible.
- [x] With simulated Stage Manager geometry and regular caching disabled, verify that the panel shows the protected thumbnail before the refresh starts.

## Original implementation and acceptance (6c1ac92)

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

## Original verification notes

Live checks used synthetic keyboard and pointer events with separate AppKit applications on one built-in display. They covered rapid switching, a manual focus change between presses, cancellation, spatial and group navigation, stationary and moving pointers, release over a card, clicking, minimized and hidden windows, and cooperative close and quit. The desktop test used a native fullscreen Space. The switcher was inspected in light and dark appearances, including the last row of a scrolling grid.

The final serial test run passed 59 XCTest cases and skipped one unavailable Tahoe button glass test. All 12 script tests passed. The signed release bundle passed repository and build metadata checks.

Two read-only reviews identified these remaining P2 cases.

- The first target may be out of order after toggling takeover back on or activating an app during the first inventory scan.
- Revoking Accessibility while running does not explicitly tear down an already installed event tap.
- Clicking a grouped taskbar button while holding Command can open the taskbar’s separate preview. Simply moving across the taskbar no longer triggers it.
