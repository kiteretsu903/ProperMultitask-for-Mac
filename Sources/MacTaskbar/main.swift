import AppKit
import ApplicationServices

let arguments = CommandLine.arguments
func argument(_ key: String) -> String? {
    guard let i = arguments.firstIndex(of: key), i+1 < arguments.count else { return nil }
    return arguments[i+1]
}
let directory = argument("--state-dir").map { URL(fileURLWithPath: $0) } ?? FileManager.default.urls(for: .applicationSupportDirectory,in: .userDomainMask)[0].appendingPathComponent("MacTaskbar")
if let parent = argument("--watchdog").flatMap(Int32.init) {
    Recovery.watchdog(parent: parent,journalURL: directory.appendingPathComponent("recovery.json"))
    exit(0)
}
if arguments.contains("--recover") {
    exit(Recovery.run(journalURL: directory.appendingPathComponent("recovery.json")) ? 0 : 1)
}

try FileManager.default.createDirectory(at: directory,withIntermediateDirectories: true)
let lockFD = open(directory.appendingPathComponent("instance.lock").path,O_CREAT | O_RDWR,0o600)
guard lockFD >= 0, flock(lockFD,LOCK_EX | LOCK_NB) == 0 else { print("Mac Taskbar is already running for this state directory."); exit(1) }
_ = fcntl(lockFD,F_SETFD,FD_CLOEXEC)

@MainActor final class ApplicationDelegate: NSObject, NSApplicationDelegate {
    var controller: TaskbarController!
    var terminating = false
    func applicationDidFinishLaunching(_ notification: Notification) {
        let isE2E = arguments.contains("--e2e")
        controller = TaskbarController(stateDirectory: directory,e2e: isE2E)
        if isE2E { controller.service.onlyPID = -1 }
        controller.start()
        if isE2E {
            let runner = E2ERunner(controller: controller)
            controller.e2e = runner; runner.start()
        }
    }
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        if terminating { return .terminateNow }
        terminating = true
        Task {
            while controller.busy { try? await Task.sleep(nanoseconds: 100_000_000) }
            await controller.restoreAll()
            controller.animation.removeAll()
            NSApp.reply(toApplicationShouldTerminate: true)
        }
        return .terminateLater
    }
}

let app = NSApplication.shared
app.setActivationPolicy(.accessory)
MainActor.assumeIsolated {
    let delegate = ApplicationDelegate(); app.delegate = delegate
    withExtendedLifetime(delegate) { app.run() }
}
