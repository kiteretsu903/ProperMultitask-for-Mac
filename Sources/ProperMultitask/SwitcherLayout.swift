import AppKit
import TaskbarCore

enum SwitcherID: Hashable {
    case window(WindowIdentity)
    case application(NSRunningApplication)
}

struct SwitcherItem {
    let id: SwitcherID
    let bundle: String
    let appName: String
    let title: String
    let size: CGSize
    let statuses: [String]
    let canPreview: Bool

    enum Group: Hashable {
        case windows(String)
        case application(NSRunningApplication)
    }

    var group: Group {
        switch id {
        case .window: return .windows(bundle)
        case .application(let app): return .application(app)
        }
    }

    var applicationLabel: String { ([appName]+statuses).joined(separator:"\u{2002}") }
}

/// Frames are in flipped document coordinates. Each tile is independently selectable.
struct SwitcherLayout {
    static let margin: CGFloat = 16
    static let iconSize: CGFloat = PreviewLayout.titleIconSize
    static let previewInset: CGFloat = PreviewLayout.cardInset
    static let selectionInset: CGFloat = PreviewLayout.selectionInset
    static let cardContour = ConcentricCapsule(iconSide:iconSize,padding:PreviewLayout.titlePadding)
    static let previewContour = cardContour.inset(by:previewInset)
    static let selectionContour = cardContour.inset(by:-selectionInset)
    static let capsuleContour = ConcentricCapsule(iconSide:20,padding:6)
    static let capsuleTrailing: CGFloat = 10
    static let labelGap: CGFloat = 7

    struct Plate {
        let frame: CGRect
        let range: Range<Int>
        let columns: Int
        enum Kind { case tiles, grid, application }
        let kind: Kind
    }
    let items: [SwitcherItem]
    let plates: [Plate]
    let frames: [CGRect]
    let document: CGSize
    let viewport: CGSize

