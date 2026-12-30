import AppKit
import SwiftUI
import ApplicationServices
import TaskbarCore

let normalDirectory = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("ProperMultitask")
let launchOptions: LaunchArguments.Options
do {
    launchOptions = try LaunchArguments.parse(CommandLine.arguments, defaultStateDirectory: normalDirectory)
} catch { print(error.localizedDescription); exit(2) }
if launchOptions.showHelp {
    print(LaunchArguments.helpText.trimmingCharacters(in: .whitespacesAndNewlines))
    exit(0)
}
let directory = launchOptions.stateDirectory
if let parent = launchOptions.watchdogParentPID {
    ShortcutRecovery.watchdog(parent: parent, directory: directory)
    exit(0)
}
MainActor.assumeIsolated { ApplicationInstaller.installIfNeeded() }
let instanceLock: TaskbarInstanceLock
do { instanceLock = try TaskbarInstanceLock(directory: directory, waitForPreviousInstance: launchOptions.relaunchToAdvanced) }
catch { print("ProperMultitask could not take ownership of this state directory: \(error.localizedDescription)"); exit(1) }

@MainActor final class ApplicationDelegate: NSObject, NSApplicationDelegate {
    static let statusBarVisibility = StatusMenuBarVisibility()
    static let statusBarModel = StatusMenuBarModel()
    var controller: TaskbarController!
    var terminating = false
    func applicationDidFinishLaunching(_ notification: Notification) {
        controller = TaskbarController(stateDirectory: directory, writeStatusFile: launchOptions.writeStatusFile)
        let launchedAtLogin = LaunchOrigin.isLoginEvent(NSAppleEventManager.shared().currentAppleEvent)
        if !launchedAtLogin && !controller.settings.onboardingComplete {
            controller.onboarding = Onboarding(delegate: self)
            controller.onboarding?.show()
        } else {
            start(launchedAtLogin: launchedAtLogin)
        }
    }
    func start(launchedAtLogin: Bool) {
        let syncStatusBar = { [weak controller] in
            guard let controller else { return }
            Self.statusBarVisibility.setInserted(controller.settings.showMenuBarIcon)
            Self.statusBarModel.update(controller.statusMenu())
        }
        controller.onStatusMenuChange = syncStatusBar
        syncStatusBar()
        controller.start(launchedAtLogin: launchedAtLogin)
        if !launchedAtLogin {
            if launchOptions.relaunchToAdvanced {
                controller.showSettings(page: .advanced)
            } else if !controller.settings.taskbarEnabled && controller.settings.appPanelEnabled {
                controller.openShelfForManualLaunch()
            } else if !controller.settings.taskbarEnabled && !controller.settings.appPanelEnabled {
                controller.showSettings()
            }
        }
    }
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        controller?.handleAppIconReopen()
        return false
    }
    private func cancelTermination() {
        terminating = false
        controller.settingsWindow?.model.relaunching = false
        if controller.settings.appPanelEnabled { controller.shelf.start() }
        controller.resumeOpeningInputs()
        NSApp.reply(toApplicationShouldTerminate: false)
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
                cancelTermination(); return
            }
            if let stickiesError = await controller.flushStickiesForTermination() {
                let choice = await AppDialogController.run(AppDialog(title: L10n.tr("Stickies could not be saved"),
                    message: stickiesError,
                    actions: [.init(id: 0, title: L10n.tr("Keep App Open")), .init(id: 1, title: L10n.tr("Quit Without Saving"), destructive: true)]))
                if choice != .action(1) {
                    cancelTermination(); return
                }
            }
            if controller.settingsWindow?.model.relaunching == true {
                let next = Process()
                next.executableURL = Bundle.main.executableURL
                next.arguments = ["--relaunch-advanced", "--state-dir", directory.path]
                do { try next.run() }
                catch {
                    _ = await AppDialogController.run(AppDialog(title: L10n.tr("Could not reopen ProperMultitask"),
                        message: error.localizedDescription, actions: [.init(id: 0, title: L10n.tr("Keep App Open"))]))
                    cancelTermination(); return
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
            Label("ProperMultitask",systemImage:"rectangle.bottomthird.inset.filled")
                .accessibilityIdentifier("taskbar-status-menu")
        }.menuBarExtraStyle(.menu)
            .commands { TextEditingCommands() }
    }
}
withExtendedLifetime(instanceLock) { TaskbarApplication.main() }
