import AppKit
import SwiftUI

@MainActor struct ShelfCategoryGroupTarget: View {
    let name: String
    let count: String
    let identifier: String
    let available: Bool
    let enabled: Bool
    let drag: ShelfCategoryManagerDrag
    let receive: ([NSItemProvider]) -> Bool
    let hover: (Bool) -> Void
    var body: some View {
        HStack {
            Text(name).lineLimit(1)
            Spacer(minLength:8)
            Text(count).font(.system(size:12)).monospacedDigit().foregroundStyle(.secondary)
        }.font(.system(size:13)).frame(maxWidth:.infinity,maxHeight:.infinity).contentShape(Rectangle())
            .disabled(!enabled).help(name)
            .accessibilityElement(children:.combine)
            .accessibilityIdentifier(identifier).accessibilityLabel(name).accessibilityValue(count)
            .onDrop(of:[ShelfCategoryManagerDrag.contentType],delegate:Destination(available:available && enabled,drag:drag,receive:receive,hover:hover))
    }
    private struct Destination: DropDelegate {
        let available: Bool
        let drag: ShelfCategoryManagerDrag
        let receive: ([NSItemProvider]) -> Bool
        let hover: (Bool) -> Void
        func validateDrop(info: DropInfo) -> Bool {
            available && drag.hasActiveSession && info.hasItemsConforming(to:[ShelfCategoryManagerDrag.contentType])
        }
        func dropEntered(info: DropInfo) { hover(validateDrop(info:info)) }
        func dropUpdated(info: DropInfo) -> DropProposal? {
            let allowed = validateDrop(info:info); hover(allowed)
            return DropProposal(operation:allowed ? .move : .cancel)
        }
        func dropExited(info: DropInfo) { hover(false) }
        func performDrop(info: DropInfo) -> Bool {
            hover(false)
            return validateDrop(info:info) && receive(info.itemProviders(for:[ShelfCategoryManagerDrag.contentType]))
        }
    }
}
