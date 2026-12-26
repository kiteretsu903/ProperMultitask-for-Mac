import AppKit
import SwiftUI
import TaskbarCore

private final class SwitcherDocument: NSView {
    override var isFlipped: Bool { true }
}

@MainActor final class SwitcherPanel {
    private let panel: PreviewPanel
    private let scroll = NSScrollView()
    private let document = SwitcherDocument()
    private let layout: SwitcherLayout
    private let items: [SwitcherItem]
    private let snapshots: SnapshotService
    private let dark: Bool
    private let reduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
    private var highlight = NSView()
    private var selection: Int?
    private var images: [Int:NSImageView] = [:]
    private var captures: [Int:Task<Void,Never>] = [:]
    private var observer: NSObjectProtocol?
    private var pointer = NSEvent.mouseLocation

    init(session: SwitcherSession, screen: NSScreen, controller: TaskbarController) {
        let style = controller.settings.style
        dark = style.dark
        snapshots = controller.snapshots
        layout = session.layout
        items = session.items
        let visible = screen.visibleFrame
        let size = CGSize(width:layout.viewport.width+24,height:layout.viewport.height+24)
        let frame = CGRect(x:floor(visible.midX-size.width/2),y:floor(visible.midY-size.height/2),
                           width:size.width,height:size.height)
        _ = TaskbarGlassAppearance.isPreviewInstalled
        panel = PreviewPanel(contentRect:frame,styleMask:[.borderless,.nonactivatingPanel],backing:.buffered,defer:false)
        panel.title = L10n.tr("Window Switcher")
        panel.level = .popUpMenu
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.prefersActiveGlass = style.usesLiquidGlass
        panel.appearance = style.appearance
        panel.animationBehavior = .none
        panel.hidesOnDeactivate = false
        panel.acceptsMouseMovedEvents = true
        panel.collectionBehavior = [.canJoinAllSpaces,.fullScreenAuxiliary,.transient,.ignoresCycle]
        let content = NSView(frame:CGRect(origin:.zero,size:size))
        content.wantsLayer = true
        panel.contentView = content
        let glass = NSHostingView(rootView: PreviewPlate(style:style,radius:28)
            .overlay(RoundedRectangle(cornerRadius:28,style:.continuous)
                .fill(Color.black.opacity(style.dark ? 0.22 : 0.18))))
        glass.frame = content.bounds
        content.addSubview(glass)
        scroll.frame = content.bounds.insetBy(dx:12,dy:12)
        scroll.drawsBackground = false
        scroll.automaticallyAdjustsContentInsets = false
        scroll.hasVerticalScroller = layout.document.height > layout.viewport.height
        scroll.scrollerStyle = .overlay
        scroll.autohidesScrollers = true
        document.frame = CGRect(origin:.zero,size:layout.document)
        document.wantsLayer = true
        scroll.documentView = document
        content.addSubview(scroll)
        snapshots.beginPreviewSession()
        for plate in layout.plates {
            let group = NSView(frame:plate.frame)
            group.wantsLayer = true
            group.layer?.cornerRadius = 19
            group.layer?.cornerCurve = .continuous
            group.layer?.backgroundColor = NSColor.white.withAlphaComponent(dark ? 0.115 : 0.31).cgColor
            document.addSubview(group)
            let first = items[plate.range.lowerBound]
            let icon: NSImage?
            switch first.id {
            case .window(let id): icon = controller.appIcons[TaskbarAppIdentity(id)]
            case .application(let app): icon = app.icon
            }
            let image = icon ?? TaskbarIconCache.fallbackApplicationIcon
            let logo = NSImageView(image:image)
            logo.frame = CGRect(x:plate.frame.minX+14,y:plate.frame.minY+8,width:23,height:23)
            logo.imageScaling = .scaleProportionallyUpOrDown
            document.addSubview(logo)
            let header = label(first.appName,frame:CGRect(x:plate.frame.minX+43,y:plate.frame.minY+11,
                                                          width:plate.frame.width-56,height:18))
            header.font = .systemFont(ofSize:13,weight:.semibold)
            for i in plate.range {
                let item = items[i], card = layout.frames[i]
                let box = CGRect(x:card.minX+8,y:card.minY+8,width:card.width-16,height:card.height-44)
                let thumbnail = NSImageView(frame:box.insetBy(dx:0,dy:box.height*0.14))
                thumbnail.wantsLayer = true
                thumbnail.layer?.cornerRadius = 10
                thumbnail.layer?.cornerCurve = .continuous
                thumbnail.layer?.masksToBounds = true
                thumbnail.image = image
                thumbnail.imageScaling = .scaleProportionallyUpOrDown
                thumbnail.setAccessibilityLabel(item.title)
                document.addSubview(thumbnail)
                if case .window(let id) = item.id {
                    images[i] = thumbnail
                    if let cached = snapshots.cached(id) { showImage(cached,at:i) }
                    let title = label(item.title,frame:CGRect(x:card.minX+8,y:box.maxY+8,width:card.width-16,height:18))
                    title.alignment = .center
                } else {
                    thumbnail.frame = card.insetBy(dx:8,dy:card.height*0.18)
                }
                if let status = item.status {
                    let badge = label(status,frame:.zero)
                    badge.font = .systemFont(ofSize:11,weight:.medium)
                    badge.maximumNumberOfLines = 2
                    badge.textColor = .white
                    badge.alignment = .center
                    badge.wantsLayer = true
                    badge.layer?.cornerRadius = 8
                    badge.layer?.backgroundColor = NSColor.black.withAlphaComponent(0.72).cgColor
                    let width = min(box.width-14,badge.intrinsicContentSize.width+14)
                    if width < badge.intrinsicContentSize.width {
                        badge.lineBreakMode = .byWordWrapping
                        badge.preferredMaxLayoutWidth = width-6
                    }
                    let height = max(18,badge.intrinsicContentSize.height+2)
                    badge.frame = CGRect(x:box.minX+7,y:box.maxY-height-7,width:width,height:height)
                }
            }
        }
        select(session.selected)
        observer = NotificationCenter.default.addObserver(forName:NSView.boundsDidChangeNotification,
            object:scroll.contentView,queue:.main) { [weak self] _ in
                MainActor.assumeIsolated { self?.loadVisible() }
            }
        loadVisible()
        if !reduceMotion {
            ScaleFadeMotion.animate(content.layer!,key:"switcher",duration:0.14,timing:CAMediaTimingFunction(name:.easeOut),
                fromOpacity:0,fromTransform:ScaleFadeMotion.centeredScaleTransform(0.96,in:size))
        }
        panel.orderFrontRegardless()
    }

