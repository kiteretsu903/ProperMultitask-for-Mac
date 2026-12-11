#if TASKBAR_E2E
import AppKit
import TaskbarCore

// Fullscreen-integration host harness; compiled only when -DTASKBAR_E2E is passed.
@MainActor final class E2ERunner {
    unowned let controller: TaskbarController
    var checks: [[String:Any]] = []
    var fixturePID: Int32?
    var stage = "waiting_for_permissions"
    init(controller: TaskbarController) { self.controller = controller }
    var folder: URL { controller.stateDirectory }
    func start() {
        report()
        let fixture = Bundle.main.bundleURL.deletingLastPathComponent().appendingPathComponent("Taskbar Fixture.app")
        let config = NSWorkspace.OpenConfiguration()
        config.arguments = ["--state-dir",folder.path]
        config.activates = true
        config.createsNewApplicationInstance = true
        NSWorkspace.shared.openApplication(at: fixture,configuration: config) { app,error in
            DispatchQueue.main.async {
                guard let app else { self.check("Launch independent fixture",false,detail: error?.localizedDescription ?? "No process"); self.stage = "failed"; self.report(); return }
                self.fixturePID = app.processIdentifier; self.controller.service.onlyPID = app.processIdentifier
                self.controller.refresh()
            }
        }
    }
    func check(_ name: String, _ passed: Bool, detail: String = "") {
        checks.append(["name":name,"passed":passed,"detail":detail]); report()
    }
    func report() {
        let result: [String:Any] = ["stage":stage,"checks":checks,"macOS":ProcessInfo.processInfo.operatingSystemVersionString,
            "accessibility":AXIsProcessTrusted(),"screenRecording":CGPreflightScreenCaptureAccess(),
            "physicalDisplayCount":controller.displays.count,"timestamp":ISO8601DateFormatter().string(from: Date()),
            "fixturePID":fixturePID ?? 0]
        let url = folder.appendingPathComponent("e2e-results.json")
        do {
            let data = try JSONSerialization.data(withJSONObject: result,options: [.prettyPrinted,.sortedKeys])
            try data.write(to: url,options: .atomic)
        } catch {
            NSLog("E2ERunner.report failed for %@: %@", url.path, error.localizedDescription)
        }
    }
}
#endif
