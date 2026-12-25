import CoreGraphics
import Foundation

public enum WindowGestureSnapMode: String, Codable, CaseIterable, Sendable {
    case automatic
    case macOS
    case rectangle

    public var title: String {
        switch self {
        case .automatic: return L10n.tr("Automatic")
        case .macOS: return L10n.tr("macOS Window Tiling")
        case .rectangle: return L10n.tr("Rectangle")
        }
    }

    public static func availableModes(supportsMacOSTiling: Bool) -> [Self] {
        supportsMacOSTiling ? [.automatic, .macOS, .rectangle] : [.automatic, .rectangle]
    }
}

public enum WindowSnapResolvedEngine: Equatable, Sendable {
    case rectangle
    case macOS
    case unavailable(String)

    public static func resolve(
        mode: WindowGestureSnapMode,
        rectangleInstalled: Bool,
        rectangleRunning: Bool,
        supportsMacOSTiling: Bool
    ) -> Self {
        switch mode {
        case .automatic:
            if rectangleRunning { return .rectangle }
            if supportsMacOSTiling { return .macOS }
            return .unavailable(rectangleInstalled
                ? L10n.tr("Rectangle is not running. Open Rectangle or upgrade to macOS 15 or later.")
                : L10n.tr("Requires macOS 15 Window Tiling or Rectangle."))
        case .macOS:
            if supportsMacOSTiling { return .macOS }
            return .unavailable(L10n.tr("macOS Window Tiling requires macOS 15 or later."))
        case .rectangle:
            if rectangleRunning { return .rectangle }
            return .unavailable(rectangleInstalled
                ? L10n.tr("Rectangle is not running.")
                : L10n.tr("Rectangle is not installed."))
        }
    }
}

public enum WindowGestureDirection: String, Codable, CaseIterable, Sendable {
    case up, down, left, right

    public var title: String {
        switch self {
        case .up: return L10n.tr("Swipe up")
        case .down: return L10n.tr("Swipe down")
        case .left: return L10n.tr("Swipe left")
        case .right: return L10n.tr("Swipe right")
        }
    }

    public var symbol: String { "arrow.\(rawValue)" }
}

public enum WindowGestureSensitivity: String, Codable, CaseIterable, Sendable {
    case low, medium, high

    public var title: String {
        switch self {
        case .low: return L10n.tr("Low")
        case .medium: return L10n.tr("Medium")
        case .high: return L10n.tr("High")
        }
    }

    public var thresholds: WindowSwipeThresholds {
        switch self {
        case .low: return WindowSwipeThresholds(distance: 0.225, velocity: 1.95)
        case .medium: return WindowSwipeThresholds(distance: 0.15, velocity: 1.30)
        case .high: return WindowSwipeThresholds(distance: 0.098, velocity: 0.85)
        }
    }
}

public struct WindowSwipeThresholds: Equatable, Sendable {
    public var distance: Double
    public var velocity: Double
    public var axisRatio: Double
    public var cooldownMs: Double

    public init(distance: Double = 0.15, velocity: Double = 1.30, axisRatio: Double = 1.5, cooldownMs: Double = 300.0) {
        self.distance = distance
        self.velocity = velocity
        self.axisRatio = axisRatio
        self.cooldownMs = cooldownMs
    }
}

public enum WindowGestureActionCategory: String, CaseIterable, Sendable {
    case halves, thirds, fourths, sixths, eighths, ninths, twelfths, sixteenths, size, display, move, other

    public var title: String {
        switch self {
        case .halves: return L10n.tr("Sides")
        case .thirds: return L10n.tr("Thirds")
        case .fourths: return L10n.tr("Fourths")
        case .sixths: return L10n.tr("Sixths")
        case .eighths: return L10n.tr("Eighths")
        case .ninths: return L10n.tr("Ninths")
        case .twelfths: return L10n.tr("Twelfths")
        case .sixteenths: return L10n.tr("Sixteenths")
        case .size: return L10n.tr("Size")
        case .display: return L10n.tr("Display")
        case .move: return L10n.tr("Move to Edge")
        case .other: return L10n.tr("Other")
        }
    }
}

public enum WindowGestureAction: String, Codable, CaseIterable, Sendable {
    case none
    // 14 universal actions (supported on both macOS 15+ native tiling and Rectangle)
    case maximize
    case minimize
    case leftHalf
    case rightHalf
    case topHalf
    case bottomHalf
    case restore
    case center
    case topLeft
    case topRight
    case bottomLeft
    case bottomRight
    case nextDisplay
    case previousDisplay

