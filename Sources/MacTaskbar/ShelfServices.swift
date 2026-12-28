import AppKit
import CoreServices
import TaskbarCore

struct ShelfApplication: Codable, Equatable, Sendable {
    let id: String
    let name: String
    let url: URL
    let alternatives: [URL]
    let revision: String
    let keys: [String]
    var category: String? = nil
    var removalKind: ShelfRemovalKind = .ordinary
    func hasSamePresentation(as other: Self) -> Bool { id == other.id && name == other.name && keys == other.keys && category == other.category && removalKind == other.removalKind }
}

actor ApplicationIndex {
    struct Scan {
        var apps: [ShelfApplication]
        var complete = false
        var linkedPaths = Set<String>()
        let eventID = FSEventsGetCurrentEventId()
    }
    private struct CachedBundle {
        let modified: TimeInterval
        let infoModified: TimeInterval
        let infoPath: String
        let executablePath: String
        let id: String
        let name: String
        let url: URL
        let revision: String
        let keys: [String]
        let category: String?
        let removalKind: ShelfRemovalKind
    }
    private var last: [ShelfApplication] = []
    private var cacheWritePending = false
    private let cache: URL
    private let scanRoots: [URL]?
    private var bundleCache: [URL: CachedBundle] = [:]
    private var linkTargets: [URL: String] = [:]
    private var cachedLanguages: [String] = []
    nonisolated var watchedRoots: [URL] {
        scanRoots ?? [URL(fileURLWithPath: "/Applications"), URL(fileURLWithPath: "/System/Applications"),
                      URL(fileURLWithPath: "/System/Library/CoreServices/Applications"),
                      URL(fileURLWithPath: "/System/Cryptexes/App/System/Applications"),
                      FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Applications")]
    }
    init(directory: URL, roots: [URL]? = nil) { cache = directory.appendingPathComponent("shelf-catalogue.json"); scanRoots = roots }
    func cached() -> [ShelfApplication] {
        if cacheWritePending { return last }
        if let saved = try? JSONDecoder().decode([ShelfApplication].self,from: Data(contentsOf: cache)),
           Set(saved.map(\.id)).count == saved.count,
           saved.allSatisfy({ !$0.id.isEmpty && $0.url.isFileURL }) { last = saved }
        return last
    }
    func completeScan() throws -> [ShelfApplication] {
        let result = scan()
        guard result.complete else {
            throw ShelfDataError.invalid(L10n.tr("The installed app scan did not finish. Try again when all app locations are available."))
        }
        return result.apps
    }
    func linkedAppMoved() -> Bool {
        // FSEvents follows the final bundle. A version manager can instead
        // retarget an intermediate link without touching that bundle.
        linkTargets.contains { link, path in link.resolvingSymlinksInPath().standardizedFileURL.path != path }
    }
    func scan() -> Scan {
        var scan = Scan(apps: last)
        let fm = FileManager.default
        let roots = watchedRoots
        let ownBundleID = Bundle.main.bundleIdentifier
        let ownBundleURL = Bundle.main.bundleURL.resolvingSymlinksInPath().standardizedFileURL
        let languages = Locale.preferredLanguages
        if languages != cachedLanguages {
            bundleCache.removeAll()
            cachedLanguages = languages
        }
        var candidates: [String:[(String,URL,String,[String],String?,ShelfRemovalKind)]] = [:]
        var seenBundleURLs = Set<URL>()
        var targets: [URL: String] = [:]
        var failed = false
        for root in roots where fm.fileExists(atPath: root.path) {
            guard let iterator = fm.enumerator(at: root,includingPropertiesForKeys: [.isSymbolicLinkKey,.contentModificationDateKey],options: [.skipsHiddenFiles],errorHandler: { _,_ in failed = true; return true }) else { failed = true; continue }
            for case let url as URL in iterator {
                if Task.isCancelled { return scan }
                if url.pathExtension.lowercased() == "app" {
                    iterator.skipDescendants()
                    guard let linked = try? url.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink else { failed = true; continue }
                    let canonical = url.resolvingSymlinksInPath().standardizedFileURL
                    if linked { targets[url] = canonical.path }
                    if linked, canonical.path == url.path {
                        // The target is absent during replacement. Watch its exact
                        // location so a later install is visible without a reopen.
                        guard let destination = try? fm.destinationOfSymbolicLink(atPath: url.path) else { failed = true; continue }
                        let target = URL(fileURLWithPath: destination, relativeTo: url.deletingLastPathComponent()).absoluteURL
                        let parent = target.deletingLastPathComponent()
                        let directory = (parent as NSURL).fileReferenceURL() ?? parent
                        scan.linkedPaths.insert(directory.appendingPathComponent(target.lastPathComponent).path)
                        continue
                    }
                    // Bundle caches even incomplete installations by path. Read
                    // current metadata so later scans can see a completed copy
                    // or an app update without restarting the process.
                    let wrapped = canonical.appendingPathComponent("WrappedBundle")
                    let payload = fm.fileExists(atPath:wrapped.path) ? wrapped.resolvingSymlinksInPath() : canonical
                    let contents = payload.appendingPathComponent("Contents")
                    let structured = fm.fileExists(atPath:contents.path)
                    let known = last.contains { $0.url == canonical || $0.alternatives.contains(canonical) }
                    let metadataRoot = structured ? contents : payload
                    let platformInfo = metadataRoot.appendingPathComponent("Info-macos.plist")
                    let infoURL = fm.fileExists(atPath:platformInfo.path) ? platformInfo : metadataRoot.appendingPathComponent("Info.plist")
                    if linked, canonical.pathExtension.lowercased() == "app" || fm.fileExists(atPath: infoURL.path) {
                        // Use the physical bundle path even when the copy is still in progress.
                        guard let path = (canonical as NSURL).fileReferenceURL()?.path else { failed = true; continue }
                        scan.linkedPaths.insert(path)
                    }
                    let modified = (try? (linked ? canonical : url).resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate)?.timeIntervalSince1970 ?? 0
                    let infoModified = (try? infoURL.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate)?.timeIntervalSince1970 ?? 0
                    if !linked, let cached = bundleCache[canonical],
                       cached.modified == modified,
                       cached.infoModified == infoModified,
                       cached.infoPath == infoURL.path,
                       fm.isExecutableFile(atPath: cached.executablePath) {
                        if cached.id == ownBundleID || canonical == ownBundleURL { continue }
                        seenBundleURLs.insert(canonical)
                        candidates[cached.id, default: []].append((cached.name, canonical, cached.revision, cached.keys, cached.category, cached.removalKind))
                        continue
                    }
                    let data: Data
                    do { data = try Data(contentsOf: infoURL) }
                    catch {
                        if known { failed = true; continue }
                        // A transient read failure on a new link may have no follow-up event.
                        guard linked else { continue }
                        do { data = try Data(contentsOf: infoURL) }
                        catch CocoaError.fileReadNoSuchFile { continue }
                        catch { NSLog("Could not read linked app metadata: %@", error.localizedDescription); continue }
                    }
                    // This URL-based API reads fresh metadata and retains
                    // CoreFoundation's platform-qualified key resolution.
                    guard let raw = (try? PropertyListSerialization.propertyList(from:data,format:nil)) as? [String:Any], !raw.isEmpty,
                          let info = CFBundleCopyInfoDictionaryForURL(payload as CFURL) as? [String:Any],
                          !Set(raw.keys).isDisjoint(with:info.keys) else {
                        if known { failed = true }; continue
                    }
                    guard (info["LSBackgroundOnly"] as? NSNumber)?.boolValue != true else { continue }
                    let executableName = (info["CFBundleExecutable"] as? String) ?? (info["NSExecutable"] as? String) ?? payload.deletingPathExtension().lastPathComponent
                    let locations = [contents.appendingPathComponent("MacOS"),payload,contents]
                    guard !executableName.isEmpty,
                          let executableURL = locations.map({ $0.appendingPathComponent(executableName) }).first(where: { fm.isExecutableFile(atPath: $0.path) }) else {
                        if known { failed = true }; continue
                    }
                    // New ID-less bundles use an absolute canonical file URL, prefixed to avoid bundle-ID collisions.
                    let id = (info["CFBundleIdentifier"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? "path:"+canonical.absoluteString
                    if id == ownBundleID || canonical == ownBundleURL { continue }
                    let localized = Self.localizedInfo(resources:structured ? contents.appendingPathComponent("Resources") : payload,info:info)
                    let name = Self.nameValue("CFBundleDisplayName",localized:localized,info:info) ?? Self.nameValue("CFBundleName",localized:localized,info:info) ?? url.deletingPathExtension().lastPathComponent
                    let revision = "\(modified):\(info["CFBundleVersion"] ?? "")"
                    let keys = [name,url.deletingPathExtension().lastPathComponent,id].map(ShelfSearch.normalize)
                    let category = info["LSApplicationCategoryType"] as? String
                    let removalKind = ShelfRemovalKind.inspect(canonical)
                    let cached = CachedBundle(modified: modified, infoModified: infoModified, infoPath: infoURL.path, executablePath: executableURL.path,
                                              id: id, name: name, url: canonical, revision: revision, keys: keys, category: category, removalKind: removalKind)
                    bundleCache[canonical] = cached
                    seenBundleURLs.insert(canonical)
                    candidates[id,default: []].append((name,canonical,revision,keys,category,removalKind))
                } else if ["bundle","framework","plugin"].contains(url.pathExtension.lowercased()) { iterator.skipDescendants() }
            }
        }
        if failed { return scan }
        linkTargets = targets
        bundleCache = bundleCache.filter { seenBundleURLs.contains($0.key) }
        let result = candidates.map { id, values -> ShelfApplication in
            let choices = values.sorted { $0.1.path < $1.1.path }; let first = choices[0]
            return ShelfApplication(id: id,name: first.0,url: first.1,alternatives: choices.dropFirst().map { $0.1 },revision: first.2,keys: first.3,category: first.4,removalKind: first.5)
        }.sorted { a,b in let order = a.name.localizedStandardCompare(b.name); return order == .orderedSame ? a.id < b.id : order == .orderedAscending }
        if result != last || cacheWritePending {
            last = result
            do {
                try JSONEncoder().encode(result).write(to: cache, options: .atomic)
                cacheWritePending = false
            } catch {
                cacheWritePending = true
                NSLog("Could not save the app catalogue: %@", error.localizedDescription)
            }
        }
        scan.apps = result
        scan.complete = true
        return scan
    }
    private static func nameValue(_ key: String, localized: [String:Any], info: [String:Any]) -> String? {
        (localized[key+"-macos"] as? String) ?? (localized[key] as? String) ?? (info[key] as? String)
    }
    private static func localizedInfo(resources: URL, info: [String:Any]) -> [String:Any] {
        let folders = (try? FileManager.default.contentsOfDirectory(at:resources,includingPropertiesForKeys:nil,options:.skipsHiddenFiles)) ?? []
        let languages = folders.filter { $0.pathExtension == "lproj" }.map { $0.deletingPathExtension().lastPathComponent }
        func preferred(_ available: [String]) -> [[String]] {
            // Resource tables may include other Apple platforms. Match real
            // language identifiers, then resolve the Mac-specific resource.
            var resourcesByLanguage: [String:[String]] = [:]
            for resource in available.sorted() {
                let parts = resource.split(separator:"~",omittingEmptySubsequences:false)
                guard let language = parts.first, !language.isEmpty,
                      parts.count == 1 || (parts.count == 2 && parts[1] == "mac") else { continue }
                let key = String(language)
                resourcesByLanguage[key,default:[]].append(resource)
            }
            var values = resourcesByLanguage.keys.sorted()
            if let development = info["CFBundleDevelopmentRegion"] as? String, let index = values.firstIndex(of:development) {
                values.remove(at:index); values.insert(development,at:0)
            }
            return Bundle.preferredLocalizations(from:values).compactMap { resourcesByLanguage[$0] }
        }
        func dictionary(_ url: URL) -> [String:Any]? {
            guard let data = try? Data(contentsOf:url) else { return nil }
            return (try? PropertyListSerialization.propertyList(from:data,format:nil)) as? [String:Any]
        }
        for group in preferred(languages) {
            var localized: [String:Any] = [:]
            for language in group {
                if let values = dictionary(resources.appendingPathComponent(language+".lproj/InfoPlist.strings")) { localized.merge(values) { _,mac in mac } }
            }
            if !localized.isEmpty { return localized }
        }
        if let table = dictionary(resources.appendingPathComponent("InfoPlist.loctable")) {
            let languages = table.compactMap { $0.value is [String:Any] ? $0.key : nil }
            for group in preferred(languages) {
                var localized: [String:Any] = [:]
                for language in group {
                    if let values = table[language] as? [String:Any] { localized.merge(values) { _,mac in mac } }
                }
                if !localized.isEmpty { return localized }
            }
        }
        return dictionary(resources.appendingPathComponent("InfoPlist.strings")) ?? [:]
    }

}

/// All catalogue artwork stays resident; two workers feed a bounded preparation queue.
@MainActor final class ArtworkQueue {
    struct Key: Hashable, Codable, Sendable { let id: String; let revision: String; let pixels: Int }
    private struct Request { let key: Key; let url: URL }
    private struct Prepared { let request: Request; let image: CGImage?; let current: Bool; let diskHit: Bool }
    private let disk: ShelfIconStore
    private let workers: OperationQueue = { let q = OperationQueue(); q.maxConcurrentOperationCount = 2; q.qualityOfService = .utility; return q }()
    private var cache: [Key:CGImage] = [:]
    private var latest: [String:CGImage] = [:]
    private var cachedKey: [String:Key] = [:]
    private var catalogue: [ShelfApplication] = []
    private var pending: [Request] = []
    private var active = Set<Key>()
    private var failures: [Key:TimeInterval] = [:]
    private var ready: [Prepared] = []
    private var delivering = false
    private var stopped = false
    private let motionWork = MotionWorkGate()
    var shouldDefer: () -> Bool {
        get { motionWork.shouldDefer }
        set { motionWork.shouldDefer = newValue }
    }
    private var wanted = Set<Key>()
    private var desired: [Request] = []
    private var desiredCursor = 0
    private var wantedIDs = Set<String>()
    private var readyKeys = Set<Key>()
    private var needsDiskPrune = false
    private var diskHits = 0
    private var preparedCount = 0
    var delivered: ((Set<Key>) -> Void)?
    var bytes: Int { latest.values.reduce(0) { $0+$1.bytesPerRow*$1.height } }
    var diagnostics: [String:Int] { ["active":active.count,"pending":pending.count,"cacheBytes":bytes,
        "cacheEntries":latest.count,"catalogueEntries":catalogue.count,"diskHits":diskHits,"prepared":preparedCount,"motionDeferred":motionWork.deferredCount] }
    init(directory: URL) {
        disk = ShelfIconStore(directory: directory)
    }
    // One 128-pixel rendition covers the 56-point artwork on standard and Retina
    // displays. Moving between screens never invalidates an already decoded icon.
    func key(_ app: ShelfApplication) -> Key {
        Key(id: app.id,revision: app.revision+"|"+app.url.absoluteString,pixels: 128)
    }
    func image(_ key: Key) -> CGImage? { cache[key] ?? latest[key.id] }
    func cachedCGImage(for app: ShelfApplication) -> CGImage? { image(key(app)) }
    func trimForMemoryPressure(retaining retainedIDs: Set<String>) {
        guard !retainedIDs.isEmpty else { return }
        cache = cache.filter { retainedIDs.contains($0.key.id) }
        latest = latest.filter { retainedIDs.contains($0.key) }
        cachedKey = cachedKey.filter { retainedIDs.contains($0.key) }
        ready.removeAll { !retainedIDs.contains($0.request.key.id) }
        readyKeys = Set(ready.filter(\.current).map { $0.request.key })
        var seen = Set<Key>()
        desired = catalogue.compactMap { app in
            guard retainedIDs.contains(app.id) else { return nil }
            let key = key(app)
            return seen.insert(key).inserted ? Request(key: key,url: app.url) : nil
        }
        wanted = Set(desired.map(\.key))
        wantedIDs = Set(desired.map { $0.key.id })
        desiredCursor = 0
        pending.removeAll(keepingCapacity: true)
        refillPending()
        pump()
    }
    func preload(_ applications: [ShelfApplication], prioritizing priorityIDs: Set<String>) {
        guard catalogue != applications else { return }
        catalogue = applications
        let ids = Set(applications.map(\.id))
        cache = cache.filter { ids.contains($0.key.id) }; latest = latest.filter { ids.contains($0.key) }
        failures = failures.filter { ids.contains($0.key.id) }
        cachedKey = cachedKey.filter { ids.contains($0.key) }
        needsDiskPrune = true
        let prioritized = priorityIDs.isEmpty ? [] : applications.filter { priorityIDs.contains($0.id) }
        request(prioritized)
    }
    func request(_ applications: [ShelfApplication]) {
        stopped = false
        var seen = Set<Key>()
        desired = (applications+catalogue).compactMap { app in
            let key = key(app)
            return seen.insert(key).inserted ? Request(key: key,url: app.url) : nil
        }
        wanted = Set(desired.map(\.key)); wantedIDs = Set(desired.map { $0.key.id })
        desiredCursor = 0; pending.removeAll(keepingCapacity: true)
        refillPending(); pump()
    }
    private func refillPending() {
        // Each catalogue entry is inspected once per priority change, not once per icon.
        while pending.count < 96 && desiredCursor < desired.count {
            let request = desired[desiredCursor]; desiredCursor += 1
            guard cache[request.key] == nil, !active.contains(request.key), !readyKeys.contains(request.key),
                  failures[request.key].map({ Date.timeIntervalSinceReferenceDate-$0 >= 30 }) ?? true else { continue }
            pending.append(request)
        }
    }
    func resume() { request([]) }
    func retryFailuresIfDue() {
        guard !stopped, failures.values.contains(where: { Date.timeIntervalSinceReferenceDate-$0 >= 30 }) else { return }
        request([])
    }
    func stop() { stopped = true; delivering = false; needsDiskPrune = false; motionWork.cancelPending(); desired.removeAll(); desiredCursor = 0; wanted.removeAll(); wantedIDs.removeAll(); pending.removeAll(); ready.removeAll(); readyKeys.removeAll() }
    private func pump() {
        guard !stopped else { return }
        // Finish at most the two already-running jobs. Do not feed further
        // decode/disk work or main-thread cache publication into an animation.
        if motionWork.deferIfNeeded(.artwork,{ [weak self] in self?.deliver() }) { return }
        while active.count < 2,
              let index = pending.firstIndex(where: { request in !active.contains(where: { $0.id == request.key.id }) }) {
            let request = pending.remove(at: index); active.insert(request.key)
            let disk = disk, needsFallback = latest[request.key.id] == nil
            workers.addOperation { [weak self] in
                let cached = disk.load(request.key,current: true)
                if cached == nil, needsFallback, let fallback = disk.load(request.key,current: false) {
                    DispatchQueue.main.async { [weak self] in
                        guard let self, !self.stopped else { return }
                        self.ready.append(Prepared(request: request,image: fallback,current: false,diskHit: true)); self.scheduleDelivery()
                    }
                }
                let image = cached ?? autoreleasepool { Self.prepare(request.url,pixels: request.key.pixels) }
                if cached == nil, let image { disk.save(image,key: request.key) }
                DispatchQueue.main.async { [weak self] in
                    guard let self else { return }
                    self.active.remove(request.key)
                    guard !self.stopped else { return }
                    self.readyKeys.insert(request.key)
                    self.ready.append(Prepared(request: request,image: image,current: true,diskHit: cached != nil))
                    self.scheduleDelivery(); self.pump()
                }
            }
        }
        if needsDiskPrune, active.isEmpty, pending.isEmpty, ready.isEmpty {
            needsDiskPrune = false
            let ids = Set(catalogue.map(\.id)), disk = disk
            workers.addBarrierBlock { disk.prune(retaining: ids) }
        }
    }
    private func scheduleDelivery() {
        guard !delivering else { return }; delivering = true
        DispatchQueue.main.async { [weak self] in self?.deliver() }
    }
    private func deliver() {
        guard !stopped else { return }
        if motionWork.deferIfNeeded(.artwork,{ [weak self] in self?.deliver() }) { return }
        let start = ProcessInfo.processInfo.systemUptime
        var changed = Set<Key>()
        while !ready.isEmpty && ProcessInfo.processInfo.systemUptime-start < 0.002 {
            let result = ready.removeFirst(), key = result.request.key
            if result.current { readyKeys.remove(key) }
            guard wantedIDs.contains(key.id) else { continue }
            if let image = result.image {
                if result.current && wanted.contains(key) {
                    if let previous = cachedKey[key.id], previous != key { cache.removeValue(forKey: previous) }
                    cachedKey[key.id] = key; cache[key] = image; latest[key.id] = image
                    changed.insert(key)
                    if result.diskHit { diskHits += 1 } else { preparedCount += 1 }
                } else if latest[key.id] == nil {
                    latest[key.id] = image; changed.insert(key)
                }
            } else { failures[key] = Date.timeIntervalSinceReferenceDate }
        }
        delivering = false
        if !changed.isEmpty { delivered?(changed) }
        refillPending(); pump()
        if !ready.isEmpty { scheduleDelivery() }
    }
    nonisolated static func prepare(_ url: URL, pixels: Int) -> CGImage? {
        guard FileManager.default.fileExists(atPath: url.path),
              let space = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(data: nil,width: pixels,height: pixels,bitsPerComponent: 8,bytesPerRow: pixels*4,space: space,bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        let icon = NSWorkspace.shared.icon(forFile: url.path)
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: context,flipped: false)
        icon.draw(in: NSRect(x: 0,y: 0,width: pixels,height: pixels),from: .zero,operation: .copy,fraction: 1)
        NSGraphicsContext.restoreGraphicsState()
        return context.makeImage()
    }
}

/// The window's public display link follows the display on cross-screen transfers.
/// Callbacks measure scheduled main-loop work, never rendered frames or photons.
@MainActor final class ShelfDisplayPulse: NSObject {
    private var link: CADisplayLink?
    private weak var owner: AnyObject?
    private let requiresOwner: Bool
    private let callback: (CADisplayLink) -> Void
    init(window: NSWindow, owner: AnyObject? = nil, callback: @escaping (CADisplayLink) -> Void) {
        self.owner = owner; self.requiresOwner = owner != nil
        self.callback = callback; super.init()
        let link = window.displayLink(target: self,selector: #selector(tick(_:)))
        ShelfMotionRate.configure(link)
        self.link = link; link.add(to: .main,forMode: .common)
    }
    @objc private func tick(_ link: CADisplayLink) {
        if requiresOwner && owner == nil { invalidate(); return }
        callback(link)
    }
    func invalidate() { link?.invalidate(); link = nil }
}
