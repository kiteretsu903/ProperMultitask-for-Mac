import Foundation
import AppKit
import Darwin
import SystemConfiguration
import TaskbarCore

// A one-shot executable, not a daemon or general command runner. Administrator
// authentication belongs to macOS; no password enters this executable.
do {
    guard CommandLine.arguments.count == 2,
          let data = Data(base64Encoded:CommandLine.arguments[1]), data.count < 16_384 else {
        throw AuthorizedTrashError(L10n.tr("Invalid application removal request."))
    }
    let request = try JSONDecoder().decode(AuthorizedTrashRequest.self,from:data)
    var consoleUID: uid_t = 0, consoleGID: gid_t = 0
    guard geteuid() == 0,
          SCDynamicStoreCopyConsoleUser(nil,&consoleUID,&consoleGID) != nil,
          consoleUID != 0, request.userID == consoleUID,
          let account = getpwuid(consoleUID), let directory = account.pointee.pw_dir else {
        throw AuthorizedTrashError(L10n.tr("Administrator validation is required for the signed-in user."))
    }
    let home = URL(fileURLWithPath:String(cString:directory)).resolvingSymlinksInPath().standardizedFileURL
    let executable = URL(fileURLWithPath:CommandLine.arguments[0]).resolvingSymlinksInPath().standardizedFileURL
    let ownBundle = executable.deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    let roots = [URL(fileURLWithPath:"/Applications"),home.appendingPathComponent("Applications")]
    _ = try request.validate(roots:roots,ownBundle:ownBundle)
    // Cocoa locates user directories by real UID. Keep effective root only for
    // this operation, while addressing the console user's native Trash.
    guard setregid(consoleGID,consoleGID) == 0, setreuid(consoleUID,0) == 0 else {
        throw AuthorizedTrashError(L10n.tr("Could not establish the current user's Trash context."))
    }
    let manager = FileManager()
    guard manager.homeDirectoryForCurrentUser.resolvingSymlinksInPath().standardizedFileURL.path == home.path else {
        throw AuthorizedTrashError(L10n.tr("Could not verify the current user's home directory."))
    }
    let trash = try manager.url(for:.trashDirectory,in:.userDomainMask,appropriateFor:URL(fileURLWithPath:request.source),create:false)
    let expectedTrash = home.appendingPathComponent(".Trash")
    guard trash.standardizedFileURL.path == expectedTrash.path,
          trash.resolvingSymlinksInPath().standardizedFileURL.path == trash.standardizedFileURL.path,
          (try manager.attributesOfItem(atPath:trash.path)[.ownerAccountID] as? NSNumber)?.uint32Value == consoleUID else {
        throw AuthorizedTrashError(L10n.tr("Could not verify your Trash. Please continue in Finder."))
    }
    guard !NSWorkspace.shared.runningApplications.contains(where: {
        $0.bundleURL?.resolvingSymlinksInPath().standardizedFileURL.path == request.source
    }) else { throw AuthorizedTrashError(L10n.tr("The app is running again. Quit it and try removing it again.")) }
    let result = try AuthorizedTrashOperation.perform(request,roots:roots,ownBundle:ownBundle,trashDirectory:trash) { source in
        var destination: NSURL?
        try manager.trashItem(at:source,resultingItemURL:&destination)
        guard let destination else { throw AuthorizedTrashError(L10n.tr("macOS did not return a Trash location.")) }
        return destination as URL
    }
    print(String(data:try JSONEncoder().encode(result),encoding:.utf8)!)
} catch {
    let data = Data((error.localizedDescription+"\n").utf8)
    FileHandle.standardError.write(data)
    exit(1)
}
