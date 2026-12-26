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

    var applicationLabel: String { ([appName]+statuses).joined(separator:"\u{2002}") }
}

/// Frames are in flipped document coordinates. Row segments share one plate.
struct SwitcherLayout {
    static let margin: CGFloat = 16
    static let iconSize: CGFloat = 22
    static let iconInset: CGFloat = 12
    static let cardInset: CGFloat = 7
    static let imageInset = iconInset - cardInset
    static let plateRadius = iconInset + 8
    static let selectionRadius = plateRadius - cardInset
    static let thumbnailRadius = selectionRadius - imageInset
    static let titleHeight: CGFloat = 29
    static let capsuleIcon: CGFloat = 20
    static let capsuleInset: CGFloat = 10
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

    // Minimize row count, then squared widths (equivalent to variance for a fixed count).
    // Bound the search on the shortcut path. Large inventories use decreasing-width packing.
    private static func balanced(_ groups: [Plate], width: CGFloat, gap: CGFloat) -> [[Plate]] {
        if groups.isEmpty { return [] }
        let sorted = groups.sorted { $0.frame.width > $1.frame.width }
        var rows: [[Plate]] = [], spans: [CGFloat] = []
        for group in sorted {
            if let r = spans.firstIndex(where:{ $0 + gap + group.frame.width <= width }) {
                rows[r].append(group)
                spans[r] += gap + group.frame.width
            } else {
                rows.append([group])
                spans.append(group.frame.width)
            }
        }
        var best = rows
        var cost = spans.reduce(CGFloat.zero) { $0 + $1 * $1 }
        if rows.count > 1 {
            rows.removeAll()
            spans.removeAll()
            func consider() {
                let score = spans.reduce(CGFloat.zero) { $0 + $1 * $1 }
                if rows.count < best.count || score < cost {
                    best = rows
                    cost = score
                }
            }
            func place(_ i: Int) {
                if i == sorted.count { consider(); return }
                let group = sorted[i]
                var tried = Set<CGFloat>()
                for r in spans.indices {
                    let old = spans[r]
                    let next = old + gap + group.frame.width
                    if next > width || !tried.insert(old).inserted { continue }
                    spans[r] = next
                    rows[r].append(group)
                    place(i+1)
                    rows[r].removeLast()
                    spans[r] = old
                }
                if rows.count < best.count {
                    rows.append([group])
                    spans.append(group.frame.width)
                    place(i+1)
                    rows.removeLast()
                    spans.removeLast()
                }
            }
            if groups.count <= 10 {
                place(0)
            } else {
                // Try the same row count with the widest groups spread across rows.
                rows = Array(repeating:[],count:best.count)
                spans = Array(repeating:0,count:best.count)
                for group in sorted {
                    let r = spans.indices.min { spans[$0] < spans[$1] }!
                    let next = spans[r] + (rows[r].isEmpty ? 0 : gap) + group.frame.width
                    if next > width { break }
                    rows[r].append(group)
                    spans[r] = next
                }
                if rows.reduce(0,{ $0 + $1.count }) == groups.count { consider() }
            }
        }
        return best.map { $0.sorted { $0.range.lowerBound < $1.range.lowerBound } }
            .sorted { $0[0].range.lowerBound < $1[0].range.lowerBound }
    }

