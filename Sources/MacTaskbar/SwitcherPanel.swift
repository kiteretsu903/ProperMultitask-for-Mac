import AppKit
import SwiftUI
import AVFoundation
import TaskbarCore

struct SwitcherShape: InsettableShape {
    let contour: ConcentricCapsule
    var insetAmount: CGFloat = 0

    func inset(by amount: CGFloat) -> Self {
        Self(contour:contour,insetAmount:insetAmount+amount)
    }

    func path(in rect: CGRect) -> Path {
        Path(contour.inset(by:insetAmount).path(in:rect.insetBy(dx:insetAmount,dy:insetAmount)))
    }
}

struct SwitcherPlate: View {
    static let shape = SwitcherShape(contour:SwitcherLayout.selectionContour.inset(by:-SwitcherLayout.margin))
    let style: TaskbarStyle

    var body: some View {
        PreviewPlate(style:style,shape:Self.shape)
            .overlay {
                if !style.usesLiquidGlass {
                    Self.shape.fill(style.dark ? Color.black.opacity(0.32) : Color.gray.opacity(0.16))
                }
            }
            .shadow(color:.black.opacity(style.dark ? 0.22 : 0.16),radius:12,y:3)
    }
}

struct SwitcherHighlight: View {
    let contour: ConcentricCapsule
    let style: TaskbarStyle

    var body: some View {
        let shape = SwitcherShape(contour:contour)
        let fill = style.dark ? Color.white.opacity(style.usesLiquidGlass ? 0.23 : 0.28) : Color.black.opacity(0.18)
        if style.usesLiquidGlass, #available(macOS 26, *) {
            let glass = style.dark ? Glass.regular : .clear
            shape.fill(fill)
                .overlay {
                    Color.clear.glassEffect(glass.tint(.white.opacity(style.dark ? 0.18 : 0.48)), in:shape)
                        .mask(shape.strokeBorder(lineWidth:2))
                }
        } else {
            shape.fill(fill)
                .overlay(shape.strokeBorder(.white.opacity(style.dark ? 0.18 : 0.38),lineWidth:0.5))
        }
    }
}

private final class SwitcherDocument: NSView {
    override var isFlipped: Bool { true }
}

private final class SwitcherThumbnail: NSView {
    private let outline = NSView()
    private let image = NSImageView()
    private var messageCenter: CGFloat

    init(frame: CGRect, size: CGSize, style: TaskbarStyle, cached: NSImage?, statuses: [String]) {
        messageCenter = frame.height/2
        super.init(frame:frame)
        wantsLayer = true
        outline.frame = bounds
        image.frame = AVMakeRect(aspectRatio:size,insideRect:bounds)
        outline.wantsLayer = true
        image.wantsLayer = true
        addSubview(outline)
        addSubview(image)
        let dark = style.dark
        outline.layer!.backgroundColor = NSColor(white:dark ? 0.22 : 0.83,alpha:dark ? 0.24 : 0.18).cgColor
        image.imageScaling = .scaleProportionallyUpOrDown
        image.image = cached
        outline.alphaValue = cached == nil ? 1 : 0
        image.alphaValue = cached == nil ? 0 : 1
        if !statuses.isEmpty {
            let maxWidth = bounds.width-8, gap: CGFloat = 3
            var rows: [[NSTextField]] = [[]]
            var widths: [CGFloat] = [0]
            for status in statuses {
                let badge = NSTextField(labelWithString:status)
                badge.font = .systemFont(ofSize:11)
                badge.textColor = .white
                badge.alignment = .center
                if badge.intrinsicContentSize.width+10 > maxWidth {
                    badge.font = .systemFont(ofSize:10)
                }
                badge.sizeToFit()
                let width = min(maxWidth,badge.frame.width+10)
                if widths.last! > 0 && widths.last!+gap+width > maxWidth {
                    rows.append([])
                    widths.append(0)
                }
                let row = rows.count-1
                widths[row] += (rows[row].isEmpty ? 0 : gap)+width
                badge.frame.size.width = width
                rows[row].append(badge)
            }
            // Reserve one text line between the title bar and the top row.
            let count = CGFloat(rows.count)
            let height = min(18,floor((bounds.height-6-16-gap*(count-1))/count))
            var y: CGFloat = 6
            for row in rows.indices.reversed() {
                var x = bounds.midX-widths[row]/2
                for badge in rows[row] {
                    let capsule = NSView(frame:CGRect(x:x,y:y,width:badge.frame.width,height:height))
                    capsule.wantsLayer = true
                    capsule.layer!.cornerCurve = .continuous
                    capsule.layer!.cornerRadius = height/2
                    capsule.layer!.backgroundColor = NSColor.black.withAlphaComponent(style.usesLiquidGlass ? 0.65 : 0.72).cgColor
                    badge.frame.origin = CGPoint(x:0,y:(height-badge.frame.height)/2)
                    capsule.addSubview(badge)
                    addSubview(capsule)
                    x = capsule.frame.maxX+gap
                }
                y += height+gap
            }
            messageCenter = (y-gap+bounds.height)/2
        }
    }

