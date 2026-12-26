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
    let status: String?
}

/// Frames are in flipped document coordinates. Row segments share one plate.
struct SwitcherLayout {
    struct Plate {
        let frame: CGRect
        let range: Range<Int>
    }
    let plates: [Plate]
    let frames: [CGRect]
    let document: CGSize
    let viewport: CGSize

    init(items: [SwitcherItem], screen: CGSize) {
        let width = floor(screen.width * 0.9) - 24
        let height = floor(screen.height * 0.8) - 24
        var groups: [Range<Int>] = []
        var start = 0
        while start < items.count {
            let end = items[start...].firstIndex { $0.bundle != items[start].bundle } ?? items.count
            groups.append(start..<end)
            start = end
        }
        var cards: [CGRect] = [], panels: [Plate] = []
        var usedWidth: CGFloat = 0, usedHeight: CGFloat = 0, plateHeight: CGFloat = 0
        for h in stride(from: CGFloat(180), through: 90, by: -10) {
            let widths = items.map { item in
                let ratio = item.size.width / item.size.height
                return min(width - 16, max(158, floor(h * min(ratio,2)) + 16))
            }
            let rowHeight = h + 90
            var rows: [[Range<Int>]] = [[]]
            var rowWidths: [CGFloat] = [0]
            for group in groups {
                var first = group.lowerBound
                while first < group.upperBound {
                    var last = first, span: CGFloat = 16
                    while last < group.upperBound {
                        let next = span + widths[last] + (last == first ? 0 : 5)
                        if next > width { break }
                        span = next
                        last += 1
                    }
                    let row = rows.count - 1
                    if rowWidths[row] > 0 && rowWidths[row] + 12 + span > width {
                        rows.append([first..<last])
                        rowWidths.append(span)
                    } else {
                        rows[row].append(first..<last)
                        rowWidths[row] += span + (rowWidths[row] == 0 ? 0 : 12)
                    }
                    first = last
                }
            }
            usedHeight = CGFloat(rows.count) * (rowHeight + 12) - 12
            if h > 90 && (usedHeight > height || (items.count <= 4 && rows.count > 1)) { continue }
            plateHeight = rowHeight
            usedWidth = rowWidths.max()!
            for (index,row) in rows.enumerated() {
                var x = floor((usedWidth - rowWidths[index])/2)
                let y = CGFloat(index) * (rowHeight + 12)
                for segment in row {
                    let left = x
                    x += 8
                    for i in segment {
                        cards.append(CGRect(x:x,y:y+38,width:widths[i],height:rowHeight-46))
                        x += widths[i]+5
                    }
                    x += 3
                    panels.append(Plate(frame:CGRect(x:left,y:y,width:x-left,height:rowHeight),range:segment))
                    x += 12
                }
            }
            break
        }
        plates = panels
        frames = cards
        document = CGSize(width:usedWidth,height:usedHeight)
        let visibleRows = floor((height+12)/(plateHeight+12))
        let completeRows = visibleRows > 0 ? visibleRows*(plateHeight+12)-12 : height
        viewport = CGSize(width:usedWidth,height:min(completeRows,usedHeight))
    }

    func plate(for index: Int) -> CGRect {
        plates.first { $0.range.contains(index) }!.frame
    }

    func neighbor(of index: Int, dx: Int, dy: Int) -> Int {
        let origin = frames[index]
        let candidates = frames.indices.filter { i in
            let f = frames[i]
            return dy == 0 ? f.midY == origin.midY && (f.midX-origin.midX)*CGFloat(dx)>0
                : (f.midY-origin.midY)*CGFloat(dy)>0
        }
        return candidates.min { a,b in
            let l = frames[a], r = frames[b]
            if l.midY != r.midY { return abs(l.midY-origin.midY) < abs(r.midY-origin.midY) }
            return abs(l.midX-origin.midX) < abs(r.midX-origin.midX)
        } ?? index
    }
}

struct SwitcherSession {
    let items: [SwitcherItem]
    let layout: SwitcherLayout
    var selected: Int

    init?(recent: [SwitcherItem], current: SwitcherID?, direction: Int, screen: CGSize) {
        guard !recent.isEmpty else { return nil }
        let grouped = Dictionary(grouping:recent,by: \.bundle)
        var seen = Set<String>()
        let ordered = recent.filter { seen.insert($0.bundle).inserted }.flatMap { grouped[$0.bundle]! }
        items = ordered
        layout = SwitcherLayout(items:ordered,screen:screen)
        if direction > 0 {
            let previous = recent.first { $0.id != current } ?? recent[0]
            selected = ordered.firstIndex { $0.id == previous.id }!
        } else {
            let index = ordered.firstIndex { $0.id == current } ?? 0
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