    init(items: [SwitcherItem], screen: CGSize, previewHeight: CGFloat) {
        let width = floor(screen.width * 0.9) - 2 * Self.margin
        let height = floor(screen.height * 0.92) - 2 * Self.margin
        let inset = Self.cardInset, gap: CGFloat = 14
        let header = Self.iconInset + Self.iconSize + Self.imageInset, line: CGFloat = 36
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
                let span = min(width,ceil(measured.width)+6+Self.capsuleIcon+Self.labelGap+2*Self.capsuleInset)
                if footer.isEmpty || footerWidth + gap + span > width {
                    footer.append([])
                    footerWidth = 0
                }
                footer[footer.count-1].append(Plate(frame:CGRect(x:0,y:0,width:span,height:32),
                    range:start..<(start+1),columns:1,kind:.application))
                footerWidth += (footerWidth == 0 ? 0 : gap) + span
                start += 1
                continue
            }
            let end = items[start...].firstIndex {
                if case .application = $0.id { return true }
                return $0.bundle != items[start].bundle
            } ?? items.count
            let range = start..<end
            groups.append((range,items[range].contains(where: \.canPreview) ? .tiles : .grid))
            start = end
        }
        var ordered: [SwitcherItem] = []
        var cards: [CGRect] = [], panels: [Plate] = []
        var usedWidth: CGFloat = 0, usedHeight: CGFloat = 0, visible: CGFloat = 0
        var bestVisibleCount = -1
        let chrome = header + inset + Self.imageInset + Self.titleHeight
        let target = min(previewHeight, max(90, height - chrome))
        for h in stride(from: target, through: max(90, target-20), by: -10) {
            let widths = items.map { item in
                let ratio = item.size.width / item.size.height
                let imageWidth = max(92, floor(h * min(ratio,2.8)))
                return min(width - 2*inset, imageWidth + 2*Self.imageInset)
            }
            let tileHeight = h + Self.imageInset + Self.titleHeight
            let maxLines = max(4,Int((tileHeight+rowGap)/(line+rowGap)))
            var rows: [[Plate]] = [], whole: [Plate] = []
            for (group,kind) in groups {
                var first = group.lowerBound
                while first < group.upperBound {
                    var last = first, span = 2*inset, columns = 1
                    var contentHeight = tileHeight
                    if kind == .grid {
                        columns = min(2,group.count)
                        last = min(group.upperBound,first+columns*maxLines)
                        span = min(width,CGFloat(columns)*156)
                        let lines = (last - first + columns - 1) / columns
                        contentHeight = CGFloat(lines)*(line+rowGap)-rowGap
                    } else {
                        while last < group.upperBound && span + widths[last] <= width {
                            span += widths[last]
                            last += 1
                        }
                    }
                    let frame = CGRect(x:0,y:0,width:span,height:header+contentHeight+inset)
                    let plate = Plate(frame:frame,range:first..<last,columns:columns,kind:kind)
                    if last == group.upperBound {
                        whole.append(plate)
                    } else {
                        // Keep segments of an oversized application adjacent and in window order.
                        rows += Self.balanced(whole,width:width,gap:gap)
                        whole.removeAll()
                        rows.append([plate])
                    }
                    first = last
                }
            }
            rows += Self.balanced(whole,width:width,gap:gap)
            rows += footer
            let rowWidths = rows.map { row in row.reduce(-gap) { $0 + gap + $1.frame.width } }
            let heights = rows.map { $0.map(\.frame.height).max()! }
            let totalHeight = heights.reduce(0,+) + CGFloat(rows.count-1)*gap
            // Use vertical space first. Shrink only to expose more windows in complete rows.
            var completeHeight: CGFloat = 0
            var visibleCount = 0
            for r in rows.indices {
                let bottom = completeHeight + (r == 0 ? 0 : gap) + heights[r]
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
            var y: CGFloat = 0
            for (r,row) in rows.enumerated() {
                var offset = floor((usedWidth-rowWidths[r])/2)
                for plate in row {
                    var frame = plate.frame.offsetBy(dx:offset,dy:y)
                    offset += frame.width + gap
                    var x = frame.minX + inset
                    switch plate.kind {
                    case .application:
                        cards.append(frame)
                    case .grid:
                        frame.size.height = heights[r]
                        let lines = CGFloat((plate.range.count + plate.columns - 1) / plate.columns)
                        let area = frame.height-header-inset+rowGap
                        let step = min(56,floor(area/lines))
                        let top = frame.minY + header + floor((area-step*lines)/2)
                        let column = (frame.width-2*inset+columnGap)/CGFloat(plate.columns)
                        for i in 0..<plate.range.count {
                            let (row,col) = i.quotientAndRemainder(dividingBy:plate.columns)
                            cards.append(CGRect(x:x+CGFloat(col)*column,y:top+CGFloat(row)*step,
                                                width:column-columnGap,height:step-rowGap))
                        }
                    case .tiles:
                        for i in plate.range {
                            cards.append(CGRect(x:x,y:y+header,width:widths[i],height:tileHeight))
                            x += widths[i]
                        }
                    }
                    let first = ordered.count
                    ordered.append(contentsOf:items[plate.range])
                    panels.append(Plate(frame:frame,range:first..<ordered.count,columns:plate.columns,kind:plate.kind))
                }
                y += heights[r]
                y += gap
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
        let grouped = Dictionary(grouping:recent,by: \.bundle)
        var seen = Set<String>()
        let ordered = recent.filter { seen.insert($0.bundle).inserted }.flatMap { grouped[$0.bundle]! }
        layout = SwitcherLayout(items:ordered,screen:screen,previewHeight:previewHeight)
        if direction > 0 {
            let previous = recent.first { $0.id != current } ?? recent[0]
            selected = layout.items.firstIndex { $0.id == previous.id }!
        } else {
            let index = layout.items.firstIndex { $0.id == current } ?? 0
            selected = (index + ordered.count - 1) % ordered.count
        }
    }

    mutating func navigate(_ command: SwitcherCommand) {
        let bundle = items[selected].bundle
        switch command {
        case .step(let delta):
            selected = (selected + delta + items.count) % items.count
        case .group(let delta):
            let starts = items.indices.filter { $0 == 0 || items[$0-1].bundle != items[$0].bundle }
            let group = starts.firstIndex { items[$0].bundle == bundle }!
            selected = starts[(group + delta + starts.count) % starts.count]
        case .within(let delta):
            let members = items.indices.filter { items[$0].bundle == bundle }
            selected = members[(members.firstIndex(of:selected)! + delta + members.count) % members.count]
        case .arrow(let dx,let dy):
            selected = layout.neighbor(of:selected,dx:dx,dy:dy)
        default: break
        }
    }
}
