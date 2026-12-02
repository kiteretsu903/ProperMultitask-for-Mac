import AppKit
import XCTest
@testable import MacTaskbar

final class ShelfFirstDisplayTests: XCTestCase {
    @MainActor func testRepeatedHiddenWarmupKeepsStableSizeAndSkipsCanonicalUnchangedCatalogue() async throws {
        guard ProcessInfo.processInfo.environment["TASKBAR_FIRST_DISPLAY_TESTS"] == "1" else { throw XCTSkip("Owned native opt-in") }
        _ = NSApplication.shared
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at:dir,withIntermediateDirectories:true)
        let trace = dir.appendingPathComponent("callbacks.jsonl")
        try JSONSerialization.data(withJSONObject:["output":trace.path]).write(to:dir.appendingPathComponent("gesture-callback-trace.json"))
        let p = ShelfPortal(directory:dir,usesGenie:false,catalogueProvider:ApplicationIndex(directory:dir,roots:[]))
        p.start()
        for _ in 0..<200 where !p.categoryControlsReady { try await Task.sleep(for:.milliseconds(5)) }
        p.prepareGesturePresentation()
        try await Task.sleep(for:.milliseconds(100))
        let size = try XCTUnwrap(p.panel).frame.size
        var apps: [ShelfApplication] = []
        for i in 0..<3 {
            apps.append(.init(id:"test.\(i)",name:"App \(i)",url:dir.appendingPathComponent("\(i).app"),alternatives:[],revision:"1",keys:["app"]))
            p.applyCatalogue(apps,confirmed:true)
            try await Task.sleep(for:.milliseconds(100))
            XCTAssertEqual(p.panel?.frame.size,size,"Missing target hints must not compound the native envelope")
            XCTAssertFalse(p.panel?.isVisible == true)
        }
        func warmups() throws -> Int {
            try String(contentsOf:trace).split(separator:"\n").filter {
                let row = try JSONSerialization.jsonObject(with:Data($0.utf8)) as! [String:Any]
                return row["event"] as? String == "gestureHiddenPreparation"
            }.count
        }
        let before = try warmups()
        p.applyCatalogue(Array(apps.reversed()),confirmed:true)
        try await Task.sleep(for:.milliseconds(100))
        XCTAssertEqual(try warmups(),before,"Canonical discovery order must not invalidate an unchanged warm cache")
        try await p.stop(); try Data().write(to:dir.appendingPathComponent("STOP"))
    }

    @MainActor func testDisablingWarmupCancelsWorkAndDoesNotRearmOnHiddenChanges() async throws {
        guard ProcessInfo.processInfo.environment["TASKBAR_FIRST_DISPLAY_TESTS"] == "1" else { throw XCTSkip("Owned native opt-in") }
        _ = NSApplication.shared
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let p = ShelfPortal(directory:dir,usesGenie:false,catalogueProvider:ApplicationIndex(directory:dir,roots:[]))
        p.start()
        for _ in 0..<200 {
            if p.persistenceState.loaded { break }
            try await Task.sleep(for:.milliseconds(5))
        }
        p.prepareGesturePresentation(); p.cancelGesturePreparation()
        p.configure(.init(),alignment:.left,animation:.scale,style:TaskbarStyle(renderingMode:.liquidGlass))
        p.applyCatalogue([])
        try await Task.sleep(for:.milliseconds(60))
        XCTAssertNil(p.panel,"Disabled warmup must not create or order an invisible panel")
        p.prepareGesturePresentation()
        for _ in 0..<200 {
            if p.panel != nil { break }
            try await Task.sleep(for:.milliseconds(5))
        }
        XCTAssertNotNil(p.panel); XCTAssertFalse(p.panel?.isVisible == true)
        try await p.stop()
    }

    @MainActor private func waitForRest(_ p: ShelfPortal) async throws {
        for _ in 0..<400 {
            if !p.presentationAnimating { return }
            try await Task.sleep(for:.milliseconds(5))
        }
        XCTAssertFalse(p.presentationAnimating)
    }

    @MainActor func testHiddenWarmupAndRepeatedGesturesKeepFocusAndReuseACleanWindow() async throws {
        guard ProcessInfo.processInfo.environment["TASKBAR_FIRST_DISPLAY_TESTS"] == "1" else { throw XCTSkip("Owned native opt-in") }
        _ = NSApplication.shared
        let screen = try XCTUnwrap(NSScreen.main)
        let anchor = NSRect(x:screen.visibleFrame.midX,y:screen.visibleFrame.minY+30,width:36,height:32)
        for glass in [false,true] {
            let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            let p = ShelfPortal(directory:dir,usesGenie:false,catalogueProvider:ApplicationIndex(directory:dir,roots:[]))
            let style = TaskbarStyle(renderingMode:glass ? .liquidGlass : .normal)
            p.configure(.init(),alignment:.center,animation:.scale,style:style); p.start()
            let previousKey = NSApp.keyWindow
            let key = ShelfPanel(contentRect:NSRect(x:20,y:20,width:240,height:120),styleMask:[.borderless,.nonactivatingPanel],backing:.buffered,defer:false)
            key.isReleasedWhenClosed = false
            key.becomesKeyOnlyIfNeeded = false
            key.orderFrontRegardless(); key.makeKey()
            defer { key.orderOut(nil); key.close(); previousKey?.makeKey() }
            p.prepareGesturePresentation()
            try await Task.sleep(for:.milliseconds(80))
            let panel = try XCTUnwrap(p.panel)
            XCTAssertFalse(panel.isVisible); XCTAssertFalse(p.occupied); XCTAssertNil(p.displayID)
            XCTAssertTrue(NSApp.keyWindow === key)
            let tentative = ShelfPinchSnapshot(token:100,direction:.inward,ownsGesture:true,amount:0.1)
            XCTAssertTrue(p.trackGesture(tentative,at:anchor,on:screen,style:style))
            XCTAssertTrue(NSApp.keyWindow === key,"Live tracking must leave the previous key window in place")
            for _ in 0..<100 {
                if panel.alphaValue > 0 { break }
                try await Task.sleep(for:.milliseconds(5))
            }
            XCTAssertGreaterThan(panel.alphaValue,0)
            XCTAssertEqual(panel.isKeyWindow,style.usesLiquidGlass)
            var uncommitted = tentative; uncommitted.phase = .ended
            XCTAssertTrue(p.trackGesture(uncommitted,at:anchor,on:screen,style:style))
            try await waitForRest(p)
            XCTAssertTrue(NSApp.keyWindow === key,"A rejected opening must restore the previous key window")
            for index in 0..<3 {
                let token = UInt(2*index+1)
                XCTAssertTrue(p.trackGesture(.init(token:token,direction:.inward,ownsGesture:true,amount:0.7,phase:.ended,rawAmount:0.7),at:anchor,on:screen,style:style))
                XCTAssertTrue(p.panel === panel)
                XCTAssertFalse(panel.isKeyWindow,"A hidden opening must wait for its first visible pulse")
                for _ in 0..<100 {
                    if panel.alphaValue > 0 { break }
                    try await Task.sleep(for:.milliseconds(2))
                }
                XCTAssertEqual(panel.isKeyWindow,style.usesLiquidGlass)
                if style.usesLiquidGlass {
                    let search = try XCTUnwrap(p.canvas?.search)
                    XCTAssertFalse(panel.firstResponder === search)
                    if let editor = search.currentEditor() { XCTAssertFalse(panel.firstResponder === editor) }
                }
                try await waitForRest(p)
                XCTAssertNotNil(p.canvas?.search.currentEditor())
                XCTAssertTrue(p.trackGesture(.init(token:token+1,direction:.outward,ownsGesture:true,amount:1,velocity:8,phase:.ended),at:anchor,on:screen,style:style))
                try await waitForRest(p)
                XCTAssertFalse(panel.isVisible)
            }
            try await p.stop()
        }
    }

    @MainActor func testOutwardTakeoverBeforeFirstPulseKeepsPendingGlassFocus() async throws {
        guard ProcessInfo.processInfo.environment["TASKBAR_FIRST_DISPLAY_TESTS"] == "1" else { throw XCTSkip("Owned native opt-in") }
        _ = NSApplication.shared
        let screen = try XCTUnwrap(NSScreen.main)
        let style = TaskbarStyle(renderingMode:.liquidGlass)
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let p = ShelfPortal(directory:dir,usesGenie:false,catalogueProvider:ApplicationIndex(directory:dir,roots:[]))
        p.configure(.init(),alignment:.center,animation:.scale,style:style); p.start()
        let anchor = NSRect(x:screen.visibleFrame.midX,y:screen.visibleFrame.minY+30,width:36,height:32)
        XCTAssertTrue(p.trackGesture(.init(token:1,direction:.inward,ownsGesture:true,amount:1,phase:.ended),at:anchor,on:screen,style:style))
        XCTAssertTrue(p.trackGesture(.init(token:2,direction:.outward,ownsGesture:true,amount:0.1,phase:.ended),at:anchor,on:screen,style:style))
        for _ in 0..<100 {
            if p.panel?.alphaValue ?? 0 > 0 { break }
            try await Task.sleep(for:.milliseconds(2))
        }
        XCTAssertEqual(p.panel?.isKeyWindow,style.usesLiquidGlass)
        try await waitForRest(p)
        XCTAssertNotNil(p.canvas?.search.currentEditor())
        try await p.stop()
    }

    @MainActor func testRawTerminalOnDisplayPulsePreventsDelayedMailboxTrackingAndReleasesOnce() async throws {
        guard ProcessInfo.processInfo.environment["TASKBAR_FIRST_DISPLAY_TESTS"] == "1" else { throw XCTSkip("Owned native opt-in") }
        _ = NSApplication.shared
        guard !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else { throw XCTSkip("Scaling requires Reduce Motion off") }
        let screen = try XCTUnwrap(NSScreen.main), style = TaskbarStyle(renderingMode:.normal)
        let anchor = NSRect(x:screen.visibleFrame.midX,y:screen.visibleFrame.minY+30,width:36,height:32)
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let p = ShelfPortal(directory:dir,usesGenie:false,catalogueProvider:ApplicationIndex(directory:dir,roots:[]))
        p.configure(.init(),alignment:.center,animation:.scale,style:style); p.start()
        var latest = ShelfPinchSnapshot(token:1,direction:.inward,ownsGesture:true,amount:1,velocity:8,phase:.tracking,rawAmount:3,rawVelocity:80)
        var settled = 0; p.onGestureSettled = { _ in settled += 1 }
        XCTAssertTrue(p.trackGesture(latest,at:anchor,on:screen,style:style,latestSample:{ latest }))
        for _ in 0..<100 {
            if p.animationDiagnostics["gestureHasPresented"] as? Bool == true { break }
            try await Task.sleep(for:.milliseconds(2))
        }
        XCTAssertGreaterThan(p.panel?.alphaValue ?? 0,0)
        latest.phase = .ended; latest.terminalReceivedTime = ProcessInfo.processInfo.systemUptime
        try await Task.sleep(for:.milliseconds(35))
        XCTAssertEqual(p.animationDiagnostics["gestureReleasePath"] as? String,"openingMomentum","Raw lift must hand off momentum before mailbox delivery")
        XCTAssertTrue(p.trackGesture(latest,at:anchor,on:screen,style:style),"The later terminal must be acknowledged without a second release")
        try await waitForRest(p)
        XCTAssertEqual(settled,1); XCTAssertEqual(p.panel?.alphaValue,1)
        try await p.stop()
    }

    @MainActor func testNewContactGenerationWaitsForOldTerminalWithoutInvalidatingNewInput() async throws {
        guard ProcessInfo.processInfo.environment["TASKBAR_FIRST_DISPLAY_TESTS"] == "1" else { throw XCTSkip("Owned native opt-in") }
        _ = NSApplication.shared
        guard !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else { throw XCTSkip("Scaling requires Reduce Motion off") }
        let screen = try XCTUnwrap(NSScreen.main), style = TaskbarStyle(renderingMode:.normal)
        let anchor = NSRect(x:screen.visibleFrame.midX,y:screen.visibleFrame.minY+30,width:36,height:32)
        for duringPreparation in [false,true] {
            let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            let p = ShelfPortal(directory:dir,usesGenie:false,catalogueProvider:ApplicationIndex(directory:dir,roots:[]))
            p.configure(.init(),alignment:.center,animation:.scale,style:style); p.start()
            let source = ShelfTrackpadSource(acceptingFrames:true)
            defer { source.stop() }
            func feed(_ scale: Double, count: Int, time: Double) throws {
                let points = [(-0.22,-0.20),(0.22,-0.20),(-0.22,0.20),(0.22,0.20)]
                let contacts = Array(points.enumerated().map { ShelfPinchContact(id:$0.offset,x:0.5+$0.element.0*scale,y:0.5+$0.element.1*scale) }.prefix(count))
                let epoch = try XCTUnwrap(source.beginCallback())
                source.receive(device:1,contacts:contacts,time:time,expectedGeneration:epoch); source.endCallback()
            }
            try feed(1,count:4,time:0); try feed(0.7,count:4,time:0.04)
            let admitted = source.presentationSnapshot()
            XCTAssertEqual(admitted.direction,.inward); XCTAssertTrue(admitted.ownsGesture)
            var interruptions = 0, settled = 0, retired = false
            var terminal: ShelfPinchSnapshot?, nextToken: UInt?
            func retire() throws {
                try feed(0.7,count:0,time:0.05); terminal = source.presentationSnapshot()
                try feed(1,count:1,time:0.06); nextToken = source.presentationSnapshot().token; retired = true
            }
            p.onGestureInterruption = { interruptions += 1 }
            p.onGestureSettled = { _ in settled += 1 }
            XCTAssertTrue(p.trackGesture(admitted,at:anchor,on:screen,style:style,latestSample:{
                if duringPreparation && !retired { do { try retire() } catch { XCTFail("Cannot advance raw fixture: \(error)") } }
                let pose = source.presentationSnapshot()
                return pose.token == admitted.token ? pose : nil
            }))
            if duringPreparation {
                XCTAssertEqual(p.panel?.alphaValue,0)
            } else {
                for _ in 0..<100 {
                    if p.animationDiagnostics["gestureHasPresented"] as? Bool == true { break }
                    try await Task.sleep(for:.milliseconds(2))
                }
                try retire()
            }
            let q = p.animationDiagnostics["gestureProgress"] as? Double
            XCTAssertNotEqual(try XCTUnwrap(nextToken),admitted.token)
            try await Task.sleep(for:.milliseconds(35))
            XCTAssertTrue(p.intent.wantsVisible); XCTAssertEqual(settled,0); XCTAssertEqual(interruptions,0)
            XCTAssertEqual(p.animationDiagnostics["gestureProgress"] as? Double,q,"Unavailable old input must freeze, not chase its target")
            XCTAssertTrue(p.trackGesture(try XCTUnwrap(terminal),at:anchor,on:screen,style:style))
            try await waitForRest(p)
            XCTAssertEqual(settled,1); XCTAssertEqual(interruptions,0)
            XCTAssertTrue(source.accepts(try XCTUnwrap(nextToken)))
            try await p.stop()
        }
    }

    @MainActor func testOutsideDismissalDuringVisibleSpreadKeepsExternalKeyWindow() async throws {
        guard ProcessInfo.processInfo.environment["TASKBAR_FIRST_DISPLAY_TESTS"] == "1" else { throw XCTSkip("Owned native opt-in") }
        _ = NSApplication.shared
        let screen = try XCTUnwrap(NSScreen.main), style = TaskbarStyle(renderingMode:.normal)
        let anchor = NSRect(x:screen.visibleFrame.midX,y:screen.visibleFrame.minY+30,width:36,height:32)
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let p = ShelfPortal(directory:dir,usesGenie:false,catalogueProvider:ApplicationIndex(directory:dir,roots:[]))
        p.configure(.init(),alignment:.center,animation:.scale,style:style); p.start()
        XCTAssertTrue(p.trackGesture(.init(token:1,direction:.inward,ownsGesture:true,amount:1,phase:.ended),at:anchor,on:screen,style:style))
        try await waitForRest(p)
        XCTAssertTrue(p.trackGesture(.init(token:2,direction:.outward,ownsGesture:true,amount:0.2,phase:.tracking),at:anchor,on:screen,style:style))
        let other = ShelfPanel(contentRect:NSRect(x:40,y:40,width:100,height:100),styleMask:[.borderless,.nonactivatingPanel],backing:.buffered,defer:false)
        other.isReleasedWhenClosed = false; other.becomesKeyOnlyIfNeeded = false
        other.orderFrontRegardless(); other.makeKey()
        defer { other.orderOut(nil); other.close() }
        XCTAssertTrue(NSApp.keyWindow === other)
        p.dismiss(.outsideInteraction)
        XCTAssertTrue(NSApp.keyWindow === other)
        try await Task.sleep(for:.milliseconds(80))
        XCTAssertTrue(NSApp.keyWindow === other)
        try await p.stop()
    }

    @MainActor func testFreshOpeningBeginsNearEightyFivePercentOnItsFirstDisplayPulse() async throws {
        guard ProcessInfo.processInfo.environment["TASKBAR_FIRST_DISPLAY_TESTS"] == "1" else {
            throw XCTSkip("Owned native first-display regression opt-in")
        }
        _ = NSApplication.shared
        guard !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else { throw XCTSkip("Scaling requires Reduce Motion off") }
        let screen = try XCTUnwrap(NSScreen.main)
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at:dir,withIntermediateDirectories:true)
        let trace = dir.appendingPathComponent("callbacks.jsonl")
        try JSONSerialization.data(withJSONObject:["output":trace.path]).write(to:dir.appendingPathComponent("gesture-callback-trace.json"))
        let p = ShelfPortal(directory:dir,proof:true,usesGenie:false,catalogueProvider:ApplicationIndex(directory:dir,roots:[]))
        let style = TaskbarStyle(renderingMode:.normal)
        p.configure(.init(),alignment:.center,animation:.scale,style:style); p.start()
        let anchor = NSRect(x:screen.visibleFrame.midX,y:screen.visibleFrame.minY+30,width:36,height:32)
        let sample = ShelfPinchSnapshot(token:1,direction:.inward,ownsGesture:true,amount:0.6,velocity:8,phase:.tracking,rawAmount:0.6,rawVelocity:8)
        let start = CACurrentMediaTime()
        XCTAssertTrue(p.trackGesture(sample,at:anchor,on:screen,style:style,latestSample:{ sample }))
        let preparation = CACurrentMediaTime()-start
        try await Task.sleep(for:.milliseconds(180))
        try await p.stop()
        try Data().write(to:dir.appendingPathComponent("STOP"))
        try await Task.sleep(for:.milliseconds(80))
        let rows = try String(contentsOf:trace).split(separator:"\n").map {
            try JSONSerialization.jsonObject(with:Data($0.utf8)) as! [String:Any]
        }
        let first = try XCTUnwrap(rows.first { $0["event"] as? String == "gestureDisplaySubmitted" && ($0["alpha"] as? Double ?? 0) > 0 })
        print("FIRST_DISPLAY preparation=\(preparation) first=\(first) trace=\(trace.path)")
        XCTAssertGreaterThanOrEqual(0.92+0.08*(try XCTUnwrap(first["q"] as? Double)),0.85)
        XCTAssertLessThan(0.92+0.08*(try XCTUnwrap(first["q"] as? Double)),0.88)
        let qBefore = try XCTUnwrap(first["qBefore"] as? Double)
        let step = min(try XCTUnwrap(first["step"] as? Double),1.0/30)
        XCTAssertLessThanOrEqual(qBefore,1)
        XCTAssertLessThanOrEqual((first["q"] as? Double ?? 0)-qBefore,ShelfGesturePlayback.maximumDisplayedTrackingRate*min(step,1.0/120)+1e-8)
        XCTAssertLessThan(try XCTUnwrap(first["q"] as? Double),try XCTUnwrap(first["requested"] as? Double),"The first frame must not jump to the overpull target")
        XCTAssertLessThanOrEqual(try XCTUnwrap(first["alpha"] as? Double),ShelfGesturePlayback.maximumDisplayedTrackingRate*step+1e-8)
    }
}
