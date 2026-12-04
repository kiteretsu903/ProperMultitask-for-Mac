import AppKit
import SwiftUI

@MainActor struct AppDialog {
    struct Action: Identifiable {
        let id: Int
        let title: String
        var destructive = false
        var cancel = false
    }
    let title: String
    let message: String
    var icon: NSImage?
    var details: String?
    let actions: [Action]
}
enum AppDialogResponse: Equatable { case action(Int), cancel }

struct AppDialogScrim: View {
    var body: some View { RoundedRectangle(cornerRadius:18,style:.continuous).fill(.black.opacity(0.18)).accessibilityHidden(true) }
}
final class AppDialogScrimHost: NSHostingView<AppDialogScrim> {
    override func hitTest(_ point:NSPoint) -> NSView? { bounds.contains(convert(point,from:superview)) ? self : nil }
}

@MainActor private final class AppDialogState: ObservableObject {
    let dialog: AppDialog
    @Published var expanded = false
    var respond: ((AppDialogResponse) -> Void)?
    var resize: (() -> Void)?
    init(_ dialog: AppDialog) { self.dialog = dialog }
}
@MainActor private struct AppDialogActionControl: View {
    @ObservedObject var state:AppDialogState
    let action:AppDialog.Action
    var fullWidth = false
    var body: some View {
        Button(role:action.cancel ? .cancel : action.destructive ? .destructive : nil) {
            state.respond?(.action(action.id))
        } label: { Text(action.title).frame(maxWidth:fullWidth ? .infinity : nil) }
            .keyboardShortcut(action.cancel ? .cancelAction : !action.destructive && action.id == state.dialog.actions.first?.id ? .defaultAction : nil)
            .accessibilityIdentifier("app-dialog-action-\(action.id)")
    }
}
@MainActor private struct AppDialogContent: View {
    @ObservedObject var state: AppDialogState
    var body: some View {
        VStack(alignment:.leading,spacing:18) {
            HStack(alignment:.top,spacing:16) {
                if let icon = state.dialog.icon {
                    Image(nsImage:icon).resizable().aspectRatio(contentMode:.fit).frame(width:48,height:48).accessibilityHidden(true)
                }
                VStack(alignment:.leading,spacing:10) {
                    Text(state.dialog.title).font(.headline).accessibilityAddTraits(.isHeader)
                    Text(state.dialog.message).font(.system(size:13)).fixedSize(horizontal:false,vertical:true)
                }
            }
            if let details = state.dialog.details {
                DisclosureGroup(isExpanded:$state.expanded) {
                    Text(details).font(.system(size:11)).foregroundStyle(.secondary)
                        .textSelection(.enabled).fixedSize(horizontal:false,vertical:true)
                        .frame(maxWidth:.infinity,alignment:.leading).padding(.top,6)
                } label: { Text(state.expanded ? "Hide details" : "Show details").font(.system(size:11)) }
                    .accessibilityIdentifier("shelf-removal-details")
            }
            Group {
                if state.dialog.actions.count > 2 {
                    VStack(spacing:8) {
                        ForEach(state.dialog.actions) { action in AppDialogActionControl(state:state,action:action,fullWidth:true) }
                    }
                } else {
                    HStack(spacing:10) {
                        Spacer(minLength:0)
                        ForEach(state.dialog.actions.reversed()) { action in AppDialogActionControl(state:state,action:action) }
                    }
                }
            }.controlSize(.regular)
        }.padding(24).frame(width:440).fixedSize(horizontal:false,vertical:true)
            .accessibilityElement(children:.contain).accessibilityIdentifier("app-dialog")
            .onChange(of:state.expanded) { _,_ in state.resize?() }
    }
}

/// AppKit owns the child window and focus. SwiftUI owns all dialog content.
@MainActor final class AppDialogController: NSObject, NSWindowDelegate {
    let dialog: AppDialog
    let window: NSPanel
    private let state: AppDialogState
    private let host: NSHostingView<AppDialogContent>
    private weak var parent: NSWindow?
    private var completion: ((AppDialogResponse) -> Void)?
    init(dialog:AppDialog,parent:NSWindow?,completion:@escaping (AppDialogResponse) -> Void) {
        self.dialog = dialog; self.parent = parent; self.completion = completion
        state = AppDialogState(dialog); host = NSHostingView(rootView:AppDialogContent(state:state))
        window = NSPanel(contentRect:NSRect(x:0,y:0,width:440,height:220),styleMask:[.titled,.fullSizeContentView],backing:.buffered,defer:false)
        super.init()
        window.title = dialog.title; window.titleVisibility = .hidden; window.titlebarAppearsTransparent = true
        window.isReleasedWhenClosed = false; window.delegate = self; window.hidesOnDeactivate = false
        window.contentView = host; window.appearance = parent?.appearance
        state.respond = { [weak self] in self?.respond($0) }
        state.resize = { [weak self] in self?.layout() }
    }
    func layout() {
        host.layoutSubtreeIfNeeded()
        let size = host.fittingSize
        let center = parent.map { NSPoint(x:$0.frame.midX,y:$0.frame.midY) } ?? NSPoint(x:window.frame.midX,y:window.frame.midY)
        window.setContentSize(size)
        window.setFrameOrigin(NSPoint(x:center.x-window.frame.width/2,y:center.y-window.frame.height/2))
    }
    func present() {
        guard completion != nil else { return }
        if let parent { window.level = parent.level; parent.addChildWindow(window,ordered:.above) }
        else { window.center() }
        layout(); NSApp.activate(ignoringOtherApps:true); window.makeKeyAndOrderFront(nil)
    }
    func windowShouldClose(_ sender:NSWindow) -> Bool { cancel(); return false }
    func cancel() { respond(.cancel) }
    func respond(_ response:AppDialogResponse) {
        guard let done = completion else { return }; completion = nil
        parent?.removeChildWindow(window); window.orderOut(nil)
        if NSApp.isActive { parent?.makeKey() }
        done(response)
    }
    static func run(_ dialog:AppDialog) async -> AppDialogResponse {
        var controller: AppDialogController?
        let response = await withCheckedContinuation { continuation in
            controller = AppDialogController(dialog:dialog,parent:nil) { continuation.resume(returning:$0) }
            controller?.present()
        }
        withExtendedLifetime(controller) {}
        return response
    }
}
