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
