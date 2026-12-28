import Foundation
import CoreGraphics

/// All coordinates are global, top-left, in points (like Accessibility frames).
public enum WorkArea {
    public static func available(display: CGRect, systemVisible: CGRect, barHeight: CGFloat) -> CGRect {
        let visible = display.intersection(systemVisible)
        guard valid(visible) else { return .null }
        return CGRect(x: visible.minX, y: visible.minY, width: visible.width,
                      height: max(0, min(visible.maxY, display.maxY - barHeight) - visible.minY))
    }

    /// Clip a detected tile at the reserved edge, keeping its top/left/width.
    /// Do not push a bottom tile over its neighbor above it.
    public static func correction(frame: CGRect, display: CGRect, available: CGRect) -> CGRect? {
        guard valid(frame), !available.isNull, available.height >= 100,
              frame.minX >= display.minX - 2, frame.maxX <= display.maxX + 2,
              frame.minY >= available.minY - 2, frame.maxY <= display.maxY + 2,
              frame.maxY > available.maxY + 1 else { return nil }
        var result = frame
        result.size.height = min(frame.height, available.maxY-frame.minY)
        return result.height >= 100 ? result : nil
    }

    private static func valid(_ rect: CGRect) -> Bool {
        [rect.minX, rect.minY, rect.width, rect.height].allSatisfy(\.isFinite)
            && rect.width > 0 && rect.height > 0 && !rect.isNull
    }
}

/// A refusing or continuously re-maximizing window is paused until the feature
/// is explicitly restarted. No endless retries against another window manager.
public struct WorkAreaAttempts {
    private struct History {
        var expected: CGRect
        var target: CGRect
        var times: [TimeInterval]
    }
    private var recent: [WindowIdentity: History] = [:]
    private var totalRecent: [WindowIdentity: [TimeInterval]] = [:]
    public private(set) var paused: Set<WindowIdentity> = []
    public init() {}
    public mutating func begin(_ id: WindowIdentity, expected: CGRect, target: CGRect, now: TimeInterval) -> Bool {
        guard !paused.contains(id) else { return false }
        let bounded = (totalRecent[id] ?? []).filter { now - $0 < 3 }
        guard bounded.count < 6 else { paused.insert(id); return false }
        if var existing = recent[id], Geometry.approximatelyEqual(existing.expected, expected, tolerance: 2) {
            let times = existing.times.filter { now - $0 < 3 }
            guard times.count < 2 else { paused.insert(id); return false }
            existing.expected = expected
            existing.target = target
            existing.times = times + [now]
            recent[id] = existing
            totalRecent[id] = bounded + [now]
            return true
        }
        recent[id] = History(expected: expected, target: target, times: [now])
        totalRecent[id] = bounded + [now]
        return true
    }
    public mutating func observeFrame(_ id: WindowIdentity, frame: CGRect, visible: CGRect) {
        guard let history = recent[id] else { return }
        let atExpected = Geometry.approximatelyEqual(history.expected, frame, tolerance: 2)
        let atTarget = Geometry.approximatelyEqual(history.target, frame, tolerance: 2)
        guard !atExpected && !atTarget else { return }
        let sameColumn = abs(frame.minX - history.target.minX) <= 4
            && abs(frame.width - history.target.width) <= 4
            && frame.height >= min(history.target.height, history.expected.height) - 2
            && frame.height <= max(history.target.height, history.expected.height) + 2
        guard !sameColumn, !WorkAreaAction.resemblesTile(frame, visible: visible) else { return }
        recent[id] = nil
    }
    public mutating func rejected(_ id: WindowIdentity) { paused.insert(id) }
    public mutating func abandoned(_ id: WindowIdentity) {
        if var times = totalRecent[id], !times.isEmpty {
            times.removeLast()
            totalRecent[id] = times.isEmpty ? nil : times
        }
        guard var history = recent[id], !history.times.isEmpty else { return }
        history.times.removeLast()
        recent[id] = history.times.isEmpty ? nil : history
    }
    public mutating func retain(_ ids: Set<WindowIdentity>) {
        recent = recent.filter { ids.contains($0.key) }
        totalRecent = totalRecent.filter { ids.contains($0.key) }
        paused.formIntersection(ids)
    }
}

/// AX does not identify the command that caused a frame change. Recognize common
/// fill/zoom and grid-tile outcomes conservatively; a position-only move is never a trigger.
public enum WorkAreaAction {
    public static func resemblesTile(_ frame: CGRect, visible: CGRect) -> Bool {
        guard validFrame(frame, visible: visible), bottomAligned(frame, visible: visible) else { return false }
        // Allow native tiling's small outer margins. Full-height zoom may use an app-specific width.
        if abs(frame.minY - visible.minY) <= 24 { return true }
        return matchesGridSlot(frame, visible: visible, includeFullHeight: false)
    }

    public static func resemblesGridTile(_ frame: CGRect, visible: CGRect) -> Bool {
        guard validFrame(frame, visible: visible), bottomAligned(frame, visible: visible) else { return false }
        return matchesGridSlot(frame, visible: visible, includeFullHeight: true)
    }

    private static func validFrame(_ frame: CGRect, visible: CGRect) -> Bool {
        frame.width >= 100 && frame.height >= 100 && visible.width > 0 && visible.height > 0
            && frame.minX >= visible.minX - 2 && frame.maxX <= visible.maxX + 2
            && frame.minY >= visible.minY - 2 && frame.maxY <= visible.maxY + 2
    }

    private static func bottomAligned(_ frame: CGRect, visible: CGRect) -> Bool {
        abs(frame.maxY - visible.maxY) <= 24
    }