    private func animate(_ layer: CALayer, _ key: String, from: Any, duration: TimeInterval) {
        let motion = CABasicAnimation(keyPath:key)
        motion.fromValue = from
        motion.duration = duration
        motion.timingFunction = CAMediaTimingFunction(name:.easeOut)
        ShelfMotionRate.configure(motion)
        layer.add(motion,forKey:key)
    }

    private func label(_ text: String, frame: CGRect) -> NSTextField {
        let field = NSTextField(labelWithString:text)
        field.font = .systemFont(ofSize:12,weight:.medium)
        field.lineBreakMode = .byTruncatingMiddle
        field.textColor = dark ? .white : .black
        field.frame = frame
        document.addSubview(field)
        return field
    }

    private func showImage(_ image: NSImage, at index: Int) {
        let card = layout.frames[index]
        let view = images[index]!
        view.layer?.backgroundColor = NSColor.black.withAlphaComponent(0.07).cgColor
        view.image = image
        view.frame = CGRect(x:card.minX+8,y:card.minY+8,width:card.width-16,height:card.height-44)
    }

    private func loadVisible() {
        for (i,view) in images where captures[i] == nil && document.visibleRect.intersects(view.frame) {
            guard case .window(let id) = items[i].id else { continue }
            captures[i] = Task { [weak self,snapshots] in
                if let image = await snapshots.capture(id), !Task.isCancelled { self?.showImage(image,at:i) }
            }
        }
    }

    func select(_ index: Int) {
        let frame = layout.frames[index]
        document.scrollToVisible(layout.plate(for:index))
        guard selection != index else { return }
        let sameGroup = selection.map { items[$0].bundle == items[index].bundle } ?? false
        let animated = selection != nil && !reduceMotion
        selection = index
        if sameGroup {
            let layer = highlight.layer!
            let start = layer.presentation() ?? layer
            let position = start.position, bounds = start.bounds
            highlight.frame = frame
            if animated {
                animate(layer,"position",from:position,duration:0.09)
                animate(layer,"bounds",from:bounds,duration:0.09)
            }
            return
        }
        let old = highlight
        highlight = NSView(frame:frame)
        highlight.wantsLayer = true
        let layer = highlight.layer!
        layer.cornerRadius = 14
        layer.cornerCurve = .continuous
        layer.backgroundColor = NSColor.white.withAlphaComponent(dark ? 0.29 : 0.77).cgColor
        layer.borderColor = NSColor.white.withAlphaComponent(dark ? 0.6 : 0.98).cgColor
        layer.borderWidth = 1.2
        layer.shadowColor = NSColor.black.cgColor
        layer.shadowOpacity = dark ? 0.12 : 0.26
        layer.shadowRadius = 4
        layer.shadowOffset = .zero
        document.addSubview(highlight,positioned:.below,relativeTo:nil)
        if animated {
            CATransaction.begin()
            CATransaction.setCompletionBlock { old.removeFromSuperview() }
            let outgoing = old.layer!
            let opacity = outgoing.presentation()?.opacity ?? outgoing.opacity
            outgoing.opacity = 0
            animate(outgoing,"opacity",from:opacity,duration:0.09)
            animate(layer,"opacity",from:0,duration:0.09)
            CATransaction.commit()
        } else { old.removeFromSuperview() }
    }

    func hit(at point: CGPoint, click: Bool) -> Int? {
        guard click || point != pointer else { return nil }
        pointer = point
        let local = document.convert(panel.convertPoint(fromScreen:point),from:nil)
        guard document.visibleRect.contains(local) else { return nil }
        return layout.frames.firstIndex { $0.contains(local) }
    }

    func dismiss() {
        if let observer { NotificationCenter.default.removeObserver(observer) }
        for task in captures.values { task.cancel() }
        panel.ignoresMouseEvents = true
        if reduceMotion { panel.orderOut(nil); return }
        let layer = panel.contentView!.layer!
        let opacity = layer.presentation()?.opacity ?? layer.opacity
        layer.removeAnimation(forKey:"switcher-opacity")
        CATransaction.begin()
        CATransaction.setCompletionBlock { [panel] in panel.orderOut(nil) }
        layer.opacity = 0
        animate(layer,"opacity",from:opacity,duration:0.1)
        CATransaction.commit()
    }
}
