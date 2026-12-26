# GenieWarpMesh local modifications

Upstream: https://github.com/usagimaru/GenieWarpMesh
Revision: `5a6f2a4460dde2c487b0ac4138aa479732ee8d90` (MIT; see `Vendor/GenieWarpMesh/LICENSE`).

Modified files:
- `Vendor/GenieWarpMesh/Sources/CGSPrivate/include/CGSPrivate.h`
- `Vendor/GenieWarpMesh/Sources/CGSPrivate/CGSPrivate.c`
- `Vendor/GenieWarpMesh/Sources/CGSPrivate/include/GWMLayerMesh.h`
- `Vendor/GenieWarpMesh/Sources/CGSPrivate/GWMLayerMesh.m`
- `Vendor/GenieWarpMesh/Sources/GenieWarpMesh/GenieEffect.swift`
- `Vendor/GenieWarpMesh/Sources/GenieWarpMesh/GenieLayerEffect.swift`
- `Vendor/GenieWarpMesh/Sources/GenieWarpMesh/GenieLayerTrajectory.swift`
- `Vendor/GenieWarpMesh/Sources/GenieWarpMesh/GeniePassage.swift`
- `Vendor/GenieWarpMesh/Sources/GenieWarpMesh/GenieAnimationClock.swift`
- `Vendor/GenieWarpMesh/Sources/GenieWarpMesh/GenieTimingProfile.swift`
- `Vendor/GenieWarpMesh/Sources/GenieWarpMesh/GenieDirection.swift`
- `Vendor/GenieWarpMesh/Sources/GenieWarpMesh/EasingType.swift`

Summary of local adaptations: runtime SkyLight and `CAMeshTransform` symbol lookup with graceful fallback, cancellable display-link lifecycle, same-pose symmetric reversal, primary-screen global coordinate conversion, reference-fitted entry passage, live-material outline support, and removal of the unused upstream debug overlay files.
