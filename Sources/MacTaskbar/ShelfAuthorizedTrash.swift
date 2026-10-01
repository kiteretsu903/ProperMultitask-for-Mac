import AppKit
import TaskbarCore

enum ShelfAuthorizedTrash {
    static func supports(_ url: URL) -> Bool {
        let home = FileManager.default.homeDirectoryForCurrentUser
        return [URL(fileURLWithPath:"/Applications"),home.appendingPathComponent("Applications")].contains {
            url.path.hasPrefix($0.resolvingSymlinksInPath().standardizedFileURL.path + "/")
        }
    }
    static func shellQuote(_ value: String) -> String { "'"+value.replacingOccurrences(of:"'",with:"'\\''")+"'" }
    static func appleScriptLiteral(_ value: String) -> String {
        "\""+value.replacingOccurrences(of:"\\",with:"\\\\").replacingOccurrences(of:"\"",with:"\\\"")+"\""
    }
    static func script(helper: URL, request: AuthorizedTrashRequest) throws -> String {
        let encoded = try JSONEncoder().encode(request).base64EncodedString()
        let command = shellQuote(helper.path)+" "+shellQuote(encoded)
        return "do shell script "+appleScriptLiteral(command)+" with administrator privileges with prompt "+appleScriptLiteral("Mac Taskbar needs permission to move the confirmed application to your Trash.")
    }
    static func execute(_ source: String) async throws -> String {
        try await withCheckedThrowingContinuation { continuation in
            // NSAppleScript can block for the SecurityAgent dialog. Keep that
            // operation off the main thread; authentication is owned by macOS.
            DispatchQueue.global(qos:.userInitiated).async {
                var details: NSDictionary?
                guard let script = NSAppleScript(source:source) else {
                    continuation.resume(throwing:ShelfRemovalError("Could not prepare administrator validation.")); return
                }
                let result = script.executeAndReturnError(&details)
                if let details {
                    let code = (details[NSAppleScript.errorNumber] as? NSNumber)?.intValue ?? -1
                    if code == -128 {
                        continuation.resume(throwing:CancellationError())
                    } else {
                        continuation.resume(throwing:ShelfRemovalError(details[NSAppleScript.errorMessage] as? String ?? "Administrator validation failed."))
                    }
                } else { continuation.resume(returning:result.stringValue ?? "") }
            }
        }
    }
    static func recycle(_ target: ShelfRemovalTarget,
                        run: (String) async throws -> String = execute) async throws {
        try target.validate()
        guard supports(target.url) else { throw ShelfRemovalError("Please continue removing this application in Finder.") }
        let helper = Bundle.main.bundleURL.appendingPathComponent("Contents/Helpers/TaskbarTrash")
        guard FileManager.default.isExecutableFile(atPath:helper.path) else { throw ShelfRemovalError("The administrator removal tool is missing. Please reinstall Mac Taskbar.") }
        let request = AuthorizedTrashRequest(source:target.url,identity:target.identity,userID:getuid())
        let output = try await run(script(helper:helper,request:request))
        guard let data = output.data(using:.utf8),
              let result = try? JSONDecoder().decode(AuthorizedTrashResult.self,from:data),
              result.source == target.url.path,
              !FileManager.default.fileExists(atPath:target.url.path),
              try TrashFileIdentity.read(URL(fileURLWithPath:result.destination)) == target.identity else {
            throw ShelfRemovalError("Could not verify the application was moved to your Trash.")
        }
    }
}