    // Rectangle-only single-window actions
    case centerHalf
    case firstThird
    case centerThird
    case lastThird
    case firstTwoThirds
    case centerTwoThirds
    case lastTwoThirds
    case topVerticalThird
    case middleVerticalThird
    case bottomVerticalThird
    case topVerticalTwoThirds
    case bottomVerticalTwoThirds
    case topLeftThird
    case topRightThird
    case bottomLeftThird
    case bottomRightThird

    case firstFourth
    case secondFourth
    case thirdFourth
    case lastFourth
    case firstThreeFourths
    case centerThreeFourths
    case lastThreeFourths

    case topLeftSixth
    case topCenterSixth
    case topRightSixth
    case bottomLeftSixth
    case bottomCenterSixth
    case bottomRightSixth
    case firstVerticalSixth
    case secondVerticalSixth
    case thirdVerticalSixth
    case fourthVerticalSixth
    case fifthVerticalSixth
    case lastVerticalSixth

    case topLeftEighth
    case topCenterLeftEighth
    case topCenterRightEighth
    case topRightEighth
    case bottomLeftEighth
    case bottomCenterLeftEighth
    case bottomCenterRightEighth
    case bottomRightEighth
    case firstVerticalEighth
    case secondVerticalEighth
    case thirdVerticalEighth
    case fourthVerticalEighth
    case fifthVerticalEighth
    case sixthVerticalEighth
    case seventhVerticalEighth
    case lastVerticalEighth

    case topLeftNinth
    case topCenterNinth
    case topRightNinth
    case middleLeftNinth
    case middleCenterNinth
    case middleRightNinth
    case bottomLeftNinth
    case bottomCenterNinth
    case bottomRightNinth

    case topLeftTwelfth
    case topCenterLeftTwelfth
    case topCenterRightTwelfth
    case topRightTwelfth
    case middleLeftTwelfth
    case middleCenterLeftTwelfth
    case middleCenterRightTwelfth
    case middleRightTwelfth
    case bottomLeftTwelfth
    case bottomCenterLeftTwelfth
    case bottomCenterRightTwelfth
    case bottomRightTwelfth

    case topLeftSixteenth
    case topCenterLeftSixteenth
    case topCenterRightSixteenth
    case topRightSixteenth
    case upperMiddleLeftSixteenth
    case upperMiddleCenterLeftSixteenth
    case upperMiddleCenterRightSixteenth
    case upperMiddleRightSixteenth
    case lowerMiddleLeftSixteenth
    case lowerMiddleCenterLeftSixteenth
    case lowerMiddleCenterRightSixteenth
    case lowerMiddleRightSixteenth
    case bottomLeftSixteenth
    case bottomCenterLeftSixteenth
    case bottomCenterRightSixteenth
    case bottomRightSixteenth

    case almostMaximize
    case maximizeHeight
    case larger
    case smaller
    case largerWidth
    case smallerWidth
    case largerHeight
    case smallerHeight
    case doubleHeightUp
    case doubleHeightDown
    case doubleWidthLeft
    case doubleWidthRight
    case halveHeightUp
    case halveHeightDown
    case halveWidthLeft
    case halveWidthRight
    case specified

    case displayOne
    case displayTwo
    case displayThree
    case displayFour
    case displayFive
    case displaySix
    case displaySeven
    case displayEight
    case displayNine

    case moveLeft
    case moveRight
    case moveUp
    case moveDown

    case centerProminently
    case cycleStackedWindows
    case cycleStackedWindowsBackward

    public static let universal: [Self] = [
        .maximize, .minimize,
        .leftHalf, .rightHalf, .topHalf, .bottomHalf,
        .restore, .center,
        .topLeft, .topRight, .bottomLeft, .bottomRight,
        .nextDisplay, .previousDisplay,
    ]

    public var requiresRectangle: Bool {
        self != .none && !Self.universal.contains(self)
    }

    public var requiresResizableWindow: Bool {
        switch self {
        case .none, .minimize, .center, .nextDisplay, .previousDisplay:
            return false
        default:
            return true
        }
    }

    public var rectangleURLName: String? {
        guard self != .none, self != .minimize else { return nil }
        return rawValue.map { $0.isUppercase ? "-" + $0.lowercased() : String($0) }.joined()
    }

    public var macOSMenuSelector: String? {
        switch self {
        case .maximize: return "_zoomFill:"
        case .leftHalf: return "_zoomLeft:"
        case .rightHalf: return "_zoomRight:"
        case .topHalf: return "_zoomTop:"
        case .bottomHalf: return "_zoomBottom:"
        case .topLeft: return "_zoomTopLeft:"
        case .topRight: return "_zoomTopRight:"
        case .bottomLeft: return "_zoomBottomLeft:"
        case .bottomRight: return "_zoomBottomRight:"
        case .center: return "_zoomCenter:"
        case .restore: return "_zoomUntile:"
        default: return nil
        }
    }

