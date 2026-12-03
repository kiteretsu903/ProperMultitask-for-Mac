import AppKit
import TaskbarCore

// These are projections of the catalogue. They never become the user's arrangement.
enum ShelfBrowseMode: String, Codable, CaseIterable { case custom, categories, list
    var title: String { switch self { case .custom: return "Home"; case .categories: return "Categories"; case .list: return "List" } }
}
struct ShelfBrowsePreferences: Codable {
    var mode: ShelfBrowseMode = .custom
    var categorySize: ShelfFolderSize = .nine
    var categoryOrder: [String] = []
    var categoryPlacement: ShelfCategoryPlacement?
    init() {}
    private enum CodingKeys: String, CodingKey { case mode, categorySize, categoryOrder, categoryPlacement }
    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy:CodingKeys.self)
        mode = try values.decodeIfPresent(ShelfBrowseMode.self,forKey:.mode) ?? .custom
        categorySize = try values.decodeIfPresent(ShelfFolderSize.self,forKey:.categorySize) ?? .nine
        categoryOrder = try values.decodeIfPresent([String].self,forKey:.categoryOrder) ?? []
        categoryPlacement = try values.decodeIfPresent(ShelfCategoryPlacement.self,forKey:.categoryPlacement)
    }
    static func load(from url: URL) -> Self {
        guard let data = try? Data(contentsOf:url), var value = try? JSONDecoder().decode(Self.self,from:data) else { return .init() }
        if value.categorySize == .small { value.categorySize = .nine }
        return value
    }
}
typealias ShelfCategoryPlacement = ShelfCategoryGridPlacement
enum ShelfTilePresentation { case grid, list, letterHeader, letterChoice }
enum ShelfLibrary {
    static func categoryApplications(_ apps: [ShelfApplication]) -> [ShelfCategoryApplication] {
        sorted(apps).map { app in
            let category = ShelfFolderNaming.name(categories:[app.category])
            let name = category == "New Folder" ? "Other" : category
            return .init(id:app.id,categoryID:"category:"+name,categoryName:name)
        }
    }
    static let letters = Array("ABCDEFGHIJKLMNOPQRSTUVWXYZ").map(String.init) + ["#"]
    static func letter(_ name: String) -> String {
        let clean = name.trimmingCharacters(in:.whitespacesAndNewlines)
        let latin = clean.applyingTransform(.toLatin,reverse:false) ?? clean
        let normalized = latin.folding(options:[.diacriticInsensitive,.widthInsensitive],locale:Locale(identifier:"en_US_POSIX")).uppercased()
        guard let first = normalized.first, first.isASCII, first >= "A", first <= "Z" else { return "#" }
        return String(first)
    }
    static func sorted(_ apps: [ShelfApplication]) -> [ShelfApplication] {
        apps.sorted { a,b in
            let order = a.name.localizedStandardCompare(b.name)
            return order == .orderedSame ? a.id < b.id : order == .orderedAscending
        }
    }
    static func sections(_ apps: [ShelfApplication]) -> [(letter:String,apps:[ShelfApplication])] {
        let groups = Dictionary(grouping:sorted(apps)) { letter($0.name) }
        return letters.compactMap { key in groups[key].map { (key,$0) } }
    }
    static func categories(_ apps: [ShelfApplication], size: ShelfFolderSize, order: [String] = []) -> ShelfArrangement {
        let groups = Dictionary(grouping:sorted(apps)) { app in
            let name = ShelfFolderNaming.name(categories:[app.category])
            return name == "New Folder" ? "Other" : name
        }
        let names = groups.keys.sorted { a,b in
            if a == "Other" { return false }; if b == "Other" { return true }
            return a.localizedStandardCompare(b) == .orderedAscending
        }
        var tree = ShelfArrangement()
        for name in names {
            let id = "category:" + name
            tree.root.append(id)
            tree.folders[id] = ShelfFolder(name:name,apps:groups[name]!.map(\.id),size:size)
        }
        var seen = Set<String>()
        tree.root = (order+tree.root).filter { tree.folders[$0] != nil && seen.insert($0).inserted }
        return tree
    }
}

