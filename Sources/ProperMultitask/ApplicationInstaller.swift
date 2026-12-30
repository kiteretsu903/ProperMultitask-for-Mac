import AppKit
import Security
import TaskbarCore

@MainActor enum ApplicationInstaller {
    private struct Failure: LocalizedError {
        let message: String
        var errorDescription: String? { message }
    }

    // Run before taking the instance lock so the installed copy can still save and quit.
    static func installIfNeeded() {
        let source = Bundle.main.bundleURL
        let translocated = source.path.hasPrefix("/private/var/folders/") && source.pathComponents.contains("AppTranslocation")
        guard source.pathExtension == "app", translocated || source.path.hasPrefix("/Volumes/") else { return }

        do {
            let image = translocated ? nil : try diskImage(containing: source)
            guard translocated || image != nil else { return }
            let fm = FileManager.default
            var destination = URL(fileURLWithPath: "/Applications/ProperMultitask.app")
            if !fm.isWritableFile(atPath: "/Applications") ||
                (fm.fileExists(atPath: destination.path) && !fm.isWritableFile(atPath: destination.path)) {
                let home = try fm.url(for: .applicationDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
                destination = home.appendingPathComponent(destination.lastPathComponent)
            }
            guard try install(source, at: destination) else { exit(0) }

            if let image { ejectAfterExit(image) }
            exit(0)
        } catch {
            let alert = NSAlert()
            alert.messageText = L10n.tr("Could not install ProperMultitask")
            alert.informativeText = error.localizedDescription
            NSApplication.shared.activate()
            alert.runModal()
            exit(1)
        }
    }

    // A read-only external drive should never trigger installation or be ejected.
    private static func diskImage(containing source: URL) throws -> URL? {
        let values = try source.resourceValues(forKeys: [.volumeURLKey, .volumeIsReadOnlyKey])
        guard values.volumeIsReadOnly == true, let volume = values.volume else { return nil }
        let info = Process(), output = Pipe()
        info.executableURL = URL(fileURLWithPath: "/usr/bin/hdiutil")
        info.arguments = ["info", "-plist"]
        info.standardOutput = output
        try info.run()
        let data = output.fileHandleForReading.readDataToEndOfFile()
        info.waitUntilExit()
        guard info.terminationStatus == 0,
              let plist = try PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
              let images = plist["images"] as? [[String: Any]] else { throw CocoaError(.fileReadUnknown) }
        for image in images {
            let entities = image["system-entities"] as? [[String: Any]]
            if entities?.contains(where: { $0["mount-point"] as? String == volume.path }) == true { return volume }
        }
        return nil
    }

    struct Version: Comparable {
        let release: String
        let build: Int
        var label: String { "\(release) (\(build))" }

        init(at url: URL, identifier: String) throws {
            guard try url.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink == false,
                  let bundle = Bundle(url: url), bundle.bundleIdentifier == identifier,
                  let version = bundle.infoDictionary?["CFBundleShortVersionString"] as? String,
                  let number = bundle.infoDictionary?["CFBundleVersion"] as? String, let build = Int(number)
            else { throw Failure(message: L10n.fmt("An incompatible item already exists at %@.", url.path)) }
            self.release = version
            self.build = build
        }

        static func < (lhs: Version, rhs: Version) -> Bool {
            let order = lhs.release.compare(rhs.release, options: .numeric)
            return order == .orderedSame ? lhs.build < rhs.build : order == .orderedAscending
        }
    }

    private static func install(_ source: URL, at destination: URL) throws -> Bool {
        let fm = FileManager.default
        let exists = fm.fileExists(atPath: destination.path)
        if exists {
            let identifier = Bundle.main.bundleIdentifier!
            let existing = try Version(at: destination, identifier: identifier)
            let incoming = try Version(at: source, identifier: identifier)
            if existing > incoming {
                let alert = NSAlert()
                alert.messageText = L10n.tr("A newer version of ProperMultitask is already installed")
                alert.informativeText = L10n.fmt("Replace version %@ with %@?", existing.label, incoming.label)
                alert.addButton(withTitle: L10n.tr("Open Installed Version"))
                alert.addButton(withTitle: L10n.tr("Cancel"))
                alert.addButton(withTitle: L10n.tr("Replace")).hasDestructiveAction = true
                NSApplication.shared.activate()
                switch alert.runModal() {
                case .alertFirstButtonReturn:
                    try verify(destination, matching: source)
                    if let running = runningCopy(at: destination) {
                        running.activate(options: [.activateAllWindows])
                    } else {
                        try openInstalledCopy(destination)
                    }
                    return true
                case .alertThirdButtonReturn: break
                default: return false
                }
            }
        }

        let work = try fm.url(for: .itemReplacementDirectory, in: .userDomainMask, appropriateFor: destination, create: true)
        defer { try? fm.removeItem(at: work) }
        let staged = work.appendingPathComponent(destination.lastPathComponent)
        // Don't re-translocate the installed copy. Validate it against this app before quitting the previous one.
        let copy = try Process.run(URL(fileURLWithPath: "/usr/bin/ditto"), arguments: ["--noqtn", source.path, staged.path])
        copy.waitUntilExit()
        guard copy.terminationStatus == 0 else { throw Failure(message: L10n.tr("Could not copy this item.")) }
        try verify(staged, matching: source)

        if exists {
            if let running = runningCopy(at: destination) {
                let alert = NSAlert()
                alert.messageText = L10n.tr("Quit ProperMultitask to finish installing?")
                alert.addButton(withTitle: L10n.tr("Quit and Install"))
                alert.addButton(withTitle: L10n.tr("Cancel"))
                NSApplication.shared.activate()
                guard alert.runModal() == .alertFirstButtonReturn else { return false }
                try quit(running)
            }
            _ = try fm.replaceItemAt(destination, withItemAt: staged, options: .usingNewMetadataOnly)
        } else {
            try fm.moveItem(at: staged, to: destination)
        }
        try openInstalledCopy(destination)
        return true
    }

    private static func openInstalledCopy(_ destination: URL) throws {
        let open = try Process.run(URL(fileURLWithPath: "/usr/bin/open"), arguments: ["-n", destination.path])
        open.waitUntilExit()
        guard open.terminationStatus == 0 else {
            throw Failure(message: L10n.tr("Could not open ProperMultitask. Open it from Applications."))
        }
    }

    private static func verify(_ url: URL, matching source: URL) throws {
        var original: SecStaticCode?, requirement: SecRequirement?, candidate: SecStaticCode?
        let checks = SecCSFlags(rawValue: kSecCSStrictValidate | kSecCSCheckNestedCode)
        guard SecStaticCodeCreateWithPath(source as CFURL, [], &original) == errSecSuccess, let original,
              SecCodeCopyDesignatedRequirement(original, [], &requirement) == errSecSuccess, let requirement,
              SecStaticCodeCreateWithPath(url as CFURL, [], &candidate) == errSecSuccess, let candidate,
              SecStaticCodeCheckValidity(candidate, checks, requirement) == errSecSuccess
        else { throw Failure(message: L10n.tr("Could not verify the copied application.")) }
    }

    private static func runningCopy(at destination: URL) -> NSRunningApplication? {
        NSRunningApplication.runningApplications(withBundleIdentifier: Bundle.main.bundleIdentifier!).first {
            $0.bundleURL?.resolvingSymlinksInPath().path == destination.resolvingSymlinksInPath().path
        }
    }

    private static func quit(_ app: NSRunningApplication) throws {
        let queue = kqueue()
        guard queue >= 0 else { throw POSIXError(.init(rawValue: errno)!) }
        defer { close(queue) }
        var change = kevent(ident: UInt(app.processIdentifier), filter: Int16(EVFILT_PROC), flags: UInt16(EV_ADD),
                            fflags: UInt32(NOTE_EXIT), data: 0, udata: nil)
        var event = kevent(), timeout = timespec(tv_sec: 20, tv_nsec: 0)
        guard !app.isTerminated else { return }
        guard kevent(queue, &change, 1, nil, 0, nil) == 0, app.terminate(),
              kevent(queue, nil, 0, &event, 1, &timeout) == 1 else {
            throw Failure(message: L10n.tr("Could not quit the application."))
        }
    }

    private static func ejectAfterExit(_ volume: URL) {
        // EOF signals that this process has released the disk image.
        let eject = Process(), lifetime = Pipe()
        eject.currentDirectoryURL = URL(fileURLWithPath: "/")
        eject.executableURL = URL(fileURLWithPath: "/bin/sh")
        eject.arguments = ["-c", #"read line; exec /usr/sbin/diskutil eject "$1""#, "_", volume.path]
        eject.standardInput = lifetime
        do { try eject.run() }
        catch { NSLog("Could not eject disk image: %@", error.localizedDescription) }
        withExtendedLifetime(lifetime) { exit(0) }
    }
}