    public var macOSMenuKey: String? {
        switch self {
        case .maximize: return "Fill"
        case .leftHalf: return "Left"
        case .rightHalf: return "Right"
        case .topHalf: return "Top"
        case .bottomHalf: return "Bottom"
        case .topLeft: return "Top Left"
        case .topRight: return "Top Right"
        case .bottomLeft: return "Bottom Left"
        case .bottomRight: return "Bottom Right"
        case .center: return "Center"
        case .restore: return "Return to Previous Size"
        default: return nil
        }
    }

    public var displayStep: Int? {
        switch self {
        case .nextDisplay: return 1
        case .previousDisplay: return -1
        default: return nil
        }
    }

    public var mayOverlapTaskbarWhenTiled: Bool {
        switch self {
        case .maximize, .leftHalf, .rightHalf, .bottomHalf, .bottomLeft, .bottomRight, .nextDisplay, .previousDisplay:
            return true
        default:
            return false
        }
    }

    public func isExecutable(with engine: WindowSnapResolvedEngine) -> Bool {
        switch engine {
        case .unavailable:
            return false
        case .rectangle:
            return self != .none
        case .macOS:
            return self != .none && !requiresRectangle
        }
    }

    public var rectangleCategory: WindowGestureActionCategory? {
        guard requiresRectangle else { return nil }
        switch self {
        case .centerHalf:
            return .halves
        case .firstThird, .centerThird, .lastThird, .firstTwoThirds, .centerTwoThirds, .lastTwoThirds,
             .topVerticalThird, .middleVerticalThird, .bottomVerticalThird, .topVerticalTwoThirds, .bottomVerticalTwoThirds,
             .topLeftThird, .topRightThird, .bottomLeftThird, .bottomRightThird:
            return .thirds
        case .firstFourth, .secondFourth, .thirdFourth, .lastFourth, .firstThreeFourths, .centerThreeFourths, .lastThreeFourths:
            return .fourths
        case .topLeftSixth, .topCenterSixth, .topRightSixth, .bottomLeftSixth, .bottomCenterSixth, .bottomRightSixth,
             .firstVerticalSixth, .secondVerticalSixth, .thirdVerticalSixth, .fourthVerticalSixth, .fifthVerticalSixth, .lastVerticalSixth:
            return .sixths
        case .topLeftEighth, .topCenterLeftEighth, .topCenterRightEighth, .topRightEighth,
             .bottomLeftEighth, .bottomCenterLeftEighth, .bottomCenterRightEighth, .bottomRightEighth,
             .firstVerticalEighth, .secondVerticalEighth, .thirdVerticalEighth, .fourthVerticalEighth,
             .fifthVerticalEighth, .sixthVerticalEighth, .seventhVerticalEighth, .lastVerticalEighth:
            return .eighths
        case .topLeftNinth, .topCenterNinth, .topRightNinth,
             .middleLeftNinth, .middleCenterNinth, .middleRightNinth,
             .bottomLeftNinth, .bottomCenterNinth, .bottomRightNinth:
            return .ninths
        case .topLeftTwelfth, .topCenterLeftTwelfth, .topCenterRightTwelfth, .topRightTwelfth,
             .middleLeftTwelfth, .middleCenterLeftTwelfth, .middleCenterRightTwelfth, .middleRightTwelfth,
             .bottomLeftTwelfth, .bottomCenterLeftTwelfth, .bottomCenterRightTwelfth, .bottomRightTwelfth:
            return .twelfths
        case .topLeftSixteenth, .topCenterLeftSixteenth, .topCenterRightSixteenth, .topRightSixteenth,
             .upperMiddleLeftSixteenth, .upperMiddleCenterLeftSixteenth, .upperMiddleCenterRightSixteenth, .upperMiddleRightSixteenth,
             .lowerMiddleLeftSixteenth, .lowerMiddleCenterLeftSixteenth, .lowerMiddleCenterRightSixteenth, .lowerMiddleRightSixteenth,
             .bottomLeftSixteenth, .bottomCenterLeftSixteenth, .bottomCenterRightSixteenth, .bottomRightSixteenth:
            return .sixteenths
        case .almostMaximize, .maximizeHeight, .larger, .smaller, .largerWidth, .smallerWidth, .largerHeight, .smallerHeight,
             .doubleHeightUp, .doubleHeightDown, .doubleWidthLeft, .doubleWidthRight,
             .halveHeightUp, .halveHeightDown, .halveWidthLeft, .halveWidthRight, .specified:
            return .size
        case .displayOne, .displayTwo, .displayThree, .displayFour, .displayFive,
             .displaySix, .displaySeven, .displayEight, .displayNine:
            return .display
        case .moveLeft, .moveRight, .moveUp, .moveDown:
            return .move
        case .centerProminently, .cycleStackedWindows, .cycleStackedWindowsBackward:
            return .other
        default:
            return nil
        }
    }

