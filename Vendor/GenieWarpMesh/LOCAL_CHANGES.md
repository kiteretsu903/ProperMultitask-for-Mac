# GenieWarpMesh candidate

Upstream: https://github.com/usagimaru/GenieWarpMesh
Revision: 5a6f2a4460dde2c487b0ac4138aa479732ee8d90 (MIT; see LICENSE).

Local changes: runtime symbol lookup and error reporting; cancellable display-link lifecycle;
same-pose reversal for symmetric easeInOutQuart; completion captured and cleared synchronously;
global primary-screen coordinate conversion; subpixel mesh coordinates; optional reference-fitted
entry passage with fixed source UVs, a 2-by-20 travel mesh (20-by-2 horizontally),
independent bend/travel/axial tracks, and a subpixel terminal strip. Closing hides the
fully passed surface before any degenerate mesh; opening primes a valid subpixel mesh.
Display-link poses use targetTimestamp (the upcoming refresh) rather than callback arrival
time; window/display metadata and source UVs are cached per session, and the fixed mesh
buffer is updated in place. All native state is refreshed before a new window/size/display
session, while rapid reversals retain their prepared mesh. Grid resolution is established
before the initial hidden warp, including horizontal orientations.
The animation clock begins at the first delivered presentation timestamp so a blocked
main thread cannot consume the opening before its first frame. Reversals preserve the
last displayed pose, including reversals before the first callback; nonmonotonic timestamps
cannot move progress backward. Bounded per-animation diagnostics retain first-callback
delay, callback count and maximum callback gap. Missing screen/session setup reports
failure through the same fallback callback as a native warp error.
Cold opening submits the prepared backing at normal opacity before installing the collapsed
mesh in the same run-loop turn. Hiding that source during initial warp setup can cache a
blank native surface until reset; no warm-up window, extra delay or trajectory change is used.
The passage timing is an approximation measured from a user-provided native Genie recording,
not an Apple timing API.

This recreates the Genie shape with a private WindowServer mesh API. It is not Apple's
Dock animation or a public AppKit transition. The shelf falls back to its previous Core
Animation reveal when unavailable, on error, or with Reduce Motion enabled.

## Core Animation mesh playback (September 2026)

The shelf now prefers `GenieLayerEffect`: the existing `GeniePassage`, corrected
source frame, 2-by-20 mesh, 0.50-second timing and terminal passage are sampled into
Core Animation keyframes. A one-shot display link arms the prepared transaction;
there is no per-frame main-thread mesh calculation or WindowServer warp submission.
The layer mesh ABI is resolved at runtime and failures retain the original native
window-warp fallback; Reduce Motion and the separate Scale choice keep their paths.

`CAMeshTransform` is a private Core Animation facility, not a public Apple Genie
preset. Its runtime ABI was checked against the framework and the description at
https://ciechanow.ski/mesh-transforms/ . The bridge is locally implemented; the
original GenieWarpMesh MIT attribution and geometry remain in use.

Native behind-window blur cannot safely be rasterized into that mesh. The shelf
keeps it live in a sibling surface, with a CA path animation sampled from the same
mesh and timing. Prepared icons, tint, text and shadow are rasterized together for
motion, then returned to live hit testing without resizing the native window at
landing. Callback diagnostics are not presented as compositor frame counts.

## Gentle fast timing (September 2026)

Optional `GenieTimingProfile.gentleFast` maps canonical progress with
`f(t) = t + 0.2 t (1-t) (2t-1)`. At the app's 0.40-second duration its endpoint
clock speed matches standard Genie's 0.50-second duration, while the middle
clock is 1.375x standard. This is a local perceptual tuning, not an Apple preset.
The function is symmetric and strictly monotone. Mesh, live backdrop outline
and native-window fallback share it. Reversals retain canonical progress so the
pose stays continuous. Standard timing and original geometry are unchanged.

Native Liquid Glass uses the optional live-material callback on the layer backend.
Each display callback applies the foreground mesh and maps the original material
contours on the same submitted pose. The optical views remain outside the mesh;
no per-frame CATransaction.flush or material snapshot is used. The native contour
fit samples the closing edge as well as explicit lines and cubic curves, preserves
the original endpoint path, and uses the existing passage/timing profiles. Reversal
starts from the last submitted live pose. Normal material retains CA keyframes.

## Native Glass contour density (December 2026)

Live optical contour sampling now subdivides source segments by mapped screen-space curvature and travel-cell span. The existing mesh, passage, tangent-continuous fit and exact resting path are retained; closing edges use the same subdivision as explicit lines. This reduces redundant segments sent to the native material rather than changing the foreground mesh or freezing Glass. Geometry regression checks compare against the foreground mesh; optical continuity and performance require separate native observations.

The live-material callback accepts an escaping path mapper. Production persistent
SwiftUI page optics retain that mapper for the current pose and apply local
editing/reflow/scale before the nonlinear warp, using the callback's shared sample
time. This changes callback lifetime typing, not the mesh trajectory or playback
algorithm; clients clear the retained mapper when restoring the optical host.

The native material outline fitter consumes one closed contour per call. The
production badge overlay maps each stroked diagonal independently, then combines
the mapped paths; passing a compound cross to the fitter joins its contours.

## Shared live-pose geometry (December2026)

`GenieLayerEffect` prepares the live trajectory points once per pose and shares
them between the foreground/shadow mesh and every adaptive native-material
outline. Standalone contour queries and autonomous keyframe preparation retain
their existing geometry. Contour tolerances, fitting, timing, reversal and the
private mesh ABI are unchanged.
Fitted straight spans are encoded as merged line commands at floating-point
roundoff tolerance. Curved control points are retained, so this reduces native
path commands without loosening the display-pixel error bound.

Live Glass callback completion now chooses its pose from one timestamp before optical work. A slow submission can cross the deadline without submitting another full pose in that same callback; the next display opportunity submits the exact endpoint before handoff. Existing generation ownership protects callback replacement and the submitted-pose cache. Normal prepared CA keyframes and all geometry/optical contracts are unchanged. See the [terminal-submission record](../../docs/raw/2026-12-03-genie-terminal-submission.md) for reproduction, review and scoped validation.

## ProMotion cadence and mid-flight outline streamlining (December 2026)

- `GWMLayerMesh.m` and `GenieLayerEffect.swift` request an 80-120 Hz `CAFrameRateRange` (`preferred: 120`) on both the live `CADisplayLink` and prepared `CAKeyframeAnimation` tracks (`arm` and `mask`).

## Target and dead-code cleanup (December 2026)

- Removed legacy pre-macOS 14 `@available` guards and non-ARC `#if` branches in `GWMLayerMesh.m` (package requires macOS 14+ with ARC).
- Removed the unused 2-argument `nativeMaterialOutline` overload in `GenieLayerTrajectory.swift`, and cleaned redundant guards across `GenieAnimationClock.swift`, `GenieLayerEffect.swift`, and `GenieEffect.swift`.
- `GenieLayerEffect.stepLive` clamps the live clock monotonically (`max(lastTargetTimestamp, max(now, link.targetTimestamp))`) while preserving the single-pose terminal yield.
- `GenieLayerTrajectory.nativeMaterialOutline(_:at:mesh:)` retains the `pixel / 8` mid-flight flatness tolerance and exact resting contour at `progress == 0`, while avoiding heap-allocated `[CGFloat]`/`[CGPoint]` buffers during path segment subdivision. See the [120Hz optimization record](../../docs/raw/2026-12-04-genie-120hz-optimization.md).