    required init?(coder: NSCoder) { fatalError() }

    var hasImage: Bool { image.image != nil }

    func showUnavailable() {
        guard image.image == nil else { return }
        let message = NSTextField(labelWithString:L10n.tr("No Preview"))
        message.font = .systemFont(ofSize:11)
        message.textColor = .secondaryLabelColor
        message.alignment = .center
        message.frame = CGRect(x:0,y:floor(messageCenter)-8,width:bounds.width,height:16)
        outline.addSubview(message)
    }

    func show(_ snapshot: NSImage, animated: Bool, delay: TimeInterval) {
        guard snapshot !== image.image else { return }
        let cold = image.image == nil
        image.image = snapshot
        image.alphaValue = 1
        outline.alphaValue = 0
        guard animated else { return }
        if cold {
            let fade = CABasicAnimation(keyPath:"opacity")
            fade.beginTime = CACurrentMediaTime()+delay
            fade.fillMode = .backwards
            fade.duration = 0.22
            fade.timingFunction = CAMediaTimingFunction(name:.easeInEaseOut)
            ShelfMotionRate.configure(fade)
            fade.fromValue = 0
            image.layer!.add(fade,forKey:"opacity")
            fade.fromValue = 1
            outline.layer!.add(fade,forKey:"opacity")
        } else {
            let fade = CATransition()
            fade.type = .fade
            fade.duration = 0.12
            ShelfMotionRate.configure(fade)
            image.layer!.add(fade,forKey:"contents")
        }
    }
}

@MainActor final class SwitcherPanel {
    private let panel: PreviewPanel
    private let scroll = NSScrollView()
    private let document = SwitcherDocument()
    private let layout: SwitcherLayout
    private let items: [SwitcherItem]
    private let snapshots: SnapshotService
    private let style: TaskbarStyle
    private var dark: Bool { style.dark }
    private var shadowMargin: CGFloat { style.usesLiquidGlass ? SwitcherLayout.margin : 0 }
    private var visibleTiles: CGRect {
        document.convert(scroll.contentView.bounds,from:scroll.contentView).insetBy(dx:shadowMargin,dy:shadowMargin)
    }
    private let reduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
    private var highlight = NSView()
    private var selection: Int?
    private var titles: [Int:NSTextField] = [:]
    private var images: [Int:SwitcherThumbnail] = [:]
    private var selectionRefresh: Task<Void,Never>?
    private var nextReveal: CFTimeInterval = 0
    private var captures: [Int:Task<Void,Never>] = [:]
    private var observer: NSObjectProtocol?
    private var pointer = NSEvent.mouseLocation