    public var title: String {
        switch self {
        case .none: return L10n.tr("None")
        case .maximize: return L10n.tr("Maximize (Fill)")
        case .minimize: return L10n.tr("Minimize")
        case .leftHalf: return L10n.tr("Left Half")
        case .rightHalf: return L10n.tr("Right Half")
        case .topHalf: return L10n.tr("Top Half")
        case .bottomHalf: return L10n.tr("Bottom Half")
        case .restore: return L10n.tr("Restore")
        case .center: return L10n.tr("Center")
        case .topLeft: return L10n.tr("Top Left")
        case .topRight: return L10n.tr("Top Right")
        case .bottomLeft: return L10n.tr("Bottom Left")
        case .bottomRight: return L10n.tr("Bottom Right")
        case .nextDisplay: return L10n.tr("Next Display")
        case .previousDisplay: return L10n.tr("Previous Display")
        case .centerHalf: return L10n.tr("Center Half")
        case .almostMaximize: return L10n.tr("Almost Maximize")
        case .maximizeHeight: return L10n.tr("Maximize Height")
        case .larger: return L10n.tr("Make Larger")
        case .smaller: return L10n.tr("Make Smaller")
        case .displayOne: return L10n.tr("Display 1")
        case .displayTwo: return L10n.tr("Display 2")
        case .displayThree: return L10n.tr("Display 3")
        case .displayFour: return L10n.tr("Display 4")
        case .displayFive: return L10n.tr("Display 5")
        case .displaySix: return L10n.tr("Display 6")
        case .displaySeven: return L10n.tr("Display 7")
        case .displayEight: return L10n.tr("Display 8")
        case .displayNine: return L10n.tr("Display 9")
        case .topLeftEighth: return L10n.tr("Top Left 8th")
        case .topCenterLeftEighth: return L10n.tr("Top Center Left 8th")
        case .topCenterRightEighth: return L10n.tr("Top Center Right 8th")
        case .topRightEighth: return L10n.tr("Top Right 8th")
        case .bottomLeftEighth: return L10n.tr("Bottom Left 8th")
        case .bottomCenterLeftEighth: return L10n.tr("Bottom Center Left 8th")
        case .bottomCenterRightEighth: return L10n.tr("Bottom Center Right 8th")
        case .bottomRightEighth: return L10n.tr("Bottom Right 8th")
        case .topVerticalThird: return L10n.tr("Top Third")
        case .middleVerticalThird: return L10n.tr("Middle Third")
        case .bottomVerticalThird: return L10n.tr("Bottom Third")
        case .topVerticalTwoThirds: return L10n.tr("Top Two Thirds")
        case .bottomVerticalTwoThirds: return L10n.tr("Bottom Two Thirds")
        case .specified: return L10n.tr("Specified Size")
        default: return L10n.tr(Self.titleFromCamelCase(rawValue))
        }
    }

    private static func titleFromCamelCase(_ value: String) -> String {
        var words: [String] = []
        var current = ""
        for ch in value {
            if ch.isUppercase, !current.isEmpty {
                words.append(current)
                current = String(ch)
            } else {
                current.append(ch)
            }
        }
        if !current.isEmpty { words.append(current) }
        return words.map { word in
            guard let first = word.first else { return "" }
            return first.uppercased() + word.dropFirst()
        }.joined(separator: " ")
    }

    public static func rectangleActions(in category: WindowGestureActionCategory) -> [Self] {
        allCases.filter { $0.rectangleCategory == category }
    }
}

public struct WindowGestureSettings: Codable, Equatable, Sendable {
    public var enabled = false
    public var snapMode = WindowGestureSnapMode.automatic
    public var fingers = 4
    public var sensitivity = WindowGestureSensitivity.high
    public var up = WindowGestureAction.maximize
    public var down = WindowGestureAction.minimize
    public var left = WindowGestureAction.leftHalf
    public var right = WindowGestureAction.rightHalf

    public init() {}

    public subscript(direction: WindowGestureDirection) -> WindowGestureAction {
        get {
            switch direction {
            case .up: return up
            case .down: return down
            case .left: return left
            case .right: return right
            }
        }
        set {
            switch direction {
            case .up: up = newValue
            case .down: down = newValue
            case .left: left = newValue
            case .right: right = newValue
            }
        }
    }