    init(items: [SwitcherItem], screen: CGSize, previewHeight: CGFloat) {
        let width = floor(screen.width * 0.9) - 2 * Self.margin
        let height = floor(screen.height * 0.92) - 2 * Self.margin
        let gap: CGFloat = 12, cardGap: CGFloat = 2, windowRowGap: CGFloat = 8, line: CGFloat = 38
        let rowGap: CGFloat = 2, columnGap: CGFloat = 4
        var groups: [(range: Range<Int>, kind: Plate.Kind)] = []
        var footer: [[Plate]] = []
        var footerWidth: CGFloat = 0
        var start = 0
        while start < items.count {
            if case .application = items[start].id {
                let text = items[start].applicationLabel as NSString
                let measured = text.size(withAttributes:[.font:NSFont.systemFont(ofSize:13,weight:.medium)])
                // Include the label cell's horizontal insets.
                let span = min(width,ceil(measured.width)+6+Self.capsuleContour.iconSide+Self.labelGap+Self.capsuleContour.padding+Self.capsuleTrailing)
                if footer.isEmpty || footerWidth + gap + span > width {
                    footer.append([])
                    footerWidth = 0
                }
                footer[footer.count-1].append(Plate(frame:CGRect(x:0,y:0,width:span,height:Self.capsuleContour.span),
                    range:start..<(start+1),columns:1,kind:.application))
                footerWidth += (footerWidth == 0 ? 0 : gap) + span
                start += 1
                continue
            }
            let end = items[start...].firstIndex { $0.group != items[start].group } ?? items.count
            let range = start..<end
            groups.append((range,items[range].contains(where: \.canPreview) ? .tiles : .grid))
            start = end
        }
        var ordered: [SwitcherItem] = []
        var cards: [CGRect] = [], panels: [Plate] = []
        var usedWidth: CGFloat = 0, usedHeight: CGFloat = 0, visible: CGFloat = 0
        var bestVisibleCount = -1
        let chrome = 2*Self.selectionInset + Self.cardContour.span + Self.previewInset
        let target = min(previewHeight, max(90, height - chrome))
        for h in stride(from: target, through: max(90, target-20), by: -10) {
            let tileHeight = h + chrome
            let maxLines = max(1,Int((tileHeight+rowGap)/(line+rowGap)))
            var rows: [[Plate]] = []
            var rowWidths: [CGFloat] = []
            for (group,kind) in groups {
                var first = group.lowerBound
                while first < group.upperBound {
                    let last: Int, columns: Int, span: CGFloat, contentHeight: CGFloat
                    if kind == .grid {
                        columns = min(2,group.count)
                        last = min(group.upperBound,first+columns*maxLines)
                        span = min(width,CGFloat(columns)*156)
                        let lines = (last - first + columns - 1) / columns
                        contentHeight = CGFloat(lines)*(line+rowGap)-rowGap
                    } else {
                        columns = 1
                        last = first+1
                        let size = items[first].size
                        let imageWidth = max(92,floor(h * min(size.width/size.height,2.8)))
                        span = min(width,imageWidth + 2*(Self.selectionInset + Self.previewInset))
                        contentHeight = tileHeight
                    }
                    // Flow across group boundaries. A continued text grid starts on the next row.
                    if rows.isEmpty || (kind == .grid && first > group.lowerBound) ||
                        rowWidths.last! + cardGap + span > width {
                        rows.append([])
                        rowWidths.append(0)
                    }
                    let r = rows.count-1
                    let x = rowWidths[r] + (rows[r].isEmpty ? 0 : cardGap)
                    let frame = CGRect(x:x,y:0,width:span,height:contentHeight)
                    rows[r].append(Plate(frame:frame,range:first..<last,columns:columns,kind:kind))
                    rowWidths[r] = frame.maxX
                    first = last
                }
            }
            let windowRows = rows.count
            rows += footer
            rowWidths += footer.map { row in row.reduce(-gap) { $0 + gap + $1.frame.width } }
            let heights = rows.map { $0.map(\.frame.height).max()! }
            var totalHeight: CGFloat = 0
            let origins = rows.indices.map { r in
                if r > 0 { totalHeight += r < windowRows ? windowRowGap : gap }
                let top = totalHeight
                totalHeight += heights[r]
                return top
            }
            // Use vertical space first. Shrink only to expose more windows in complete rows.
            var completeHeight: CGFloat = 0
            var visibleCount = 0
            for r in rows.indices {
                let bottom = origins[r] + heights[r]
                if bottom > height { break }
                visibleCount += rows[r].reduce(0) { $0 + $1.range.count }
                completeHeight = bottom
            }
            if visibleCount <= bestVisibleCount { continue }
            bestVisibleCount = visibleCount
            ordered.removeAll(keepingCapacity:true)
            cards.removeAll(keepingCapacity:true)
            panels.removeAll(keepingCapacity:true)
            usedHeight = totalHeight
            usedWidth = rowWidths.max()!
            visible = max(completeHeight,min(height,heights.max()!))
            for (r,row) in rows.enumerated() {
                var offset = floor((usedWidth-rowWidths[r])/2)
                for plate in row {
                    var frame = plate.frame.offsetBy(dx:offset,dy:origins[r])
                    if plate.kind == .application { offset += frame.width + gap }
                    if plate.kind == .grid {
                        frame.size.height = heights[r]
                        let lines = CGFloat((plate.range.count + plate.columns - 1) / plate.columns)
                        let area = frame.height+rowGap
                        let step = min(56,floor(area/lines))
                        let top = frame.minY + (area-step*lines)/2
                        let column = (frame.width+columnGap)/CGFloat(plate.columns)
                        for i in 0..<plate.range.count {
                            let (row,col) = i.quotientAndRemainder(dividingBy:plate.columns)
                            cards.append(CGRect(x:frame.minX+CGFloat(col)*column,y:top+CGFloat(row)*step,
                                                width:column-columnGap,height:step-rowGap))
                        }
                    } else {
                        cards.append(frame)
                    }
                    let first = ordered.count
                    ordered.append(contentsOf:items[plate.range])
                    panels.append(Plate(frame:frame,range:first..<ordered.count,columns:plate.columns,kind:plate.kind))
                }
            }
            if totalHeight <= height { break }
        }
        self.items = ordered
        plates = panels
        frames = cards
        document = CGSize(width:usedWidth,height:usedHeight)
        viewport = CGSize(width:usedWidth,height:visible)
    }