    private static func matchesGridSlot(_ frame: CGRect, visible: CGRect, includeFullHeight: Bool) -> Bool {
        for margin: CGFloat in [0, 4, 8, 12, 16, 20, 24] {
            let area = visible.insetBy(dx: margin, dy: margin)
            guard abs(frame.maxY - area.maxY) <= 2 else { continue }
            for rows in 1...4 {
                let height = (area.height - CGFloat(rows - 1) * margin) / CGFloat(rows)
                let maxRowSpan = includeFullHeight ? rows : (rows - 1)
                guard maxRowSpan >= 1 else { continue }
                for rowSpan in 1...maxRowSpan {
                    let targetHeight = height * CGFloat(rowSpan) + margin * CGFloat(rowSpan - 1)
                    guard abs(frame.height - targetHeight) <= 2 else { continue }
                    if abs(frame.minX - area.minX) <= 2 && abs(frame.width - area.width) <= 2 { return true }
                    for columns in 2...4 {
                        let width = (area.width - CGFloat(columns - 1) * margin) / CGFloat(columns)
                        for span in 1...columns {
                            let targetWidth = width * CGFloat(span) + margin * CGFloat(span - 1)
                            guard abs(frame.width - targetWidth) <= 2 else { continue }
                            for column in 0...(columns - span) {
                                if abs(frame.minX - (area.minX + CGFloat(column) * (width + margin))) <= 2 { return true }
                            }
                        }
                    }
                }
            }
        }
        return false
    }
}

public struct WorkAreaActions {
    private struct Candidate {
        var frame: CGRect
        var readyAt: TimeInterval
        var expires: TimeInterval
    }
    private var frames: [WindowIdentity: CGRect] = [:]
    private var gestureStart: [WindowIdentity: CGRect] = [:]
    private var mouseDown = false
    private var candidates: [WindowIdentity: Candidate] = [:]
    public init() {}
    /// Freeze pre-drag dimensions so intermediate drag frames cannot look like a new action.
    @discardableResult public mutating func pointerChanged(down: Bool, dragged: Bool) -> Bool {
        guard down != mouseDown else { return false }
        mouseDown = down
        if down {
            gestureStart = frames
            return false
        }
        // A press pauses correction. Only a drag supersedes the pending tile.
        if dragged { candidates.removeAll() }
        // Keep the baseline when drag geometry first arrives after release.
        if dragged || frames != gestureStart { return true }
        gestureStart.removeAll()
        return !candidates.isEmpty
    }
    public mutating func observe(
        _ id: WindowIdentity,
        frame: CGRect,
        visible: CGRect,
        now: TimeInterval,
        settleDelay: TimeInterval = 0.35
    ) {
        let dragBaseline = mouseDown ? nil : gestureStart.removeValue(forKey: id)
        let fromDrag = dragBaseline != nil
        let previous = mouseDown ? nil : (dragBaseline ?? frames[id])
        frames[id] = frame
        guard !mouseDown else { return }
        guard let previous else { candidates[id] = nil; return }
        let resized = abs(previous.width - frame.width) > 1 || abs(previous.height - frame.height) > 1
        let moved = !Geometry.approximatelyEqual(previous, frame, tolerance: 1)
        if resized {
            candidates[id] = WorkAreaAction.resemblesTile(frame, visible: visible)
                ? Candidate(frame: frame, readyAt: now + settleDelay, expires: now + 1.5)
                : nil
        } else if moved {
            if !fromDrag, let existing = candidates[id], now <= existing.expires,
               WorkAreaAction.resemblesTile(frame, visible: visible) {
                candidates[id] = Candidate(frame: frame, readyAt: now + settleDelay, expires: now + 1.5)
            } else if !fromDrag,
                      WorkAreaAction.resemblesGridTile(previous, visible: visible),
                      WorkAreaAction.resemblesGridTile(frame, visible: visible) {
                candidates[id] = Candidate(frame: frame, readyAt: now + settleDelay, expires: now + 1.5)
            } else {
                // User position changes take precedence over a pending correction.
                candidates[id] = nil
            }
        }
    }
    public func nextReadyAt(now: TimeInterval, futureOnly: Bool = false, excluding: Set<WindowIdentity> = []) -> TimeInterval? {
        guard !mouseDown else { return nil }
        return candidates
            .filter { !excluding.contains($0.key) && now <= $0.value.expires && (!futureOnly || $0.value.readyAt > now) }
            .map(\.value.readyAt)
            .min()
    }
    public func shouldCorrect(_ id: WindowIdentity, frame: CGRect, now: TimeInterval) -> Bool {
        guard !mouseDown, let candidate = candidates[id],
              now >= candidate.readyAt, now <= candidate.expires else { return false }
        return Geometry.approximatelyEqual(candidate.frame, frame, tolerance: 1)
    }
    public mutating func recordApplied(_ id: WindowIdentity, frame: CGRect) {
        frames[id] = frame
        candidates[id] = nil
    }
    public mutating func consume(_ id: WindowIdentity) { candidates[id] = nil }
    /// A cancelled AX request did not use the candidate. A later fresh scan can
    /// retry it while it remains eligible, without losing a newer resize action.
    public mutating func completeCorrection(_ id: WindowIdentity, expected: CGRect, result: Bool?) {
        guard result != nil, let candidate = candidates[id],
              Geometry.approximatelyEqual(candidate.frame, expected, tolerance: 1) else { return }
        consume(id)
    }
    public mutating func retain(_ ids: Set<WindowIdentity>, now: TimeInterval) {
        frames = frames.filter { ids.contains($0.key) }
        gestureStart = gestureStart.filter { ids.contains($0.key) }
        candidates = candidates.filter { ids.contains($0.key) && now <= $0.value.expires }
    }
}