    init(session: SwitcherSession, screen: NSScreen, controller: TaskbarController) {
        style = controller.settings.style
        snapshots = controller.snapshots
        layout = session.layout
        items = session.items
        let visible = screen.visibleFrame
        let margin = SwitcherLayout.margin + PreviewChrome.shadowInset
        let size = CGSize(width:layout.viewport.width+2*margin,height:layout.viewport.height+2*margin)
        let frame = CGRect(x:floor(visible.midX-size.width/2),y:floor(visible.midY-size.height/2),
                           width:size.width,height:size.height)
        _ = TaskbarGlassAppearance.isPreviewInstalled
        panel = PreviewPanel(contentRect:frame,styleMask:[.borderless,.nonactivatingPanel],backing:.buffered,defer:false)
        panel.title = L10n.tr("Window Switcher")
        panel.level = .popUpMenu
        panel.isOpaque = false
        panel.hasShadow = false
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
        let style = self.style
        let glass = NSHostingView(rootView:SwitcherPlate(style:style).padding(PreviewChrome.shadowInset))
        glass.frame = content.bounds
        content.addSubview(glass)
        // Give glass shadows the panel margin without changing the tile coordinates.
        let bleed = shadowMargin
        scroll.frame = content.bounds.insetBy(dx:margin-bleed,dy:margin-bleed)
        scroll.drawsBackground = false
        scroll.automaticallyAdjustsContentInsets = false
        scroll.hasVerticalScroller = layout.document.height > layout.viewport.height
        scroll.scrollerStyle = .overlay
        scroll.autohidesScrollers = true
        if style.usesLiquidGlass {
            // Core Animation doesn't support nested masks. Clip the container and fade the scroll view.
            let plateClip = NSView(frame:scroll.frame)
            plateClip.wantsLayer = true
            let outline = CAShapeLayer()
            outline.frame = plateClip.bounds
            outline.contentsScale = screen.backingScaleFactor
            outline.path = SwitcherPlate.shape.path(in:outline.bounds).cgPath
            plateClip.layer!.mask = outline
            content.addSubview(plateClip)
            scroll.frame = plateClip.bounds
            scroll.wantsLayer = true
            plateClip.addSubview(scroll)
            if scroll.hasVerticalScroller {
                scroll.scrollerInsets = NSEdgeInsets(top:bleed,left:0,bottom:bleed,right:0)
                // Fade only the shadow beyond the selection, before the next row starts.
                let mask = CAGradientLayer()
                mask.frame = scroll.bounds
                let edge = bleed / scroll.bounds.height
                let end = (bleed-SwitcherLayout.selectionInset) / scroll.bounds.height
                mask.colors = [NSColor.clear.cgColor,NSColor.black.cgColor,NSColor.black.cgColor,NSColor.clear.cgColor]
                mask.locations = [end,edge,1-edge,1-end].map { NSNumber(value:Double($0)) }
                scroll.layer!.mask = mask
            }
        } else {
            content.addSubview(scroll)
        }
        let bounds = CGRect(origin:.zero,size:layout.document).insetBy(dx:-bleed,dy:-bleed)
        document.frame = CGRect(origin:.zero,size:bounds.size)
        document.bounds = bounds
        document.wantsLayer = true
        scroll.documentView = document
        snapshots.beginPreviewSession()
        for plate in layout.plates {
            for i in plate.range {
                let item = items[i], card = layout.frames[i]
                switch item.id {
                case .application(let app):
                    let contour = SwitcherLayout.capsuleContour
                    let group = NSView(frame:card)
                    group.wantsLayer = true
                    let fill = CAShapeLayer()
                    fill.path = contour.path(in:group.bounds)
                    fill.fillColor = NSColor.white.withAlphaComponent(dark ? 0.10 : 0.20).cgColor
                    group.layer!.addSublayer(fill)
                    document.addSubview(group)
                    let pid = app.processIdentifier
                    let cached = ProcessLaunch.kernelTime(pid).flatMap {
                        controller.appIcons[TaskbarAppIdentity(pid:pid,launched:$0)]
                    }
                    let icon = cached ?? TaskbarIconCache.prepare(app.icon) ?? TaskbarIconCache.fallbackApplicationIcon
                    let logo = NSImageView(image:icon)
                    logo.frame = CGRect(x:card.minX+contour.padding,y:card.minY+contour.padding,
                                        width:contour.iconSide,height:contour.iconSide)
                    logo.imageScaling = .scaleProportionallyUpOrDown
                    document.addSubview(logo)
                    let x = logo.frame.maxX+SwitcherLayout.labelGap
                    let header = label(item.applicationLabel,frame:CGRect(x:x,y:card.midY-9,
                        width:card.maxX-SwitcherLayout.capsuleTrailing-x,height:18))
                    header.font = .systemFont(ofSize:13,weight:.medium)
                    header.toolTip = item.applicationLabel
                case .window(let id):
                    let icon = controller.appIcons[TaskbarAppIdentity(id)] ?? TaskbarIconCache.fallbackApplicationIcon
                    if plate.kind == .grid {
                        let mid = floor(card.midY) - (item.statuses.isEmpty ? 0 : 8)
                        windowTitle(i,icon:icon,midY:mid,centered:true)
                        if !item.statuses.isEmpty {
                            let status = item.statuses.joined(separator:"\u{2002}")
                            let detail = label(status,frame:CGRect(x:card.minX+4,y:mid+9,width:card.width-8,height:15))
                            detail.alignment = .center
                            detail.alphaValue = dark ? 0.87 : 0.8
                            detail.toolTip = status
                        }
                        continue
                    }
                    let pad = SwitcherLayout.selectionInset
                    let inset = SwitcherLayout.previewInset
                    let contour = SwitcherLayout.cardContour
                    let surface = NSView(frame:card.insetBy(dx:pad,dy:pad))
                    surface.wantsLayer = true
                    let box = CGRect(x:inset,y:inset,width:surface.bounds.width-2*inset,
                                     height:surface.bounds.height-contour.span-inset)
                    if style.usesLiquidGlass {
                        let layer = surface.layer!
                        layer.shadowPath = SwitcherLayout.previewContour.path(in:box)
                        layer.shadowOpacity = dark ? 0.20 : 0.13
                        layer.shadowRadius = 3
                        layer.shadowOffset = CGSize(width:0,height:-1)
                    } else {
                        let fill = CAShapeLayer()
                        fill.path = contour.path(in:surface.bounds)
                        fill.fillColor = NSColor.white.withAlphaComponent(dark ? 0.11 : 0.42).cgColor
                        surface.layer!.addSublayer(fill)
                    }
                    document.addSubview(surface)
                    windowTitle(i,icon:icon,midY:surface.frame.minY+contour.span/2,centered:false)
                    let thumbnail = SwitcherThumbnail(frame:box,size:item.size,style:style,
                                                      cached:item.canPreview ? snapshots.cachedThumbnail(id) : nil,statuses:item.statuses)
                    let mask = CAShapeLayer()
                    mask.path = SwitcherLayout.previewContour.path(in:thumbnail.bounds)
                    thumbnail.layer!.mask = mask
                    thumbnail.setAccessibilityLabel(item.title)
                    surface.addSubview(thumbnail)
                    images[i] = thumbnail
                }
            }
        }
        select(session.selected)
        observer = NotificationCenter.default.addObserver(forName:NSView.boundsDidChangeNotification,
            object:scroll.contentView,queue:.main) { [weak self] _ in
                MainActor.assumeIsolated { self?.loadVisible() }
            }
        nextReveal = CACurrentMediaTime()+0.06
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
        field.font = .systemFont(ofSize:11)
        field.lineBreakMode = .byTruncatingTail
        field.textColor = dark ? .white : .black
        field.frame = frame
        document.addSubview(field)
        return field
    }

