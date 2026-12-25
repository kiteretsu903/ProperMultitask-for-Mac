import AppKit
import SwiftUI
import ApplicationServices
import TaskbarCore

let arguments = CommandLine.arguments
if arguments.contains("--help") || arguments.contains("-h") {
    print(RuntimeProofArguments.helpText.trimmingCharacters(in: .whitespacesAndNewlines))
    exit(0)
}
let shelfProof = arguments.contains("--shelf-proof")
let normalDirectory = FileManager.default.urls(for: .applicationSupportDirectory,in: .userDomainMask)[0].appendingPathComponent("MacTaskbar")
let workAreaProofPID: Int32?
do {
    workAreaProofPID = try RuntimeProofArguments.validate(arguments,normalDirectory: normalDirectory,currentBundleIdentifier:Bundle.main.bundleIdentifier) {
        NSRunningApplication(processIdentifier: $0)?.bundleIdentifier
    }
} catch { print(error.localizedDescription); exit(2) }
let directory = RuntimeProofArguments.argumentValue("--state-dir", in: arguments).map { URL(fileURLWithPath: $0) } ?? normalDirectory
if let parent = RuntimeProofArguments.argumentValue("--watchdog", in: arguments).flatMap(Int32.init) {
    ShortcutRecovery.watchdog(parent: parent,directory: directory)
    exit(0)
}
let instanceLock: TaskbarInstanceLock
do { instanceLock = try TaskbarInstanceLock(directory: directory) }
catch { print("ProperTaskbar could not take ownership of this state directory: \(error.localizedDescription)"); exit(1) }

@MainActor final class ApplicationDelegate: NSObject, NSApplicationDelegate {
    static let statusBarVisibility = StatusMenuBarVisibility()
    static let statusBarModel = StatusMenuBarModel()
    var controller: TaskbarController!
    var terminating = false
    func applicationDidFinishLaunching(_ notification: Notification) {
        let isE2E = arguments.contains("--e2e")
        controller = TaskbarController(stateDirectory: directory,e2e: isE2E,
            settingsSuite: shelfProof ? "app.mactaskbar.shelf-proof."+UUID().uuidString : (workAreaProofPID == nil ? nil : "app.mactaskbar.work-area-proof-settings"),shelfProof: shelfProof,
            writeStatusFile: isE2E || shelfProof || workAreaProofPID != nil || arguments.contains("--status-file"),
            // Ordinary desktops own preloaded, persistent bars on every launch.
            // Auto-hide and fullscreen retain their existing visibility policies.
            shelfProofAppRoot: shelfProof ? RuntimeProofArguments.argumentValue("--shelf-proof-app-root", in: arguments).map { URL(fileURLWithPath:$0) } : nil)
        if isE2E {
            controller.service.onlyPID = -1
            controller.settings.shortcutSettings = .disabled
        }
        if shelfProof {
            controller.service.onlyPID = -1
            controller.settings.autoHideTaskbar = false
            controller.settings.keepTaskbarSpaceClear = false
            controller.settings.shortcutSettings = .disabled
        }
        // A bounded manual proof uses the production controller but only our
        // disposable fixture. Never enable corrections on the user's inventory.
        if let proofPID = workAreaProofPID {
            controller.service.onlyPID = proofPID
            controller.settings.keepTaskbarSpaceClear = true
            controller.settings.autoHideTaskbar = false
            controller.settings.shortcutSettings = .disabled
        }
        let syncStatusBar = { [weak controller] in
            guard let controller else { return }
            Self.statusBarVisibility.setInserted(controller.settings.showMenuBarIcon)
            Self.statusBarModel.update(controller.statusMenu())
        }
        controller.onStatusMenuChange = syncStatusBar
        syncStatusBar()
        let launchedAtLogin = LaunchOrigin.isLoginEvent(NSAppleEventManager.shared().currentAppleEvent)
        controller.start(launchedAtLogin: launchedAtLogin)
        if !launchedAtLogin && !isE2E && !shelfProof && workAreaProofPID == nil && controller.settings.appPanelOnlyMode {
            controller.openShelfForManualLaunch()
        }
        if shelfProof, arguments.contains("--show-shelf"), let display = controller.displays.first,
           let bar = controller.panels[display.geometry.id] {
            controller.shelf.toggle(at: controller.screenRect(bar.shelfButton),on: display.screen,style: controller.settings.style)
        }
        #if TASKBAR_E2E
        if isE2E {
            let runner = E2ERunner(controller: controller)
            controller.e2e = runner; runner.start()
        }
        #endif
    }
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        controller?.handleAppIconReopen()
        return false
    }
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        if terminating { return .terminateLater }
        terminating = true
        controller.stopOpeningInputs()
        controller.workArea.cancel()
        Task {
            do { try await controller.shelf.stop() }
            catch {
                _ = await AppDialogController.run(AppDialog(title: L10n.tr("App Panel arrangement could not be saved"), message: error.localizedDescription,
                    actions: [.init(id: 0, title: L10n.tr("Keep App Open"))]))
                terminating = false; controller.shelf.start()
                controller.resumeOpeningInputs()
                NSApp.reply(toApplicationShouldTerminate: false); return
            }
            if let stickiesError = await controller.flushStickiesForTermination() {
                let choice = await AppDialogController.run(AppDialog(title: L10n.tr("Stickies could not be saved"),
                    message: stickiesError,
                    actions: [.init(id: 0, title: L10n.tr("Keep App Open")), .init(id: 1, title: L10n.tr("Quit Without Saving"), destructive: true)]))
                if choice != .action(1) {
                    terminating = false; controller.shelf.start()
                    controller.resumeOpeningInputs()
                    NSApp.reply(toApplicationShouldTerminate: false); return
                }
            }
            controller.workArea.stop()
            controller.stopInventoryRefresh()
            await controller.flushPendingStateWrites()
            controller.snapshots.stopProtectedPreviews()
            NSApp.reply(toApplicationShouldTerminate: true)
        }
        return .terminateLater
    }
}

NSImageView.defaultPreferredImageDynamicRange = .standard
let app = NSApplication.shared
app.setActivationPolicy(.accessory)
// SwiftUI owns the status icon, menu content and accessibility. The delegate
// continues to own all existing windows, services and asynchronous shutdown.
struct TaskbarApplication: App {
    @NSApplicationDelegateAdaptor(ApplicationDelegate.self) private var delegate
    @StateObject private var statusBar = ApplicationDelegate.statusBarVisibility
    var body: some Scene {
        MenuBarExtra(isInserted: Binding(get: { statusBar.isInserted }, set: { statusBar.setInserted($0) })) {
            StatusMenuBarContent(model: ApplicationDelegate.statusBarModel)
        } label: {
            Label("ProperTaskbar",systemImage:"rectangle.bottomthird.inset.filled")
                .accessibilityIdentifier("taskbar-status-menu")
        }.menuBarExtraStyle(.menu)
            .commands { TextEditingCommands() }
    }
}
withExtendedLifetime(instanceLock) { TaskbarApplication.main() }