    func plate(for index: Int) -> CGRect {
        plates.first { $0.range.contains(index) }!.frame
    }

    func neighbor(of index: Int, dx: Int, dy: Int) -> Int {
        let origin = frames[index]
        let current = plates.first { $0.range.contains(index) }!
        if dy != 0, current.kind == .grid {
            let next = index + dy*current.columns
            if current.range.contains(next) { return next }
            if dy > 0, index+1 < current.range.upperBound, frames[index+1].midY > origin.midY { return index+1 }
        }
        let rows = plates.map { $0.frame.minY }
        let y = current.frame.minY
        let target = dy == 0 ? y : dy > 0 ? rows.first { $0 > y } : rows.last { $0 < y }
        let candidates = plates.filter { $0.frame.minY == target }.flatMap(\.range).filter {
            if current.range.contains($0), frames[$0].midY != origin.midY { return false }
            return dx == 0 || (frames[$0].midX-origin.midX)*CGFloat(dx)>0
        }
        return candidates.min { a,b in
            let l = frames[a], r = frames[b]
            let x1 = abs(l.midX-origin.midX), x2 = abs(r.midX-origin.midX)
            if x1 != x2 { return x1 < x2 }
            return abs(l.midY-origin.midY) < abs(r.midY-origin.midY)
        } ?? index
    }
}

struct SwitcherSession {
    var items: [SwitcherItem] { layout.items }
    let layout: SwitcherLayout
    var selected: Int

    init?(recent: [SwitcherItem], current: SwitcherID?, direction: Int, screen: CGSize, previewHeight: CGFloat) {
        guard !recent.isEmpty else { return nil }
        let grouped = Dictionary(grouping:recent,by: \.group)
        var seen = Set<SwitcherItem.Group>()
        let ordered = recent.filter { seen.insert($0.group).inserted }.flatMap { grouped[$0.group]! }
        layout = SwitcherLayout(items:ordered,screen:screen,previewHeight:previewHeight)
        if direction > 0 {
            let previousWindow = recent.first { item in
                guard case .window = item.id else { return false }
                return item.id != current
            }
            let previous = previousWindow ?? recent.first { $0.id != current } ?? recent[0]
            selected = layout.items.firstIndex { $0.id == previous.id }!
        } else {
            let index = layout.items.firstIndex { $0.id == current } ?? 0
            selected = (index + ordered.count - 1) % ordered.count
        }
    }

    var selectionAnnouncement: String {
        let item = items[selected]
        var parts = [item.appName]
        if item.title != item.appName { parts.append(item.title) }
        parts += item.statuses
        parts.append(L10n.fmt("%lld of %lld", selected + 1, items.count))
        return parts.joined(separator: ", ")
    }

    var openingPreviews: [WindowIdentity] {
        let plate = layout.plate(for:selected)
        let target = plate.height <= layout.viewport.height ? plate : layout.frames[selected]
        let top = max(0,target.maxY-layout.viewport.height)
        let visible = CGRect(origin:CGPoint(x:0,y:top),size:layout.viewport)
        var ids: [WindowIdentity] = []
        for plate in layout.plates where plate.kind == .tiles && visible.intersects(plate.frame) {
            let index = plate.range.lowerBound
            if items[index].canPreview, case .window(let id) = items[index].id {
                if index == selected { ids.insert(id,at:0) } else { ids.append(id) }
            }
        }
        return ids
    }

    mutating func navigate(_ command: SwitcherCommand) {
        switch command {
        case .step(let delta):
            selected = (selected + delta + items.count) % items.count
        case .group(let delta):
            let starts = items.indices.filter { $0 == 0 || items[$0-1].group != items[$0].group }
            let group = starts.lastIndex { $0 <= selected }!
            selected = starts[(group + delta + starts.count) % starts.count]
        case .within(let delta):
            let members = items.indices.filter { items[$0].group == items[selected].group }
            selected = members[(members.firstIndex(of:selected)! + delta + members.count) % members.count]
        case .arrow(let dx,let dy):
            selected = layout.neighbor(of:selected,dx:dx,dy:dy)
        default: break
        }
    }
}
