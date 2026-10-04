import XCTest
import AppKit
import ServiceManagement
@testable import MacTaskbar

@MainActor final class LoginLaunchTests: XCTestCase {
    private final class Backend: LoginLaunchBackend {
        var state: SMAppService.Status = .notRegistered
        var registrationResult: SMAppService.Status = .enabled
        var failure = false
        var stateOnFailure: SMAppService.Status?
        var registrations = 0, removals = 0, settingsOpened = 0
        func register() throws { registrations += 1; if failure { if let stateOnFailure { state = stateOnFailure }; throw NSError(domain:"fixture",code:1) }; state = registrationResult }
        func unregister() throws { removals += 1; if failure { throw NSError(domain:"fixture",code:2) }; state = .notRegistered }
        func openSettings() { settingsOpened += 1 }
    }
    func testNoStartupRegistrationAndExternalChangesAreAuthoritative() {
        let backend = Backend(), service = LoginLaunchService(backend:Backend())
        XCTAssertFalse(service.enabled)
        let actual = LoginLaunchService(backend:backend)
        actual.refresh(); XCTAssertEqual(backend.registrations,0)
        actual.setEnabled(true); XCTAssertTrue(actual.enabled)
        backend.state = .notRegistered; actual.refresh()
        XCTAssertFalse(actual.enabled); XCTAssertEqual(actual.status,"Off")
        XCTAssertEqual(backend.registrations,1,"External disable must not be overwritten")
        backend.state = .enabled; actual.refresh(); XCTAssertTrue(actual.enabled)
        actual.setEnabled(false); XCTAssertFalse(actual.enabled); XCTAssertEqual(backend.removals,1)
    }
    func testPendingApprovalIsNotSuccessfulAutomaticLaunchAndDoesNotReregister() {
        let backend = Backend(); backend.registrationResult = .requiresApproval
        let service = LoginLaunchService(backend:backend)
        service.setEnabled(true); XCTAssertTrue(service.enabled); XCTAssertTrue(service.needsApproval)
        XCTAssertTrue(service.status.contains("Approval required"))
        service.setEnabled(true); service.refresh(); XCTAssertEqual(backend.registrations,1)
        service.openSettings(); XCTAssertEqual(backend.settingsOpened,1)
        backend.state = .enabled; service.refresh(); XCTAssertFalse(service.needsApproval)
        service.setEnabled(false); XCTAssertEqual(backend.removals,1)
    }
    func testFailureRetainsActualStateAndRetryIntentThenClearsOnRecovery() {
        let backend = Backend(); backend.failure = true
        let service = LoginLaunchService(backend:backend)
        service.setEnabled(true); XCTAssertFalse(service.enabled); XCTAssertNotNil(service.error); XCTAssertTrue(service.canRetry)
        backend.failure = false; service.retry(); XCTAssertTrue(service.enabled); XCTAssertNil(service.error)
        backend.failure = true; service.setEnabled(false)
        XCTAssertTrue(service.enabled,"Failed removal must not report off"); XCTAssertTrue(service.canRetry)
        backend.state = .notRegistered; service.refresh(); XCTAssertNil(service.error); XCTAssertFalse(service.canRetry)
    }
    func testThrowingRegistrationStillReportsActualApprovalOrEnabledState() {
        for result in [SMAppService.Status.requiresApproval,.enabled] {
            let backend = Backend(); backend.failure = true; backend.stateOnFailure = result
            let service = LoginLaunchService(backend:backend); service.setEnabled(true)
            XCTAssertTrue(service.enabled); XCTAssertNil(service.error)
            XCTAssertEqual(service.needsApproval,result == .requiresApproval)
            XCTAssertFalse(service.canRetry,"Approval belongs to System Settings; do not reregister")
        }
    }
    func testNotFoundBeforeFirstRegistrationIsOffAndFailureRemainsActionable() {
        let backend = Backend(); backend.state = .notFound
        let service = LoginLaunchService(backend:backend)
        XCTAssertFalse(service.enabled); XCTAssertEqual(service.status,"Off — no login registration found.")
        backend.failure = true; service.setEnabled(true)
        XCTAssertEqual(service.state,.notFound); XCTAssertNotNil(service.error); XCTAssertTrue(service.canRetry)
        backend.failure = false; service.retry()
        XCTAssertEqual(service.state,.enabled); XCTAssertTrue(service.enabled)
        service.setEnabled(false); XCTAssertEqual(service.state,.notRegistered); XCTAssertEqual(service.status,"Off")
    }
    func testIsolatedSessionCannotRegisterOrOpenSystemSettings() {
        let backend = Backend(); backend.state = .enabled
        let service = LoginLaunchService(allowed:false,backend:backend)
        service.setEnabled(true); service.setEnabled(false); service.openSettings()
        XCTAssertFalse(service.enabled); XCTAssertEqual(backend.registrations,0); XCTAssertEqual(backend.removals,0); XCTAssertEqual(backend.settingsOpened,0)
    }
    func testGeneralStatusPublishesDisplayTopologyCountChanges() throws {
        _ = NSApplication.shared
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let suite = "app.mactaskbar.login-status-test."+UUID().uuidString
        let c = TaskbarController(stateDirectory:directory,e2e:false,settingsSuite:suite,shelfProof:true)
        defer { c.settings.defaults.removePersistentDomain(forName:suite); try? FileManager.default.removeItem(at:directory) }
        let model = SettingsPanelModel(settings:c.settings,controller:c)
        model.refresh(); let revision = model.revision
        c.displays = [try XCTUnwrap(DisplayState.read().first)]
        model.refresh(); XCTAssertGreaterThan(model.revision,revision)
    }
    func testDisabledShortcutRestorationStillNeedsGeneralRecovery() throws {
        final class HotKey: ShelfSystemHotKeyControlling {
            var state = ShelfSystemHotKeyState(keyCode:87,modifiers:UInt64(NSEvent.ModifierFlags([.command,.control,.option,.shift]).rawValue),enabled:true)
            var writesSucceed = true
            func read() -> ShelfSystemHotKeyState? { state }
            func setEnabled(_ enabled: Bool) -> Bool {
                guard writesSucceed else { return false }; state = .init(keyCode:state.keyCode,modifiers:state.modifiers,enabled:enabled); return true
            }
        }
        _ = NSApplication.shared
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let suite = "app.mactaskbar.restore-summary-test."+UUID().uuidString, control = HotKey()
        let shortcut = ShelfGlobalShortcut(directory:directory,allowSystemOverride:true,control:control)
        defer { control.writesSucceed = true; shortcut.stop(); try? FileManager.default.removeItem(at:directory) }
        shortcut.configure(enabled:true,shortcut:.init(keyCode:control.state.keyCode,modifiers:control.state.modifiers,keyName:"Keypad 5"))
        XCTAssertTrue(shortcut.registered)
        shortcut.pauseForRecording(); XCTAssertFalse(shortcut.restorationRequired,"Recording intentionally retains the lease")
        control.writesSucceed = false; shortcut.configure(enabled:false,shortcut:nil)
        XCTAssertTrue(shortcut.restorationRequired)
        let c = TaskbarController(stateDirectory:directory,e2e:false,settingsSuite:suite,shelfProof:true,globalShortcutService:shortcut)
        defer { c.settings.defaults.removePersistentDomain(forName:suite) }
        XCTAssertFalse(c.settings.shelfShortcutEnabled)
        let model = SettingsPanelModel(settings:c.settings,controller:c)
        XCTAssertTrue(model.shortcutNeedsRecovery); XCTAssertEqual(model.runningSummary,"Running — attention needed")
        control.writesSucceed = true; shortcut.configure(enabled:false,shortcut:nil)
        XCTAssertFalse(shortcut.restorationRequired); XCTAssertFalse(model.shortcutNeedsRecovery)
    }
    func testLoginAppleEventAndPermissionStartupPolicy() {
        let event = NSAppleEventDescriptor(eventClass:AEEventClass(kCoreEventClass),eventID:AEEventID(kAEOpenApplication),targetDescriptor:nil,returnID:AEReturnID(kAutoGenerateReturnID),transactionID:AETransactionID(kAnyTransactionID))
        XCTAssertFalse(LaunchOrigin.isLoginEvent(event)); XCTAssertFalse(LaunchOrigin.isLoginEvent(nil))
        event.setParam(NSAppleEventDescriptor(enumCode:OSType(keyAELaunchedAsLogInItem)),forKeyword:AEKeyword(keyAEPropData))
        XCTAssertTrue(LaunchOrigin.isLoginEvent(event))
        XCTAssertFalse(LaunchOrigin.shouldShowPermissionSettings(accessibility:false,isolated:false,atLogin:true))
        XCTAssertTrue(LaunchOrigin.shouldShowPermissionSettings(accessibility:false,isolated:false,atLogin:false))
        XCTAssertFalse(LaunchOrigin.shouldShowPermissionSettings(accessibility:false,isolated:true,atLogin:false))
    }
}
