import AppKit
import TaskbarCore

// These are projections of the catalogue. They never become the user's arrangement.
enum ShelfBrowseMode: String, Codable, CaseIterable { case custom, categories, list
    var title: String { switch self { case .custom: return "Custom"; case .categories: return "Categories"; case .list: return "List" } }
}
struct ShelfBrowsePreferences: Codable {
    var mode: ShelfBrowseMode = .custom
    var categorySize: ShelfFolderSize = .nine
    static func load(from url: URL) -> Self {
        guard let data = try? Data(contentsOf:url), var value = try? JSONDecoder().decode(Self.self,from:data) else { return .init() }
        if value.categorySize == .small { value.categorySize = .nine }
        return value
    }
}
enum ShelfTilePresentation { case grid, list, letterHeader, letterChoice }
enum ShelfLibrary {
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
    static func categories(_ apps: [ShelfApplication], size: ShelfFolderSize) -> ShelfArrangement {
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
        return tree
    }
}

// A compact, borderless capsule. AppKit buttons retain keyboard/VoiceOver support;
// only the selection plate is animated by Core Animation.
final class ShelfModePicker: NSView {
    let plate = CALayer()
    private(set) var buttons: [NSButton] = []
    var changed: ((ShelfBrowseMode) -> Void)?
    private(set) var mode: ShelfBrowseMode = .custom
    override init(frame: NSRect) {
        super.init(frame:frame); wantsLayer = true; layer?.addSublayer(plate)
        for (i,mode) in ShelfBrowseMode.allCases.enumerated() {
            let button = NSButton(title:mode.title,target:self,action:#selector(pick(_:)))
            button.tag = i; button.isBordered = false; button.font = .systemFont(ofSize:12,weight:.medium)
            button.setAccessibilityIdentifier("shelf-mode-"+mode.rawValue)
            addSubview(button); buttons.append(button)
        }
        update(animated:false)
    }
    required init?(coder:NSCoder) { fatalError() }
    func select(_ value: ShelfBrowseMode, animated: Bool = true) { mode = value; update(animated:animated) }
    @objc private func pick(_ sender:NSButton) { changed?(ShelfBrowseMode.allCases[sender.tag]) }
    override func layout() { super.layout(); update(animated:false) }
    override func viewDidChangeEffectiveAppearance() { super.viewDidChangeEffectiveAppearance(); update(animated:false) }
    private func update(animated:Bool) {
        let dark = effectiveAppearance.bestMatch(from:[.darkAqua,.aqua]) == .darkAqua
        let width = max(1,(bounds.width-8)/3), height = max(1,bounds.height-8)
        CATransaction.begin(); CATransaction.setDisableActions(true)
        layer?.cornerRadius = bounds.height/2
        layer?.backgroundColor = (dark ? NSColor.black.withAlphaComponent(0.20) : NSColor.black.withAlphaComponent(0.055)).cgColor
        plate.cornerRadius = height/2; plate.bounds = NSRect(x:0,y:0,width:width,height:height)
        plate.backgroundColor = (dark ? NSColor.white.withAlphaComponent(0.17) : NSColor.white.withAlphaComponent(0.9)).cgColor
        for (i,button) in buttons.enumerated() {
            button.frame = NSRect(x:4+CGFloat(i)*width,y:4,width:width,height:height)
            button.contentTintColor = mode == ShelfBrowseMode.allCases[i] ? .labelColor : .secondaryLabelColor
            button.setAccessibilityValue(mode == ShelfBrowseMode.allCases[i] ? "Selected" : "")
        }
        CATransaction.commit()
        let index = ShelfBrowseMode.allCases.firstIndex(of:mode) ?? 0
        ShelfInteractionMotion.set(plate,"position",NSValue(point:NSPoint(x:4+(CGFloat(index)+0.5)*width,y:bounds.midY)),duration:0.16,animated:animated)
    }
}