// Normal retains the compact picker. Glass uses AppKit's actual tab control,
// including its selection, tracking, keyboard and accessibility behavior.
final class ShelfModePicker: NSView {
    let nativeTabs = NSSegmentedControl(labels: ShelfBrowseMode.allCases.map(\.title),trackingMode:.selectOne,target:nil,action:nil)
    var renderingMode: SurfaceRenderingMode = .normal {
        didSet {
            guard oldValue != renderingMode else { return }
            pendingNativeChange?.cancel(); pendingNativeChange = nil
            update(animated:false)
        }
    }
    static func backgroundColor(dark:Bool) -> NSColor {
        NSColor.black.withAlphaComponent(dark ? 0.20 : 0.055)
    }
    let plate = CALayer()
    private(set) var buttons: [NSButton] = []
    var changed: ((ShelfBrowseMode) -> Void)?
    private(set) var mode: ShelfBrowseMode = .custom
    private var pendingNativeChange: DispatchWorkItem?
    private var genieOpticsSuspended = false
    func setGenieOpticsSuspended(_ suspended: Bool) {
        genieOpticsSuspended = suspended
        update(animated:false,synchronizeSelection:false)
    }
    override init(frame: NSRect) {
        super.init(frame:frame); wantsLayer = true; layer?.addSublayer(plate)
        nativeTabs.target = self; nativeTabs.action = #selector(pickNative(_:))
        nativeTabs.segmentStyle = .automatic
        nativeTabs.segmentDistribution = .fillEqually
        if #available(macOS 26.0, *) { nativeTabs.controlSize = .extraLarge }
        else { nativeTabs.controlSize = .large }
        nativeTabs.font = .systemFont(ofSize:13)
        nativeTabs.setAccessibilityIdentifier("shelf-mode-tabs")
        nativeTabs.setAccessibilityLabel("App Panel view")
        if #available(macOS 26.0, *) { nativeTabs.borderShape = .capsule }
        if #available(macOS 27.0, *) { nativeTabs.role = .tabs }
        addSubview(nativeTabs)
        for (i,mode) in ShelfBrowseMode.allCases.enumerated() {
            let button = NSButton(title:mode.title,target:self,action:#selector(pick(_:)))
            button.tag = i; button.isBordered = false; button.font = .systemFont(ofSize:12,weight:.medium)
            button.setAccessibilityIdentifier("shelf-mode-"+mode.rawValue)
            addSubview(button); buttons.append(button)
        }
        update(animated:false)
    }
    required init?(coder:NSCoder) { fatalError() }
    func select(_ value: ShelfBrowseMode, animated: Bool = true) {
        guard mode != value else { return }
        pendingNativeChange?.cancel(); pendingNativeChange = nil
        mode = value; update(animated:animated)
    }
    @objc private func pick(_ sender:NSButton) { changed?(ShelfBrowseMode.allCases[sender.tag]) }
    @objc private func pickNative(_ sender:NSSegmentedControl) {
        guard ShelfBrowseMode.allCases.indices.contains(sender.selectedSegment) else { return }
        let value = ShelfBrowseMode.allCases[sender.selectedSegment]
        pendingNativeChange?.cancel()
        let change = DispatchWorkItem { [weak self] in
            self?.pendingNativeChange = nil
            self?.changed?(value)
        }
        pendingNativeChange = change
        // Finish native pointer tracking before rebuilding the collection.
        // Default-mode work stays outside AppKit's event-tracking loop.
        RunLoop.main.perform(inModes:[.default]) { change.perform() }
    }
    override func layout() { super.layout(); update(animated:false,synchronizeSelection:false) }
    override func viewDidChangeEffectiveAppearance() { super.viewDidChangeEffectiveAppearance(); update(animated:false,synchronizeSelection:false) }
    private func update(animated:Bool,synchronizeSelection:Bool = true) {
        let dark = effectiveAppearance.bestMatch(from:[.darkAqua,.aqua]) == .darkAqua
        let width = max(1,(bounds.width-8)/3), height = max(1,bounds.height-8)
        let glass = renderingMode.resolved == .liquidGlass
        let movingGlass = glass && genieOpticsSuspended
        nativeTabs.isHidden = !glass || movingGlass
        if nativeTabs.frame != bounds { nativeTabs.frame = bounds }
        let index = ShelfBrowseMode.allCases.firstIndex(of:mode) ?? 0
        // Layout/appearance invalidation can happen during a native press.
        // Only an explicit model change may replace its interactive selection.
        if synchronizeSelection && nativeTabs.selectedSegment != index { nativeTabs.selectedSegment = index }
        CATransaction.begin(); CATransaction.setDisableActions(true)
        plate.isHidden = glass
        buttons.forEach { $0.isHidden = glass && !movingGlass }
        layer?.cornerRadius = bounds.height/2
        layer?.backgroundColor = glass ? NSColor.clear.cgColor : Self.backgroundColor(dark:dark).cgColor
        let plateBounds = NSRect(x:0,y:0,width:width,height:height)
        let geometryChanged = plate.bounds != plateBounds
        plate.cornerRadius = height/2; plate.bounds = plateBounds
        plate.backgroundColor = (dark ? NSColor.white.withAlphaComponent(0.17) : NSColor.white.withAlphaComponent(0.9)).cgColor
        for (i,button) in buttons.enumerated() {
            button.frame = NSRect(x:4+CGFloat(i)*width,y:4,width:width,height:height)
            if movingGlass {
                let segmentWidth = bounds.width/CGFloat(buttons.count)
                button.frame = NSRect(x:CGFloat(i)*segmentWidth,y:0,width:segmentWidth,height:bounds.height)
            }
            button.font = movingGlass ? nativeTabs.font : .systemFont(ofSize:12,weight:.medium)
            button.contentTintColor = movingGlass || mode == ShelfBrowseMode.allCases[i] ? .labelColor : .secondaryLabelColor
            button.setAccessibilityValue(mode == ShelfBrowseMode.allCases[i] ? "Selected" : "")
        }
        CATransaction.commit()
        let position = NSPoint(x:4+(CGFloat(index)+0.5)*width,y:bounds.midY)
        if animated || geometryChanged || plate.position != position {
            ShelfInteractionMotion.set(plate,"position",NSValue(point:position),duration:0.24,animated:animated)
        }
    }
}