    public var normalized: Self {
        var copy = self
        if copy.fingers != 3 && copy.fingers != 4 { copy.fingers = 4 }
        return copy
    }

    public var hasAnyAction: Bool {
        WindowGestureDirection.allCases.contains { self[$0] != .none }
    }

    public var hasRectangleOnlyAction: Bool {
        WindowGestureDirection.allCases.contains { self[$0].requiresRectangle }
    }

    public func hasExecutableAction(with engine: WindowSnapResolvedEngine) -> Bool {
        WindowGestureDirection.allCases.contains { self[$0].isExecutable(with: engine) }
    }
}

public struct WindowTouchPoint: Equatable, Sendable {
    public var x: Double
    public var y: Double
    public static let zero = Self(x: 0, y: 0)
    public init(x: Double, y: Double) { self.x = x; self.y = y }
}

public struct WindowTouchContact: Equatable, Sendable {
    public var identifier: Int
    public var position: WindowTouchPoint
    public var velocity: WindowTouchPoint
    public var fingerID: Int?
    public var handID: Int?
    public var size: Double?
    public var majorAxis: Double?

    public init(
        identifier: Int,
        position: WindowTouchPoint,
        velocity: WindowTouchPoint,
        fingerID: Int? = nil,
        handID: Int? = nil,
        size: Double? = nil,
        majorAxis: Double? = nil
    ) {
        self.identifier = identifier
        self.position = position
        self.velocity = velocity
        self.fingerID = fingerID
        self.handID = handID
        self.size = size
        self.majorAxis = majorAxis
    }
}

public struct WindowTouchFrame: Equatable, Sendable {
    public var timestamp: Double
    public var touches: [WindowTouchContact]
    public init(timestamp: Double, touches: [WindowTouchContact]) {
        self.timestamp = timestamp
        self.touches = touches
    }

    public static func centroid(of touches: [WindowTouchContact]) -> WindowTouchPoint {
        guard !touches.isEmpty else { return .zero }
        let count = Double(touches.count)
        return WindowTouchPoint(
            x: touches.reduce(0.0) { $0 + $1.position.x } / count,
            y: touches.reduce(0.0) { $0 + $1.position.y } / count
        )
    }
}

public struct WindowSwipeEvent: Equatable, Sendable {
    public var direction: WindowGestureDirection
    public var timestamp: Double
    public var fingers: Int
    public init(direction: WindowGestureDirection, timestamp: Double, fingers: Int) {
        self.direction = direction
        self.timestamp = timestamp
        self.fingers = fingers
    }
}

public struct WindowSwipeRecognizer: Sendable {
    private var thresholds: WindowSwipeThresholds
    private var origins: [Int: WindowTouchPoint] = [:]
    private var recentVelocities: [(time: Double, values: [Int: WindowTouchPoint])] = []
    private var highestContacts = 0
    public private(set) var hasFired = false
    private var lastTimestamp: Double?
    private var lastFireTime: Double?
    public private(set) var captureEligible = false
    public private(set) var eligibleDirection: WindowGestureDirection?
    public private(set) var rejected = false
    public private(set) var identitiesChanged = false

    public init(thresholds: WindowSwipeThresholds = WindowSwipeThresholds()) {
        self.thresholds = thresholds
    }

    public mutating func cancelUntilLift() {
        captureEligible = false
        eligibleDirection = nil
        guard !origins.isEmpty || highestContacts > 0 || hasFired || rejected else { return }
        rejected = true
    }