    private func windowTitle(_ index: Int, icon: NSImage, midY: CGFloat, centered: Bool) {
        let item = items[index], card = layout.frames[index]
        let side = SwitcherLayout.iconSize, gap = SwitcherLayout.labelGap
        let title = label(item.title,frame:.zero)
        var x = card.minX+SwitcherLayout.selectionContour.padding
        var width = card.maxX-SwitcherLayout.selectionContour.padding-x-side-gap
        if centered {
            let text = (item.title as NSString).size(withAttributes:[.font: NSFont.systemFont(ofSize:13,weight:.semibold)])
            width = min(ceil(text.width)+6,width)
            x = floor(card.midX-(side+gap+width)/2)
        }
        let logo = NSImageView(image:icon)
        logo.frame = CGRect(x:x,y:midY-side/2,width:side,height:side)
        logo.imageScaling = .scaleProportionallyUpOrDown
        logo.setAccessibilityLabel(item.appName)
        document.addSubview(logo)
        title.frame = CGRect(x:logo.frame.maxX+gap,y:midY-9,width:width,height:18)
        title.font = .systemFont(ofSize:13,weight:.medium)
        title.alphaValue = dark ? 0.87 : 0.8
        title.toolTip = item.title
        titles[index] = title
    }

    private func loadVisible() {
        guard snapshots.permitted else { return }
        let visible = visibleTiles
        let indices = layout.frames.indices.filter {
            captures[$0] == nil && visible.intersects(layout.frames[$0]) && images[$0]?.hasImage != true
        }
        // Retry grid entries after the tiles so they can recover on the next invocation.
        let ordered = indices.sorted { a,b in
            if (images[a] == nil) != (images[b] == nil) { return images[a] != nil }
            return a == selection && b != selection
        }
        for i in ordered {
            guard case .window(let id) = items[i].id else { continue }
            captures[i] = Task { [weak self,snapshots] in
                let (image,needsUpgrade) = await snapshots.captureMissingThumbnail(id)
                guard !Task.isCancelled, let self, let thumbnail = self.images[i] else { return }
                guard let image else {
                    thumbnail.showUnavailable()
                    return
                }
                let now = CACurrentMediaTime()
                let delay = i == self.selection ? 0 : min(0.14,max(0,self.nextReveal-now))
                self.nextReveal = max(self.nextReveal,now + delay + 0.018)
                thumbnail.show(image,animated:!self.reduceMotion,delay:delay)
                if needsUpgrade && i == self.selection { self.refreshSelection(thumbnail,id:id) }
            }
        }
    }

