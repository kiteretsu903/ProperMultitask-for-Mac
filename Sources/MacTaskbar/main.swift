import AppKit
import SwiftUI
import ApplicationServices

let arguments = CommandLine.arguments
func argument(_ key: String) -> String? {
    guard let i = arguments.firstIndex(of: key), i+1 < arguments.count else { return nil }
    return arguments[i+1]
}
let shelfProof = arguments.contains("--shelf-proof")
let loginItemProof = arguments.contains("--login-item-proof")
let isLoginProofBundle = Bundle.main.bundleIdentifier == "app.mactaskbar.login-proof"
if (loginItemProof || isLoginProofBundle) && (!loginItemProof || !shelfProof || !isLoginProofBundle) {
    print("--login-item-proof requires its signed isolated login-proof app and --shelf-proof"); exit(2)
}
let normalDirectory = FileManager.default.urls(for: .applicationSupportDirectory,in: .userDomainMask)[0].appendingPathComponent("MacTaskbar")
let workAreaProofPID: Int32?
do {
    workAreaProofPID = try RuntimeProofArguments.validate(arguments,normalDirectory: normalDirectory,currentBundleIdentifier:Bundle.main.bundleIdentifier) {
        NSRunningApplication(processIdentifier: $0)?.bundleIdentifier
    }
} catch { print(error.localizedDescription); exit(2) }
if arguments.contains("--show-shelf") && !shelfProof { print("--show-shelf requires --shelf-proof and isolated state"); exit(2) }
let directory = argument("--state-dir").map { URL(fileURLWithPath: $0) } ?? normalDirectory
if let parent = argument("--watchdog").flatMap(Int32.init) {
    ShortcutRecovery.watchdog(parent: parent,directory: directory)
    exit(0)
}
let instanceLock: TaskbarInstanceLock
do { instanceLock = try TaskbarInstanceLock(directory: directory) }
catch { print("Mac Taskbar could not take ownership of this state directory: \(error.localizedDescription)"); exit(1) }

@MainActor final class ApplicationDelegate: NSObject, NSApplicationDelegate, ObservableObject {
    @Published var controller: TaskbarController!
    var terminating = false
    func applicationDidFinishLaunching(_ notification: Notification) {
        let isE2E = arguments.contains("--e2e")
        controller = TaskbarController(stateDirectory: directory,e2e: isE2E,
            settingsSuite: shelfProof ? "app.mactaskbar.shelf-proof."+UUID().uuidString : (workAreaProofPID == nil ? nil : "app.mactaskbar.work-area-proof-settings"),shelfProof: shelfProof,
            // Ordinary desktops own preloaded, persistent bars on every launch.
            // Auto-hide and fullscreen retain their existing visibility policies.
            shelfProofAppRoot: shelfProof ? argument("--shelf-proof-app-root").map { URL(fileURLWithPath:$0) } : nil,
            loginLaunchService: loginItemProof ? LoginLaunchService() : nil)
        if isE2E { controller.service.onlyPID = -1 }
        if shelfProof {
            controller.service.onlyPID = -1
            controller.settings.autoHideTaskbar = false
            controller.settings.keepTaskbarSpaceClear = false
        }
        // A bounded manual proof uses the production controller but only our
        // disposable fixture. Never enable corrections on the user's inventory.
        if let proofPID = workAreaProofPID {
            controller.service.onlyPID = proofPID
            controller.settings.keepTaskbarSpaceClear = true
            controller.settings.autoHideTaskbar = false
        }
        controller.start(launchedAtLogin:LaunchOrigin.isLoginEvent(NSAppleEventManager.shared().currentAppleEvent))
        if shelfProof, arguments.contains("--show-shelf"), let display = controller.displays.first,
           let bar = controller.panels[display.geometry.id] {
            controller.shelf.showProof(on: display.screen,anchor: controller.screenRect(bar.shelfButton),style: controller.settings.style)
        }
        if isE2E {
            let runner = E2ERunner(controller: controller)
            controller.e2e = runner; runner.start()
        }
    }
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        if terminating { return .terminateLater }
        terminating = true
        controller.stopOpeningInputs()
        controller.admissionFollowup?.cancel()
        controller.workArea.cancel()
        Task {
            do { try await controller.shelf.stop() }
            catch {
                _ = await AppDialogController.run(AppDialog(title:"App Panel arrangement could not be saved",message:error.localizedDescription,
                    actions:[.init(id:0,title:"Keep App Open")]))
                terminating = false; controller.shelf.start()
                controller.resumeOpeningInputs()
                NSApp.reply(toApplicationShouldTerminate: false); return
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
    var body: some Scene {
        MenuBarExtra {
            if let controller = delegate.controller { AppMenuContent(menu:controller.statusMenu()) }
        } label: {
            Label("Mac Taskbar",systemImage:"rectangle.bottomthird.inset.filled")
                .accessibilityIdentifier("taskbar-status-menu")
        }.menuBarExtraStyle(.menu)
            .commands { TextEditingCommands() }
    }
}
withExtendedLifetime(instanceLock) { TaskbarApplication.main() }