    public mutating func process(_ frame: WindowTouchFrame) -> WindowSwipeEvent? {
        captureEligible = false
        eligibleDirection = nil
        identitiesChanged = false
        let touches = frame.touches
        guard !touches.isEmpty else {
            origins = [:]
            recentVelocities = []
            highestContacts = 0
            hasFired = false
            rejected = false
            lastTimestamp = nil
            return nil
        }
        let ids = Set(touches.map(\.identifier))
        guard frame.timestamp.isFinite, ids.count == touches.count,
              touches.allSatisfy({
                  $0.position.x.isFinite && $0.position.y.isFinite
                      && (0...1).contains($0.position.x) && (0...1).contains($0.position.y)
                      && $0.velocity.x.isFinite && $0.velocity.y.isFinite
              }) else {
            rejected = true
            return nil
        }
        let previousIDs = Set(origins.keys)
        identitiesChanged = !previousIDs.isEmpty && !ids.isSubset(of: previousIDs)
        let discontinuous = lastTimestamp.map { frame.timestamp <= $0 || frame.timestamp - $0 > 0.25 } ?? false
        lastTimestamp = frame.timestamp
        highestContacts = max(highestContacts, touches.count)
        if touches.count > 4 || hasBroadContact(touches) { rejected = true }
        guard !rejected else { return nil }
        if ids != previousIDs || discontinuous {
            origins = Dictionary(uniqueKeysWithValues: touches.map { ($0.identifier, $0.position) })
            recentVelocities = []
            return nil
        }
        guard touches.count >= 3, touches.count == highestContacts, !hasFired else { return nil }
        if let lastFireTime, (frame.timestamp - lastFireTime) * 1000 < thresholds.cooldownMs { return nil }

        let deltas = touches.map { touch -> WindowTouchPoint in
            let origin = origins[touch.identifier]!
            return WindowTouchPoint(x: touch.position.x - origin.x, y: touch.position.y - origin.y)
        }
        let dx = deltas.reduce(0) { $0 + $1.x } / Double(deltas.count)
        let dy = deltas.reduce(0) { $0 + $1.y } / Double(deltas.count)
        let horizontal = abs(dx) >= abs(dy)
        let dominant = horizontal ? abs(dx) : abs(dy)
        let other = horizontal ? abs(dy) : abs(dx)
        let sign = (horizontal ? dx : dy) >= 0 ? 1.0 : -1.0
        let forward = deltas.map { (horizontal ? $0.x : $0.y) * sign }
        if let fastest = forward.max(), let slowest = forward.min(),
           fastest >= 0.06, slowest < fastest * 0.15 {
            rejected = true
            return nil
        }
        let aligned = zip(deltas, forward).allSatisfy { delta, travel in
            travel >= 0.012 && travel >= dominant * 0.5
                && abs(horizontal ? delta.y : delta.x) <= travel / thresholds.axisRatio
        }
        let direction: WindowGestureDirection = horizontal ? (dx > 0 ? .right : .left) : (dy > 0 ? .up : .down)
        captureEligible = aligned
        eligibleDirection = aligned ? direction : nil
        recentVelocities.append((frame.timestamp, Dictionary(uniqueKeysWithValues: touches.map { ($0.identifier, $0.velocity) })))
        recentVelocities.removeAll { frame.timestamp - $0.time > 0.100 }
        guard aligned, dominant >= thresholds.distance,
              other <= 1e-9 || dominant / other >= thresholds.axisRatio else { return nil }
        let fastEnough = recentVelocities.contains { sample in
            let speeds = touches.map { touch -> Double in
                let velocity = sample.values[touch.identifier] ?? .zero
                return (horizontal ? velocity.x : velocity.y) * sign
            }
            return speeds.allSatisfy { $0 >= thresholds.velocity * 0.25 }
                && speeds.reduce(0, +) / Double(speeds.count) >= thresholds.velocity
        }
        guard fastEnough else { return nil }
        hasFired = true
        lastFireTime = frame.timestamp
        return WindowSwipeEvent(direction: direction, timestamp: frame.timestamp, fingers: touches.count)
    }

    private func hasBroadContact(_ touches: [WindowTouchContact]) -> Bool {
        let sizes = touches.compactMap(\.size).filter { $0.isFinite && $0 > 0 }.sorted()
        let axes = touches.compactMap(\.majorAxis).filter { $0.isFinite && $0 > 0 }.sorted()
        guard sizes.count == touches.count, axes.count == touches.count, touches.count >= 3 else { return false }
        let typicalSize = sizes[(sizes.count - 1) / 2]
        let typicalAxis = axes[(axes.count - 1) / 2]
        return touches.contains { ($0.size ?? 0) > typicalSize * 2.5 && ($0.majorAxis ?? 0) > typicalAxis * 2 }
    }
}

public enum WindowScrollStreamPhase: Equatable, Sendable {
    case none
    case active
    case scrollEnded
    case cancelled
    case momentumEnded
}

public enum QuartzScrollPhaseDecoder {
    private static let scrollEnded = UInt64(CGScrollPhase.ended.rawValue)
    private static let scrollCancelled = UInt64(CGScrollPhase.cancelled.rawValue)
    private static let momentumEnd = Int64(CGMomentumScrollPhase.end.rawValue)

    public static func phase(scrollPhase: Int64, momentumPhase: Int64) -> WindowScrollStreamPhase {
        if momentumPhase == momentumEnd { return .momentumEnded }
        if momentumPhase != 0 { return .active }
        let scrollBits = UInt64(bitPattern: scrollPhase)
        if (scrollBits & scrollCancelled) != 0 { return .cancelled }
        if (scrollBits & scrollEnded) != 0 { return .scrollEnded }
        return scrollPhase != 0 ? .active : .none
    }
}

public struct WindowScrollGate: Sendable {
    private enum State: Sendable {
        case idle
        case exclusive
        case draining(deadline: TimeInterval)
    }