    private func refreshSelection(_ thumbnail: SwitcherThumbnail, id: WindowIdentity) {
        selectionRefresh = Task { [weak self,weak thumbnail,snapshots] in
            do { try await Task.sleep(for:.milliseconds(150)) } catch { return }
            guard let image = await snapshots.capture(id), !Task.isCancelled, let self else { return }
            thumbnail?.show(image,animated:!self.reduceMotion,delay:0)
        }
    }

    func select(_ index: Int) {
        let frame = layout.frames[index]
        guard selection != index else { return }
        let sameGroup = selection.map { items[$0].group == items[index].group } ?? false
        let animated = selection != nil && !reduceMotion
        if let selection, let previous = titles[selection] {
            previous.font = .systemFont(ofSize:13,weight:.medium)
            previous.alphaValue = dark ? 0.87 : 0.8
        }
        titles[index]?.font = .systemFont(ofSize:13,weight:.semibold)
        titles[index]?.alphaValue = 1
        selection = index
        selectionRefresh?.cancel()
        if let thumbnail = images[index], thumbnail.hasImage, case .window(let id) = items[index].id {
            refreshSelection(thumbnail,id:id)
        }
        let plate = layout.plate(for:index)
        let target = plate.height <= layout.viewport.height ? plate : frame
        document.scrollToVisible(target.insetBy(dx:0,dy:-shadowMargin))
        if sameGroup {
            let layer = highlight.layer!
            let start = layer.presentation() ?? layer
            let position = start.position, size = start.frame.size
            highlight.frame = frame
            highlight.layoutSubtreeIfNeeded()
            if animated {
                // Lay out the glass at its destination once, then animate its container.
                let scale = CATransform3DMakeScale(size.width/frame.width,size.height/frame.height,1)
                animate(layer,"position",from:position,duration:0.09)
                animate(layer,"transform",from:scale,duration:0.09)
            }
            return
        }
        let old = highlight
        highlight = NSView(frame:frame)
        highlight.wantsLayer = true
        let layer = highlight.layer!
        let contour: ConcentricCapsule
        if case .application = items[index].id { contour = SwitcherLayout.capsuleContour }
        else { contour = SwitcherLayout.selectionContour }
        let host = NSHostingView(rootView:SwitcherHighlight(contour:contour,style:style))
        host.sizingOptions = []
        host.frame = highlight.bounds
        host.autoresizingMask = [.width,.height]
        highlight.addSubview(host)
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
        guard visibleTiles.contains(local) else { return nil }
        return layout.frames.firstIndex { $0.contains(local) }
    }

    func dismiss() {
        if let observer { NotificationCenter.default.removeObserver(observer) }
        selectionRefresh?.cancel()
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
