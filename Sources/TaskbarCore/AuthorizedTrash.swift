import Foundation
import Darwin

/// Captured before confirmation and checked again after administrator validation.
public struct TrashFileIdentity: Codable, Equatable, Sendable {
    public let device: UInt64
    public let inode: UInt64
    public let modifiedSeconds: Int64
    public let modifiedNanoseconds: Int64
    public static func read(_ url: URL) throws -> Self {
        var value = stat()
        guard lstat(url.path,&value) == 0, value.st_mode & S_IFMT == S_IFDIR else {
            throw AuthorizedTrashError("The application is missing or is no longer a directory.")
        }
        return Self(device:UInt64(value.st_dev),inode:value.st_ino,
                    modifiedSeconds:Int64(value.st_mtimespec.tv_sec),modifiedNanoseconds:Int64(value.st_mtimespec.tv_nsec))
    }
}

public struct AuthorizedTrashRequest: Codable, Sendable {
    public let version: Int
    public let source: String
    public let identity: TrashFileIdentity
    public let userID: UInt32
    public init(source: URL, identity: TrashFileIdentity, userID: UInt32) {
        version = 1; self.source = source.path; self.identity = identity; self.userID = userID
    }
    public func validate(roots: [URL], ownBundle: URL) throws -> URL {
        let url = URL(fileURLWithPath:source)
        let canonical = url.resolvingSymlinksInPath().standardizedFileURL
        guard version == 1, userID != 0, source == canonical.path,
              canonical.pathExtension.lowercased() == "app",
              canonical.path != ownBundle.resolvingSymlinksInPath().standardizedFileURL.path,
              roots.contains(where: {
                  canonical.path.hasPrefix($0.resolvingSymlinksInPath().standardizedFileURL.path + "/")
              }),
              try TrashFileIdentity.read(canonical) == identity,
              (try canonical.resourceValues(forKeys:[.volumeIsReadOnlyKey])).volumeIsReadOnly != true else {
            throw AuthorizedTrashError("The application changed or is outside the authorized Applications folders. Nothing was removed.")
        }
        return canonical
    }
}

public struct AuthorizedTrashResult: Codable, Sendable {
    public let source: String
    public let destination: String
    public init(source: URL, destination: URL) { self.source = source.path; self.destination = destination.path }
}
public struct AuthorizedTrashError: LocalizedError {
    public let message: String
    public init(_ message: String) { self.message = message }
    public var errorDescription: String? { message }
}

/// The helper only trashes a confirmed bundle. Native trashing handles name
/// collisions and retains the bundle; it never recursively deletes its contents.
/// Finder's automatic Put Back metadata is not guaranteed for elevated trashing.
public enum AuthorizedTrashOperation {
    public static func perform(_ request: AuthorizedTrashRequest, roots: [URL], ownBundle: URL,
                               trashDirectory: URL,
                               recycle: (URL) throws -> URL) throws -> AuthorizedTrashResult {
        let source = try request.validate(roots:roots,ownBundle:ownBundle)
        let destination = try recycle(source)
        do {
            guard destination.resolvingSymlinksInPath().standardizedFileURL.deletingLastPathComponent().path == trashDirectory.resolvingSymlinksInPath().standardizedFileURL.path,
                  try TrashFileIdentity.read(destination) == request.identity,
                  !FileManager.default.fileExists(atPath:source.path) else {
                throw AuthorizedTrashError("Could not verify the application in your Trash.")
            }
            return AuthorizedTrashResult(source:source,destination:destination)
        } catch {
            // A changed copy or an unexpected Trash must not be left removed.
            if !FileManager.default.fileExists(atPath:source.path) {
                do { try FileManager.default.moveItem(at:destination,to:source) }
                catch { throw AuthorizedTrashError("Could not finish moving the app. Its retained copy is at \(destination.path).") }
            }
            throw error
        }
    }
}