    private let quietInterval: TimeInterval
    private var enabled = false
    private var allowedFingerCounts: Set<Int> = [4]
    private var contactCount = 0
    private var committed = false
    private var contaminated = false
    private var outageActive: Bool
    public private(set) var hasLeakedScrollInSession = false
    public private(set) var revision: UInt = 0
    private var state: State = .idle

    public init(quietInterval: TimeInterval = 0.150, outageActive: Bool = false) {
        self.quietInterval = quietInterval
        self.outageActive = outageActive
    }

    public var isExclusive: Bool {
        if case .exclusive = state { return true }
        return false
    }

    private var isActive: Bool {
        enabled && !outageActive && !contaminated
    }

    public var canAuthorizeAction: Bool {
        isActive && allowedFingerCounts.contains(contactCount)
            && !hasLeakedScrollInSession && isExclusive
    }

    public mutating func setEnabled(_ value: Bool) {
        if enabled != value { revision &+= 1 }
        enabled = value
        if !isActive {
            state = .idle
            committed = false
        }
    }

    public mutating func setAllowedFingerCounts(_ counts: Set<Int>) {
        if contactCount >= 3 && allowedFingerCounts.contains(contactCount) && !counts.contains(contactCount) {
            contaminated = true
        }
        if allowedFingerCounts != counts {
            revision &+= 1
            allowedFingerCounts = counts
        }
        if !isActive || !counts.contains(contactCount) {
            state = .idle
            committed = false
        }
    }

    public mutating func setOutage(_ active: Bool) {
        if active {
            outageActive = true
            if contactCount > 0 { contaminated = true }
            state = .idle
            committed = false
        } else {
            if outageActive && contactCount > 0 { contaminated = true }
            outageActive = false
            if !isActive {
                state = .idle
                committed = false
            }
        }
    }

    public mutating func bumpRevision() {
        revision &+= 1
    }

    public mutating func contaminateSession() {
        revision &+= 1
        if contactCount > 0 { contaminated = true }
        if !isActive {
            state = .idle
            committed = false
        }
    }

    public mutating func observeContactCount(_ count: Int, now: TimeInterval) {
        if count > 0 && contactCount == 0 { revision &+= 1 }
        if count == 0 {
            contaminated = false
            hasLeakedScrollInSession = false
        } else if contactCount == 0 && outageActive {
            contaminated = true
        }
        contactCount = count
        defer { if count == 0 { committed = false } }
        guard isActive else {
            state = .idle
            return
        }
        switch state {
        case .idle:
            break
        case .exclusive:
            if count == 0 {
                state = committed ? .draining(deadline: now + quietInterval) : .idle
            } else if !committed && !allowedFingerCounts.contains(count) {
                state = .idle
            }
        case .draining:
            if count > 0 { state = .idle }
        }
    }

    public mutating func observeMotion(eligible: Bool, committed: Bool) {
        guard isActive, allowedFingerCounts.contains(contactCount), !hasLeakedScrollInSession else { return }
        if eligible {
            state = .exclusive
            self.committed = self.committed || committed
        } else if !self.committed {
            state = .idle
        }
    }

    public mutating func commitAction(revision expected: UInt, now: TimeInterval) -> Bool {
        guard isActive, revision == expected, !hasLeakedScrollInSession else { return false }
        if case .exclusive = state {
            committed = true
            return true
        }
        if contactCount == 0 {
            committed = true
            state = .draining(deadline: now + quietInterval)
            return true
        }
        return false
    }

    public mutating func shouldSuppressScroll(phase: WindowScrollStreamPhase, now: TimeInterval) -> Bool {
        guard isActive else { return false }
        switch state {
        case .idle:
            if contactCount > 0 && !hasLeakedScrollInSession {
                hasLeakedScrollInSession = true
                revision &+= 1
            }
            return false
        case .exclusive:
            return true
        case .draining(let deadline):
            guard now <= deadline else {
                state = .idle
                return false
            }
            if phase == .momentumEnded || phase == .cancelled {
                state = .idle
            } else {
                state = .draining(deadline: now + quietInterval)
            }
            return true
        }
    }

    public mutating func reset() {
        contactCount = 0
        hasLeakedScrollInSession = false
        committed = false
        contaminated = false
        revision &+= 1
        state = .idle
    }
}

public enum WindowGestureAppFilter {
    public static let problematicAXPrefixes = [
        "com.install4j",
        "com.mathworks.matlab",
        "com.live2d.cubism.CECubismEditorApp",
        "com.aquafold.datastudio.DataStudio",
        "com.adobe.illustrator",
        "com.adobe.AfterEffects",
    ]

