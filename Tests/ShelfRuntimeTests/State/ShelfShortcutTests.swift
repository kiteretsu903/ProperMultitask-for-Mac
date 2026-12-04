import XCTest
import AppKit
import Carbon
import TaskbarCore
@testable import MacTaskbar

final class SystemHotKeyFixture: ShelfSystemHotKeyControlling {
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
        XCTAssertEqual(settings.shelfShortcut,.defaultBinding)
        settings.defaults.set(Data("bad".utf8),forKey:"shelfShortcut")
        XCTAssertNil(settings.shelfShortcut)
        let key = ShelfShortcut(keyCode:49,modifiers:UInt64(NSEvent.ModifierFlags([.command,.shift]).rawValue),keyName:"Space")
        settings.shelfShortcut = key; XCTAssertEqual(settings.shelfShortcut,key)
        XCTAssertEqual(key.title,"⇧⌘Space"); XCTAssertEqual(key.carbonModifiers,UInt32(cmdKey|shiftKey))
        XCTAssertFalse(ShelfShortcut(keyCode:0,modifiers:0,keyName:"A").valid)
    }
    func testShortcutBindingsRoundTrip() throws {
        let defaultBinding = ShelfShortcut.defaultBinding
        XCTAssertEqual(try JSONDecoder().decode(ShelfShortcut.self,from:JSONEncoder().encode(defaultBinding)),defaultBinding)
        let custom=ShelfShortcut(keyCode:0,modifiers:UInt64(NSEvent.ModifierFlags([.command,.shift]).rawValue),keyName:"A")
        XCTAssertTrue(custom.valid)
        XCTAssertEqual(try JSONDecoder().decode(ShelfShortcut.self,from:JSONEncoder().encode(custom)),custom)
    }
    func testRecorderAcceptsFunctionKeyAndCombinationAndRejectsUnmodifiedLetter() throws {
        _=NSApplication.shared
        let window = NSWindow(contentRect:NSRect(x:100,y:100,width:240,height:80),styleMask:.titled,backing:.buffered,defer:false)
        window.isReleasedWhenClosed = false
        let button = ShelfShortcutRecordingControl(frame:NSRect(x:10,y:10,width:200,height:28))
        window.contentView?.addSubview(button); window.makeKeyAndOrderFront(nil)
        defer { window.orderOut(nil); window.contentView = nil }
        var received: [ShelfShortcut]=[]; button.changed={ received.append($0) }
        func record(_ code: UInt16, _ flags: NSEvent.ModifierFlags) throws {
            button.beginRecording()
            button.keyDown(with:try XCTUnwrap(NSEvent.keyEvent(with:.keyDown,location:.zero,modifierFlags:flags,timestamp:0,windowNumber:0,context:nil,characters:"",charactersIgnoringModifiers:"",isARepeat:false,keyCode:code)))
        }
        try record(118,[]); XCTAssertEqual(received.last,.defaultBinding)
        try record(0,[.command,.shift]); XCTAssertEqual(received.last?.title,"⇧⌘A")
        let count=received.count
        try record(0,[]); XCTAssertEqual(received.count,count); XCTAssertTrue(button.recording)
        try record(53,[]); XCTAssertFalse(button.recording)
    }
    func testDisabledRecorderCannotStartAndDisablingStopsRecording() {
        _ = NSApplication.shared
        let window = NSWindow(contentRect:NSRect(x:100,y:100,width:240,height:80),styleMask:.titled,backing:.buffered,defer:false)
        window.isReleasedWhenClosed = false
        let control = ShelfShortcutRecordingControl(frame:NSRect(x:10,y:10,width:200,height:28))
        window.contentView?.addSubview(control)
        defer { window.orderOut(nil); window.contentView = nil }
        var transitions: [Bool] = []; control.recordingChanged = { transitions.append($0) }
        control.isEnabled = false; control.beginRecording()
        XCTAssertFalse(control.recording); XCTAssertTrue(transitions.isEmpty)
        control.isEnabled = true; control.beginRecording(); XCTAssertTrue(control.recording)
        control.isEnabled = false
        XCTAssertFalse(control.recording); XCTAssertEqual(transitions,[true,false])
    }
    func testBridgeValueAndDisabledUpdatesCannotEndANewerRecording() async throws {
        _ = NSApplication.shared
        let window = NSWindow(contentRect:NSRect(x:100,y:100,width:240,height:80),styleMask:.titled,backing:.buffered,defer:false)
        window.isReleasedWhenClosed = false
        let control = ShelfShortcutRecordingControl(frame:NSRect(x:10,y:10,width:200,height:28))
        window.contentView?.addSubview(control)
        defer { window.orderOut(nil); window.contentView = nil }
        var staleResume = false, transitions: [Bool] = []
        control.recordingChanged = { [weak control] value in
            transitions.append(value)
            if !value && control?.recording == true { staleResume = true }
        }
        control.beginRecording()
        let key = ShelfShortcut(keyCode:8,modifiers:UInt64(NSEvent.ModifierFlags.command.rawValue),keyName:"C")
        control.synchronize(value:key,enabled:true)
        XCTAssertTrue(control.recording); XCTAssertEqual(control.value,key)
        control.synchronize(value:key,enabled:false)
        XCTAssertFalse(control.recording)
        await Task.yield(); try await Task.sleep(for:.milliseconds(10))
        XCTAssertEqual(transitions,[true,false])
        control.synchronize(value:key,enabled:true); control.beginRecording()
        control.synchronize(value:key,enabled:false)
        control.synchronize(value:key,enabled:true); control.beginRecording()
        await Task.yield(); try await Task.sleep(for:.milliseconds(10))
        XCTAssertTrue(control.recording); XCTAssertFalse(staleResume)
        control.keyDown(with:try XCTUnwrap(NSEvent.keyEvent(with:.keyDown,location:.zero,modifierFlags:[],timestamp:0,
            windowNumber:window.windowNumber,context:nil,characters:"",charactersIgnoringModifiers:"",isARepeat:false,keyCode:53)))
        XCTAssertFalse(control.recording); XCTAssertFalse(staleResume)
    }
    func testRecorderInterceptsMenuCommandCombinationsThroughWindowDispatch() throws {
        _=NSApplication.shared
        let oldMenu=NSApp.mainMenu, menu=NSMenu(), edit=NSMenu(title:"Edit"), root=NSMenuItem(title:"Edit",action:nil,keyEquivalent:"")
        root.submenu=edit; menu.addItem(root)
        for (title,action,key) in [("Select All","selectAll:","a"),("Copy","copy:","c")] {
            edit.addItem(withTitle:title,action:NSSelectorFromString(action),keyEquivalent:key)
        }
        NSApp.mainMenu=menu
        let window=NSWindow(contentRect:NSRect(x:120,y:160,width:250,height:100),styleMask:.titled,backing:.buffered,defer:false)
        window.isReleasedWhenClosed=false
        let button=ShelfShortcutRecordingControl(frame:NSRect(x:20,y:20,width:190,height:30))
        window.contentView?.addSubview(button); window.makeKeyAndOrderFront(nil)
        defer { window.orderOut(nil); NSApp.mainMenu=oldMenu }
        var received:[ShelfShortcut]=[]; button.changed={ received.append($0) }
        for (code,character,flags) in [(UInt16(0),"a",NSEvent.ModifierFlags.command),(UInt16(8),"c",NSEvent.ModifierFlags.command),(UInt16(0),"A",NSEvent.ModifierFlags([.command,.shift]))] {
            button.beginRecording()
            let event=try XCTUnwrap(NSEvent.keyEvent(with:.keyDown,location:.zero,modifierFlags:flags,timestamp:0,windowNumber:window.windowNumber,context:nil,characters:character,charactersIgnoringModifiers:character,isARepeat:false,keyCode:code))
            XCTAssertTrue(window.firstResponder === button)
            XCTAssertTrue(window.performKeyEquivalent(with:event))
            XCTAssertFalse(button.recording); XCTAssertEqual(received.last?.keyCode,UInt32(code)); XCTAssertEqual(received.last?.modifiers,UInt64(flags.rawValue))
        }
        XCTAssertEqual(received.count,3)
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
        let button = ShelfShortcutRecordingControl(frame:NSRect(x:10,y:10,width:200,height:28))
        window.contentView?.addSubview(button)
        var transitions: [Bool] = []; button.recordingChanged = { transitions.append($0) }
        button.beginRecording(); XCTAssertTrue(button.recording)
        NotificationCenter.default.post(name:NSWindow.didResignKeyNotification,object:window)
        XCTAssertFalse(button.recording)
        button.beginRecording(); XCTAssertTrue(button.recording)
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
        let portal = ShelfPortal(directory:dir,catalogueProvider:ApplicationIndex(directory:dir,roots:[root]))
        portal.configure(.init(columns:6,rows:4,width:760,height:570),alignment:.center,animation:.scale,style:.init())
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
        canvas.search.text = "App07"; canvas.queryChanged?("App07")
        try await wait { portal.intent.query == "App07" }
        portal.dismiss(.escape); try await wait { !portal.occupied }
        portal.toggleFromShortcut(at:anchor,on:screen,style:.init())
        XCTAssertEqual(portal.intent.page,1); XCTAssertEqual(portal.intent.query,"")
        XCTAssertEqual(canvas.search.text,""); XCTAssertNotNil(canvas.search.activeEditor)
        try await wait { !portal.presentationAnimating }
        portal.toggle(at:anchor,on:screen,style:.init()); try await wait { !portal.occupied }
        portal.toggleFromShortcut(at:anchor,on:screen,style:.init())
        XCTAssertEqual(portal.intent.page,1,"Taskbar-button dismissal must remember the same browse position")
        try await portal.stop()
    }

}
