import XCTest
import AppKit
import Carbon
import TaskbarCore
@testable import MacTaskbar

private final class SystemHotKeyFixture: ShelfSystemHotKeyControlling {
    var state = ShelfSystemHotKeyState(keyCode:118,modifiers:0,enabled:true)
    var acceptsWrites = true
    var writes: [Bool] = []
    func read() -> ShelfSystemHotKeyState? { state }
    func setEnabled(_ value: Bool) -> Bool {
        writes.append(value)
        guard acceptsWrites else { return false }
        state = .init(keyCode:state.keyCode,modifiers:state.modifiers,enabled:value); return true
    }
}
@MainActor final class ShelfShortcutTests: XCTestCase {
    func directory() -> URL { FileManager.default.temporaryDirectory.appendingPathComponent("shortcut-"+UUID().uuidString) }
    func testDefaultOffAndCorruptBindingFailsClosed() {
        let suite = "app.mactaskbar.shortcut-tests."+UUID().uuidString, settings = Settings(suite:suite)
        defer { settings.defaults.removePersistentDomain(forName:suite) }
        XCTAssertFalse(settings.shelfShortcutEnabled)
        XCTAssertNotNil(settings.shelfShortcut)
        settings.defaults.set(Data("bad".utf8),forKey:"shelfShortcut")
        XCTAssertNil(settings.shelfShortcut)
        let key = ShelfShortcut(keyCode:49,modifiers:UInt64(NSEvent.ModifierFlags([.command,.shift]).rawValue),keyName:"Space")
        settings.shelfShortcut = key; XCTAssertEqual(settings.shelfShortcut,key)
        XCTAssertEqual(key.title,"⇧⌘Space"); XCTAssertEqual(key.carbonModifiers,UInt32(cmdKey|shiftKey))
        XCTAssertFalse(ShelfShortcut(keyCode:0,modifiers:0,keyName:"A").valid)
    }
    func testLegacyKeyboardBindingAndExplicitLaunchpadKindRoundTrip() throws {
        let legacy = Data(#"{"keyCode":118,"modifiers":0,"keyName":"F4"}"#.utf8)
        let decoded = try JSONDecoder().decode(ShelfShortcut.self,from:legacy)
        XCTAssertEqual(decoded.kind,.keyboard); XCTAssertEqual(decoded.title,"F4"); XCTAssertTrue(decoded.valid)
        let special = try JSONDecoder().decode(ShelfShortcut.self,from:JSONEncoder().encode(ShelfShortcut.launchpad))
        XCTAssertEqual(special,.launchpad); XCTAssertTrue(special.valid)
        XCTAssertFalse(ShelfShortcut(keyCode:118,modifiers:0,keyName:"F4",kind:.launchpad).valid)
    }
    func testNativeHIDPayloadAcceptsOnlyUnambiguousLaunchpadUsages() throws {
        typealias Create = @convention(c) (CFAllocator?,UInt64,UInt32,UInt32,UInt8,UInt32) -> Unmanaged<CFTypeRef>?
        let handle = try XCTUnwrap(dlopen("/System/Library/Frameworks/IOKit.framework/IOKit",RTLD_LAZY|RTLD_LOCAL))
        defer { dlclose(handle) }
        let symbol = try XCTUnwrap(dlsym(handle,"IOHIDEventCreateKeyboardEvent"))
        let create = unsafeBitCast(symbol,to:Create.self), decoder = ShelfLaunchpadKeyDecoder()
        XCTAssertTrue(decoder.available)
        for (page,usage,accept) in [(UInt32(0xff01),UInt32(4),true),(0x0c,0x2a2,true),(0xff01,1,false),(0xff01,2,false),(0x07,0x3d,false),(0x0c,0x2a0,false)] {
            for down in [UInt8(0),1] {
                let payload = try XCTUnwrap(create(nil,mach_absolute_time(),page,usage,down,0)?.takeRetainedValue())
                XCTAssertEqual(decoder.decodePayload(payload),accept ? down == 1 : nil,"page \(page) usage \(usage)")
            }
        }
        typealias Append = @convention(c) (CFTypeRef,CFTypeRef,UInt32) -> Void
        let append = unsafeBitCast(try XCTUnwrap(dlsym(handle,"IOHIDEventAppendEvent")),to:Append.self)
        let mappedF4 = try XCTUnwrap(create(nil,mach_absolute_time(),7,0x3d,1,0)?.takeRetainedValue())
        let originalLaunchpad = try XCTUnwrap(create(nil,mach_absolute_time(),0xff01,4,1,0)?.takeRetainedValue())
        append(mappedF4,originalLaunchpad,0)
        XCTAssertNil(decoder.decodePayload(mappedF4),"A remapping-history child must not override the effective keyboard usage")
        let ordinary = try XCTUnwrap(CGEvent(keyboardEventSource:nil,virtualKey:118,keyDown:true))
        XCTAssertNil(decoder.decode(ordinary))
    }
    func testPhysicalKeyCaptureRepeatsAndDisabledOwnedRelease() throws {
        let capture = ShelfLaunchpadKeyCapture()
        guard capture.start() else { throw XCTSkip("Physical-key capture requires trusted native event taps") }
        defer { capture.stop() }
        var count=0; capture.trigger={ count += 1 }
        XCTAssertFalse(capture.receiveKey(down:true,modifiers:UInt64(NSEvent.ModifierFlags.command.rawValue)))
        XCTAssertFalse(capture.receiveKey(down:true)); XCTAssertFalse(capture.receiveKey(down:false)); XCTAssertEqual(count,0)
        XCTAssertTrue(capture.receiveKey(down:true)); XCTAssertTrue(capture.receiveKey(down:true)); XCTAssertEqual(count,1)
        capture.stop(); XCTAssertFalse(capture.active)
        XCTAssertTrue(capture.receiveKey(down:false)); XCTAssertFalse(capture.receiveKey(down:true)); XCTAssertEqual(count,1)
    }
    func testRetiredSpecialTapFailureCannotClearCurrentCarbonBinding() throws {
        _ = NSApplication.shared
        let dir=directory(), capture=ShelfLaunchpadKeyCapture()
        defer { try? FileManager.default.removeItem(at:dir) }
        let service=ShelfGlobalShortcut(directory:dir,allowSystemOverride:false,launchpadCapture:capture)
        defer { service.stop() }
        service.configure(enabled:true,shortcut:.launchpad)
        let custom=ShelfShortcut(keyCode:84,modifiers:UInt64(NSEvent.ModifierFlags([.command,.control,.option,.shift]).rawValue),keyName:"Keypad 2")
        service.configure(enabled:true,shortcut:custom); XCTAssertTrue(service.registered,service.status)
        capture.failed?(); XCTAssertTrue(service.registered); XCTAssertEqual(service.shortcut,custom)
    }
    func testTakeoverPersistsBeforeDisablingAndRestoresOnQuitOrRestart() throws {
        let dir = directory(), fixture = SystemHotKeyFixture(), lease = ShelfSystemHotKeyLease(directory:dir,control:fixture)
        defer { try? FileManager.default.removeItem(at:dir) }
        try lease.acquire(.init(keyCode:118,modifiers:0,keyName:"F4"),allowed:true)
        XCTAssertTrue(lease.pending); XCTAssertTrue(lease.owned(by:getpid())); XCTAssertFalse(fixture.state.enabled)
        let successor = ShelfSystemHotKeyLease(directory:dir,control:fixture)
        XCTAssertTrue(successor.release(expectedOwner:getpid()+1)); XCTAssertTrue(successor.pending)
        XCTAssertTrue(successor.release()); XCTAssertTrue(fixture.state.enabled); XCTAssertFalse(successor.pending)
        XCTAssertEqual(fixture.writes,[false,true])
    }
    func testRestorePreservesNewSystemBindingAndDisabledUnmatchedShortcut() throws {
        let dir = directory(), fixture = SystemHotKeyFixture(), lease = ShelfSystemHotKeyLease(directory:dir,control:fixture)
        defer { try? FileManager.default.removeItem(at:dir) }
        let key = ShelfShortcut(keyCode:118,modifiers:0,keyName:"F4")
        try lease.acquire(key,allowed:true)
        fixture.state = .init(keyCode:120,modifiers:0,enabled:false)
        XCTAssertTrue(lease.release()); XCTAssertFalse(fixture.state.enabled); XCTAssertEqual(fixture.writes,[false])
        try lease.acquire(key,allowed:true); XCTAssertFalse(lease.pending)
        fixture.state = .init(keyCode:118,modifiers:0,enabled:false)
        try lease.acquire(key,allowed:true); XCTAssertFalse(lease.pending)
    }
    func testFailedTakeoverAndProofDoNotClaimSuccessfulOverride() throws {
        let dir = directory(), fixture = SystemHotKeyFixture(), lease = ShelfSystemHotKeyLease(directory:dir,control:fixture)
        defer { try? FileManager.default.removeItem(at:dir) }
        let key = ShelfShortcut(keyCode:118,modifiers:0,keyName:"F4")
        XCTAssertThrowsError(try lease.acquire(key,allowed:false)); XCTAssertTrue(fixture.writes.isEmpty)
        fixture.acceptsWrites = false
        XCTAssertThrowsError(try lease.acquire(key,allowed:true)); XCTAssertTrue(fixture.state.enabled); XCTAssertFalse(lease.pending)
    }
    func testRealExclusiveRegistrationConflictReleaseAndRepeatLatch() throws {
        _ = NSApplication.shared
        let aDir = directory(), bDir = directory()
        defer { try? FileManager.default.removeItem(at:aDir); try? FileManager.default.removeItem(at:bDir) }
        let a = ShelfGlobalShortcut(directory:aDir,allowSystemOverride:false), b = ShelfGlobalShortcut(directory:bDir,allowSystemOverride:false)
        defer { a.stop(); b.stop() }
        let value = ShelfShortcut(keyCode:87,modifiers:UInt64(NSEvent.ModifierFlags([.command,.control,.option,.shift]).rawValue),keyName:"Keypad 5")
        a.configure(enabled:true,shortcut:value); XCTAssertTrue(a.registered,a.status)
        b.configure(enabled:true,shortcut:value); XCTAssertFalse(b.registered); XCTAssertTrue(b.status.contains("unavailable"))
        var count = 0; a.trigger = { count += 1 }
        a.receive(kind:UInt32(kEventHotKeyPressed)); a.receive(kind:UInt32(kEventHotKeyPressed)); XCTAssertEqual(count,1)
        a.receive(kind:UInt32(kEventHotKeyReleased)); a.receive(kind:UInt32(kEventHotKeyPressed)); XCTAssertEqual(count,2)
        a.pause(); XCTAssertFalse(a.registered); a.receive(kind:UInt32(kEventHotKeyPressed)); XCTAssertEqual(count,2)
        b.configure(enabled:true,shortcut:value); XCTAssertTrue(b.registered,b.status)
        b.configure(enabled:false,shortcut:value); XCTAssertEqual(b.status,"Off"); XCTAssertFalse(b.registered)
    }
    func testRecordingRetainsSystemLeaseAndCancelRestoresRegistration() throws {
        let dir = directory(), fixture = SystemHotKeyFixture()
        defer { try? FileManager.default.removeItem(at:dir) }
        let key = ShelfShortcut(keyCode:87,modifiers:UInt64(NSEvent.ModifierFlags([.command,.control,.option,.shift]).rawValue),keyName:"Keypad 5")
        fixture.state = .init(keyCode:key.keyCode,modifiers:key.modifiers,enabled:true)
        let service = ShelfGlobalShortcut(directory:dir,allowSystemOverride:true,control:fixture)
        defer { service.stop() }
        service.configure(enabled:true,shortcut:key); XCTAssertTrue(service.registered,service.status)
        XCTAssertFalse(fixture.state.enabled)
        service.pauseForRecording(); XCTAssertFalse(service.registered); XCTAssertFalse(fixture.state.enabled)
        XCTAssertTrue(ShelfSystemHotKeyLease(directory:dir,control:fixture).pending)
        service.configure(enabled:true,shortcut:key); XCTAssertTrue(service.registered,service.status)
        XCTAssertFalse(fixture.state.enabled)
        service.stop(); XCTAssertTrue(fixture.state.enabled)
    }
    func testRecorderCancelsOnRetainedWindowOrApplicationDeactivation() {
        _ = NSApplication.shared
        let window = NSWindow(contentRect:NSRect(x:100,y:100,width:260,height:80),styleMask:[.titled,.closable],backing:.buffered,defer:false)
        window.isReleasedWhenClosed = false
        let button = ShelfShortcutRecordButton(frame:NSRect(x:10,y:10,width:200,height:28))
        window.contentView?.addSubview(button)
        var transitions: [Bool] = []; button.recordingChanged = { transitions.append($0) }
        button.performClick(nil); XCTAssertTrue(button.recording)
        NotificationCenter.default.post(name:NSWindow.didResignKeyNotification,object:window)
        XCTAssertFalse(button.recording)
        button.performClick(nil); XCTAssertTrue(button.recording)
        NotificationCenter.default.post(name:NSApplication.didResignActiveNotification,object:NSApp)
        XCTAssertFalse(button.recording); XCTAssertEqual(transitions,[true,false,true,false])
        button.removeFromSuperview(); window.close()
    }

    func testDisplayWakeMixedSessionSuspensionAndShutdownCannotReenableEarly() {
        let dir = directory(), suite = "app.mactaskbar.shortcut-lifecycle."+UUID().uuidString
        let controller = TaskbarController(stateDirectory:dir,e2e:false,settingsSuite:suite,shelfProof:true)
        defer { controller.stopOpeningInputs(); controller.settings.defaults.removePersistentDomain(forName:suite); try? FileManager.default.removeItem(at:dir) }
        let key = ShelfShortcut(keyCode:87,modifiers:UInt64(NSEvent.ModifierFlags([.command,.control,.option,.shift]).rawValue),keyName:"Keypad 5")
        controller.settings.shelfShortcut = key; controller.settings.shelfShortcutEnabled = true
        controller.resumeOpeningInputs(); XCTAssertTrue(controller.globalShortcut.registered)
        controller.suspendOpeningInputs(NSWorkspace.screensDidSleepNotification); XCTAssertFalse(controller.globalShortcut.registered)
        controller.retryOpeningShortcut(); XCTAssertFalse(controller.globalShortcut.registered); XCTAssertFalse(controller.canRetryOpeningShortcut)
        controller.resumeOpeningInputs(NSWorkspace.screensDidSleepNotification); XCTAssertTrue(controller.globalShortcut.registered)
        controller.suspendOpeningInputs(NSWorkspace.sessionDidResignActiveNotification)
        controller.suspendOpeningInputs(NSWorkspace.willSleepNotification)
        controller.resumeOpeningInputs(NSWorkspace.willSleepNotification); XCTAssertFalse(controller.globalShortcut.registered)
        controller.resumeOpeningInputs(NSWorkspace.sessionDidResignActiveNotification); XCTAssertTrue(controller.globalShortcut.registered)
        controller.stopOpeningInputs(); controller.recordOpeningShortcut(false)
        controller.retryOpeningShortcut(); XCTAssertFalse(controller.globalShortcut.registered)
        controller.resumeOpeningInputs(NSWorkspace.screensDidSleepNotification); XCTAssertFalse(controller.globalShortcut.registered)
        controller.resumeOpeningInputs(); XCTAssertTrue(controller.globalShortcut.registered)
    }
    func testShortcutReopeningKeepsPageClearsSearchAndFocusesNativeEditor() async throws {
        _ = NSApplication.shared
        guard let screen = NSScreen.screens.first else { throw XCTSkip("A real macOS display is required") }
        let dir = directory(), root = dir.appendingPathComponent("Apps")
        defer { try? FileManager.default.removeItem(at:dir) }
        for index in 0..<44 {
            let bundle = root.appendingPathComponent("App\(index).app/Contents")
            try FileManager.default.createDirectory(at:bundle.appendingPathComponent("MacOS"),withIntermediateDirectories:true)
            let info: [String:Any] = ["CFBundleIdentifier":"test.shortcut.\(index)","CFBundleName":String(format:"App%02d",index),"CFBundlePackageType":"APPL","CFBundleExecutable":"fixture"]
            try PropertyListSerialization.data(fromPropertyList:info,format:.xml,options:0).write(to:bundle.appendingPathComponent("Info.plist"))
            let executable = bundle.appendingPathComponent("MacOS/fixture")
            try Data("#!/bin/sh\nexit 0\n".utf8).write(to:executable)
            try FileManager.default.setAttributes([.posixPermissions:0o755],ofItemAtPath:executable.path)
        }
        var home = ShelfArrangement(root:(0..<44).map { "test.shortcut.\($0)" })
        home.applePresetVersion = 1
        try JSONEncoder().encode(home).write(to:dir.appendingPathComponent("launcher-layout.json"))
        let portal = ShelfPortal(directory:dir,usesGenie:false,catalogueProvider:ApplicationIndex(directory:dir,roots:[root]))
        portal.configure(.init(columns:6,rows:4,width:760,height:570),alignment:.center,style:.init())
        portal.start()
        func wait(_ condition: () -> Bool) async throws {
            let deadline = Date().addingTimeInterval(6)
            while !condition() && Date() < deadline { try await Task.sleep(for:.milliseconds(20)) }
            XCTAssertTrue(condition())
        }
        try await wait { portal.categoryControlsReady }
        XCTAssertEqual(portal.categoryApplications.count,44)
        let anchor = NSRect(x:screen.visibleFrame.midX,y:screen.visibleFrame.minY+5,width:36,height:32)
        portal.toggle(at:anchor,on:screen,style:.init()); try await wait { !portal.presentationAnimating }
        let canvas = try XCTUnwrap(portal.canvas)
        canvas.navigate?(1); try await wait { portal.intent.page == 1 }
        canvas.search.stringValue = "App07"; canvas.queryChanged?("App07")
        try await wait { portal.intent.query == "App07" }
        portal.dismiss(.escape); try await wait { !portal.occupied }
        portal.toggleFromShortcut(at:anchor,on:screen,style:.init())
        XCTAssertEqual(portal.intent.page,1); XCTAssertEqual(portal.intent.query,"")
        XCTAssertEqual(canvas.search.stringValue,""); XCTAssertNotNil(canvas.search.currentEditor())
        try await wait { !portal.presentationAnimating }
        portal.toggle(at:anchor,on:screen,style:.init()); try await wait { !portal.occupied }
        portal.toggleFromShortcut(at:anchor,on:screen,style:.init())
        XCTAssertEqual(portal.intent.page,1,"Taskbar-button dismissal must remember the same browse position")
        try await portal.stop()
    }

}