    public static func allowsGestures(
        bundleID: String?,
        userExcluded: Set<String>,
        usingRectangle: Bool,
        rectangleDisabled: Set<String> = [],
        rectangleFullIgnorePrefixes: [String]? = nil
    ) -> Bool {
        guard let bundleID, !bundleID.isEmpty else { return true }
        guard !userExcluded.contains(bundleID) else { return false }
        if problematicAXPrefixes.contains(where: { bundleID.hasPrefix($0) }) { return false }
        if usingRectangle {
            if rectangleDisabled.contains(bundleID) { return false }
            if let prefixes = rectangleFullIgnorePrefixes,
               prefixes.contains(where: { bundleID.hasPrefix($0) }) {
                return false
            }
        }
        return true
    }
}

public struct MacOSWindowMenuCatalog: Sendable {
    public let windowMenuTitles: Set<String>
    public let moveResizeSubmenuTitles: Set<String>
    public let moveToSubmenuTitles: Set<String>
    public let actionTitles: [String: Set<String>]
    public let moveToDisplayTemplates: [String]

    public init(loctable: [String: Any]) {
        var windowTitles: Set<String> = ["Window"]
        var moveResizeTitles: Set<String> = ["Move & Resize", "Fill & Arrange"]
        var moveToTitles: Set<String> = ["Move To"]
        var actions: [String: Set<String>] = [:]
        var templates: Set<String> = ["Move to %@"]

        let keys = [
            "Fill", "Center", "Return to Previous Size",
            "Left", "Right", "Top", "Bottom",
            "Top Left", "Top Right", "Bottom Left", "Bottom Right",
        ]
        for key in keys { actions[key] = [key] }

        for (_, value) in loctable {
            guard let table = value as? [String: Any] else { continue }
            if let title = table["Window"] as? String, !title.isEmpty { windowTitles.insert(title) }
            for key in ["Move & Resize", "Fill & Arrange"] {
                if let title = table[key] as? String, !title.isEmpty { moveResizeTitles.insert(title) }
            }
            if let title = table["Move To"] as? String, !title.isEmpty { moveToTitles.insert(title) }
            for key in keys {
                if let title = table[key] as? String, !title.isEmpty { actions[key, default: []].insert(title) }
            }
            if let pattern = table["Move to %@"] as? String, pattern.contains("%@") {
                templates.insert(pattern)
            }
        }

        self.windowMenuTitles = windowTitles
        self.moveResizeSubmenuTitles = moveResizeTitles
        self.moveToSubmenuTitles = moveToTitles
        self.actionTitles = actions
        self.moveToDisplayTemplates = templates.sorted()
    }

    public func titles(forKey key: String) -> Set<String> {
        actionTitles[key] ?? [key]
    }

    public func moveToDisplayTitles(targetName: String, duplicateOrdinal: Int?) -> Set<String> {
        var candidateNames: [String] = [targetName]
        if let duplicateOrdinal {
            let suffixed = "\(targetName) (\(duplicateOrdinal))"
            if !targetName.hasSuffix("(\(duplicateOrdinal))") {
                candidateNames.append(suffixed)
            }
        }
        var result: Set<String> = []
        for name in candidateNames {
            for template in moveToDisplayTemplates {
                result.insert(template.replacingOccurrences(of: "%@", with: name))
            }
        }
        return result
    }

    public static func targetDisplay(
        for windowFrame: CGRect,
        displays: [(geometry: DisplayGeometry, name: String)],
        step: Int
    ) -> (name: String, duplicateOrdinal: Int?)? {
        guard displays.count >= 2, step != 0 else { return nil }
        let sorted = displays.sorted {
            if $0.geometry.frame.minX != $1.geometry.frame.minX {
                return $0.geometry.frame.minX < $1.geometry.frame.minX
            }
            if $0.geometry.frame.minY != $1.geometry.frame.minY {
                return $0.geometry.frame.minY < $1.geometry.frame.minY
            }
            return $0.geometry.id < $1.geometry.id
        }
        let ownerID = Geometry.owner(of: windowFrame, displays: sorted.map(\.geometry))?.id ?? sorted[0].geometry.id
        guard let currentIndex = sorted.firstIndex(where: { $0.geometry.id == ownerID }) else { return nil }
        let nextIndex = ((currentIndex + step) % sorted.count + sorted.count) % sorted.count
        guard nextIndex != currentIndex else { return nil }
        let target = sorted[nextIndex]
        let sameName = sorted.filter { $0.name == target.name }
        let ordinal = sameName.count > 1
            ? (sameName.firstIndex(where: { $0.geometry.id == target.geometry.id }).map { $0 + 1 })
            : nil
        return (target.name, ordinal)
    }
}
