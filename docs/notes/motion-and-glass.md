# Motion, Liquid Glass, and CAMeshTransform Pitfalls

Non-derivable Core Animation, Liquid Glass, and `CAMeshTransform` behaviors.

## Animation Ownership and Layer Effects

- Prefer owned Core Animation tracks over main-thread per-frame drivers; before adopting a main-thread driver, verify hosted SwiftUI content, live materials, clipping, and supported macOS versions.
- Do not attach live `CIGaussianBlur` layer filters across large scrollable AppKit/SwiftUI roots; they re-blur every frame during drags. Pre-bake only the visible viewport into an offscreen overlay and animate CA `opacity`.
- `cacheDisplay` omits composed blur effects; always inspect a live native window when validating blur or material changes.
- Keep `shouldRasterize` disabled whenever a layer hosts live behind-window Glass blur or active local page motion.
- Never call `CATransaction.flush()` during rapid preview retargeting; it causes visible intermediate layout artifacts.
- Keep content geometry fixed during playback; move/scale owned containers instead of relayouting hosted SwiftUI trees frame-by-frame.

## Liquid Glass and Calibrated Plates

- On macOS 26 and 27, behind-window glass samples the filled interior of a sibling layer's `shadowPath`. Mask the shadow to the exterior of the moving plate to avoid darkening the backdrop.
- Native macOS Liquid Glass produces system-managed HDR highlights, whereas Normal mode (`0%` overlay opacity still keeps material blur) renders SDR; keep Settings window appearance independent of taskbar/App Panel appearance.
- macOS 27.2 exposes no public pure-CA resize animation on `NSGlassEffectView` or SwiftUI `.glassEffect`, and empty-window `CADisplayLink` probes showed ~6–7 ms main-thread wakeup jitter. Interior animated surfaces therefore use calibrated SDR plates and cached 9-slice `CGImage` layers on pure WindowServer CA instead of live `NSGlassEffectView` or `CADisplayLink`.
- Visually transparent body or glyph holes inside a Liquid Glass backing lose WindowServer hit-testing unless the foreground CA layer keeps a minimum `1/255` alpha without filling the shadow envelope.
- SwiftUI `NSHostingView.visibleRect` can exceed child input view bounds; intersect input bounds with visible viewport for hit testing so title-area clicks do not trigger card image activation.
- On macOS 26.6.2, a Preview hosting view spanning the mouse-transparent shadow can miss SwiftUI hover entry when the pointer moves up from the taskbar. Keep the shadow on the backing host and the interactive host inside the plate.
- Tahoe can render light glass over a bright thumbnail even in Dark appearance. Apply the glass effect to the Quit label itself so SwiftUI adapts its foreground to the material.
- On macOS 26, small Regular plates can switch between light and dark independently of an explicit appearance. Taskbar labels live in a separate host, so disable backdrop-driven appearance changes on the button glass while retaining the selected or inherited appearance.
- Fresh Liquid Glass openings need key focus before the first visible pose (before search field focus at settlement) for proper Glass appearance handoff.
- Normal-mode AppKit backing masks require converting into the surface view's local Y-up coordinates.

## Genie, `CAMeshTransform`, and Gestures

- `CAMeshTransform` ABI follows Ciechanowski's mesh-transforms model; passage timing is fitted to native Genie recordings rather than an Apple timing API.
- Cold opening with `CAMeshTransform` must submit the prepared backing at normal opacity before installing the collapsed mesh in the same run-loop turn; hiding the source during initial setup caches a blank native surface until reset.
- Behind-window Glass blur cannot safely rasterize into a warped mesh; keep live Glass on a sibling surface, and note the native outline fitter assumes a single closed contour per call.
- Glass Genie drives outer-plate contours via main-thread `CADisplayLink` (unlike autonomous Normal CA keyframes): a slow penultimate callback must yield before submitting the terminal endpoint to avoid dropping the settlement frame.
- Separate wall-clock gesture recognition/freshness from canonical presentation travel so changing animation speed never alters gesture recognition. Keep pinch capture on a dedicated thread with signed-progress ownership and post-close outward cooldown; never let system trackpad momentum drive owned page animations.
- Delay cross-Space app launches until departure hides the panel so macOS Space switching does not clip the closing panel.
