import Foundation
import Darwin
import TaskbarCore

struct ShelfSystemHotKeyState: Codable, Equatable {
    let keyCode: UInt32
    let modifiers: UInt64
    let enabled: Bool
    func matches(_ value: KeyCombo) -> Bool { keyCode == value.keyCode && modifiers == value.modifiers }
    func sameBinding(_ value: Self) -> Bool { keyCode == value.keyCode && modifiers == value.modifiers }
}
protocol ShelfSystemHotKeyControlling {
    func read() -> ShelfSystemHotKeyState?
    func setEnabled(_ value: Bool) -> Bool
}
final class ShelfSystemHotKey: ShelfSystemHotKeyControlling {
    static let shared = ShelfSystemHotKey()
    private typealias Value = @convention(c) (UInt32,UnsafeMutablePointer<Int32>,UnsafeMutablePointer<Int32>,UnsafeMutablePointer<Int32>) -> Int32
    private typealias Enabled = @convention(c) (UInt32) -> Bool
    private typealias SetEnabled = @convention(c) (UInt32,Bool) -> Int32
    private let handle = dlopen("/System/Library/PrivateFrameworks/SkyLight.framework/SkyLight",RTLD_LAZY)
    private func function<T>(_ name: String, _ type: T.Type) -> T? {
        guard let handle, let symbol = dlsym(handle,name) else { return nil }
        return unsafeBitCast(symbol,to:type)
    }
    func read() -> ShelfSystemHotKeyState? {
        guard let value = function("CGSGetSymbolicHotKeyValue",Value.self), let enabled = function("CGSIsSymbolicHotKeyEnabled",Enabled.self) else { return nil }
        var character:Int32 = 0, key:Int32 = 0, modifiers:Int32 = 0
        guard value(160,&character,&key,&modifiers) == 0, key >= 0 else { return nil }
        return .init(keyCode:UInt32(key),modifiers:UInt64(UInt32(bitPattern:modifiers)),enabled:enabled(160))
    }
    func setEnabled(_ value: Bool) -> Bool { function("CGSSetSymbolicHotKeyEnabled",SetEnabled.self)?(160,value) == 0 }
}

/// The file is durable before takeover. Recovery changes only the binding and
/// enabled value still owned by this lease, preserving later system changes.
final class ShelfSystemHotKeyLease {
    private struct Journal: Codable { let ownerPID: Int32; let original: ShelfSystemHotKeyState }
    private enum JournalLoad: Equatable {
        case missing
        case loaded(Journal)
        case unreadable
        static func == (lhs: Self, rhs: Self) -> Bool {
            switch (lhs, rhs) {
            case (.missing, .missing), (.unreadable, .unreadable): return true
            case (.loaded(let a), .loaded(let b)): return a.ownerPID == b.ownerPID && a.original == b.original
            default: return false
            }
        }
    }
    let url: URL
    let control: any ShelfSystemHotKeyControlling
    private func loadJournal() -> JournalLoad {
        do {
            let data = try Data(contentsOf:url)
            return .loaded(try JSONDecoder().decode(Journal.self,from:data))
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile {
            return .missing
        } catch {
            return .unreadable
        }
    }
    var pending: Bool {
        do {
            _ = try FileManager.default.attributesOfItem(atPath:url.path)
            return true
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile || error.code == .fileNoSuchFile {
            return false
        } catch {
            return true
        }
    }
    func owned(by pid: Int32) -> Bool {
        guard case .loaded(let value) = loadJournal() else { return false }
        return value.ownerPID == pid
    }
    func reusable(for shortcut: KeyCombo, owner pid: Int32) -> Bool {
        guard case .loaded(let journal) = loadJournal(),
              journal.ownerPID == pid,
              let current = control.read() else { return false }
        return current.sameBinding(journal.original) && !current.enabled && current.matches(shortcut)
    }
    init(directory: URL, control: any ShelfSystemHotKeyControlling = ShelfSystemHotKey.shared) {
        url = directory.appendingPathComponent("shortcut-ownership.json"); self.control = control
    }
    func acquire(_ shortcut: KeyCombo, allowed: Bool) throws {
        guard let current = control.read(), current.enabled, current.matches(shortcut) else { return }
        guard allowed else { throw Failure(L10n.tr("Cannot override the system shortcut.")) }
        guard release() else { throw Failure(L10n.tr("The original Launchpad shortcut could not be restored.")) }
        let journal = Journal(ownerPID:getpid(),original:current)
        try FileManager.default.createDirectory(at:url.deletingLastPathComponent(),withIntermediateDirectories:true)
        try JSONEncoder().encode(journal).write(to:url,options:.atomic)
        try FileManager.default.setAttributes([.posixPermissions:0o600],ofItemAtPath:url.path)
        guard control.setEnabled(false), control.read()?.enabled == false else {
            _ = release(); throw Failure(L10n.tr("The system Launchpad shortcut could not be taken over."))
        }
    }
    @discardableResult func release(expectedOwner: Int32? = nil) -> Bool {
        switch loadJournal() {
        case .missing:
            return true
        case .unreadable:
            return false
        case .loaded(let journal):
            if let expectedOwner, journal.ownerPID != expectedOwner { return true }
            guard let current = control.read() else { return false }
            if current.sameBinding(journal.original), !current.enabled {
                guard control.setEnabled(journal.original.enabled), control.read()?.enabled == journal.original.enabled else { return false }
            }
            do { try FileManager.default.removeItem(at:url); return true } catch { return false }
        }
    }
    struct Failure: LocalizedError { let message: String; init(_ message: String) { self.message = message }; var errorDescription: String? { message } }
}
