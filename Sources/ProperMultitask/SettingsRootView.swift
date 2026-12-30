import AppKit
import SwiftUI
import TaskbarCore

@MainActor final class SettingsNavigation: ObservableObject {
    @Published private(set) var page = SettingsPage.general
    @Published var prompt: SettingsPrompt?
    var changed: (() -> Void)?
    var answer: ((SettingsPrompt, Bool) -> Void)?

    func select(_ page: SettingsPage) {
        guard self.page != page else { return }
        self.page = page
        changed?()
    }
}

enum SettingsPrompt: Identifiable, Equatable {
    case resetCategories
    case resetShortcuts

    var id: String {
        switch self {
        case .resetCategories: return "reset-categories"
        case .resetShortcuts: return "reset-shortcuts"
        }
    }
}

private struct SettingsSidebarBackdrop: NSViewRepresentable {
    func makeNSView(context: Context) -> NSVisualEffectView {
        let view = NSVisualEffectView()
        view.material = .sidebar
        view.blendingMode = .behindWindow
        view.state = .followsWindowActiveState
        return view
    }

    func updateNSView(_ nsView: NSVisualEffectView, context: Context) {}
}

struct SettingsSidebarIcon: View {
    let style: SettingsIconStyle
    let selected: Bool
    var dimmed: Bool = false

    private let tileShape = RoundedRectangle(cornerRadius: 6, style: .continuous)

    var body: some View {
        tile
            .frame(width: 24, height: 24)
            .saturation(dimmed ? 0.15 : 1)
            .opacity(dimmed ? 0.52 : 1)
    }

    @ViewBuilder
    private var tile: some View {
        switch style {
        case .silverGray(let symbol, let weight, let size):
            tintedTile(
                top: Color(red: 0.67, green: 0.67, blue: 0.70),
                bottom: Color(red: 0.51, green: 0.51, blue: 0.54),
                symbol: symbol,
                weight: weight,
                size: size
            )
        case .graphite(let symbol, let weight, let size):
            tintedTile(
                top: Color(red: 0.24, green: 0.24, blue: 0.27),
                bottom: Color(red: 0.08, green: 0.08, blue: 0.10),
                symbol: symbol,
                weight: weight,
                size: size
            )
        case .systemBlue(let symbol, let weight, let size):
            tintedTile(
                top: Color(red: 0.18, green: 0.62, blue: 1.00),
                bottom: Color(red: 0.00, green: 0.45, blue: 0.96),
                symbol: symbol,
                weight: weight,
                size: size
            )
        case .softIndigo(let symbol, let weight, let size):
            tintedTile(
                top: Color(red: 0.44, green: 0.43, blue: 0.99),
                bottom: Color(red: 0.31, green: 0.29, blue: 0.88),
                symbol: symbol,
                weight: weight,
                size: size
            )
        case .teal(let symbol, let weight, let size):
            tintedTile(
                top: Color(red: 0.16, green: 0.78, blue: 0.80),
                bottom: Color(red: 0.05, green: 0.60, blue: 0.66),
                symbol: symbol,
                weight: weight,
                size: size
            )
        case .whiteGlass(let symbol, let foregroundTop, let foregroundBottom, let weight, let size):
            ZStack {
                tileShape
                    .fill(
                        LinearGradient(
                            colors: [.white, Color(red: 0.93, green: 0.94, blue: 0.96)],
                            startPoint: .top,
                            endPoint: .bottom
                        )
                    )
                Image(systemName: symbol)
                    .font(.system(size: size, weight: weight))
                    .foregroundStyle(
                        LinearGradient(
                            colors: [foregroundTop, foregroundBottom],
                            startPoint: .top,
                            endPoint: .bottom
                        )
                    )
            }
            .overlay(
                tileShape.strokeBorder(Color.black.opacity(selected ? 0.18 : 0.11), lineWidth: 0.5)
            )
            .shadow(color: Color.black.opacity(selected ? 0.20 : 0.11), radius: selected ? 1.5 : 1.0, x: 0, y: 0.5)
        case .stickiesNote:
            VStack(spacing: 0) {
                LinearGradient(
                    colors: [
                        Color(red: 0.99, green: 0.81, blue: 0.24),
                        Color(red: 0.95, green: 0.67, blue: 0.08),
                    ],
                    startPoint: .top,
                    endPoint: .bottom
                )
                .frame(height: 7.5)
                .overlay(alignment: .top) {
                    Rectangle()
                        .fill(Color.white.opacity(0.28))
                        .frame(height: 0.5)
                }

                Rectangle()
                    .fill(Color(red: 0.80, green: 0.56, blue: 0.06).opacity(0.32))
                    .frame(height: 0.75)

                VStack(spacing: 3.5) {
                    ForEach(0..<2, id: \.self) { _ in
                        Capsule()
                            .fill(Color(red: 0.52, green: 0.50, blue: 0.47).opacity(0.32))
                            .frame(height: 0.85)
                    }
                }
                .padding(.horizontal, 4)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(
                    LinearGradient(
                        colors: [.white, Color(red: 0.96, green: 0.95, blue: 0.92)],
                        startPoint: .top,
                        endPoint: .bottom
                    )
                )
            }
            .clipShape(tileShape)
            .overlay(
                tileShape.strokeBorder(Color.black.opacity(selected ? 0.18 : 0.11), lineWidth: 0.5)
            )
            .shadow(color: Color.black.opacity(selected ? 0.20 : 0.11), radius: selected ? 1.5 : 1.0, x: 0, y: 0.5)
        }
    }

    private func tintedTile(top: Color, bottom: Color, symbol: String, weight: Font.Weight, size: CGFloat) -> some View {
        ZStack {
            tileShape
                .fill(LinearGradient(colors: [top, bottom], startPoint: .top, endPoint: .bottom))
            Image(systemName: symbol)
                .font(.system(size: size, weight: weight))
                .foregroundStyle(.white)
                .shadow(color: Color.black.opacity(0.16), radius: 0.5, x: 0, y: 0.5)
        }
        .overlay(
            tileShape.strokeBorder(
                LinearGradient(
                    colors: [
                        Color.white.opacity(selected ? 0.42 : 0.28),
                        Color.white.opacity(selected ? 0.16 : 0.06),
                    ],
                    startPoint: .top,
                    endPoint: .bottom
                ),
                lineWidth: 0.5
            )
        )
        .shadow(color: Color.black.opacity(selected ? 0.22 : 0.14), radius: selected ? 1.5 : 1.0, x: 0, y: 0.5)
    }
}

@MainActor struct SettingsRootView: View {
    @ObservedObject var model: SettingsPanelModel
    @ObservedObject var navigation: SettingsNavigation

    var body: some View {
        HStack(spacing: 0) {
            sidebar
            Rectangle()
                .fill(Color.primary.opacity(0.08))
                .frame(width: 1)
            detailPane
        }
        .ignoresSafeArea()
        .alert(item: $navigation.prompt) { prompt in
            switch prompt {
            case .resetCategories:
                Alert(
                    title: Text(L10n.tr("Reset custom categories?")),
                    message: Text(L10n.tr("Custom categories and app assignments will be replaced with the default categories.")),
                    primaryButton: .cancel { navigation.answer?(prompt, false) },
                    secondaryButton: .destructive(Text(L10n.tr("Reset Categories"))) { navigation.answer?(prompt, true) }
                )
            case .resetShortcuts:
                Alert(
                    title: Text(L10n.tr("Reset keyboard shortcuts?")),
                    message: Text(L10n.tr("App Panel will reset to Double-tap Right ⌘, Window Switcher will reset to ⌘Tab, and all other shortcuts will be cleared.")),
                    primaryButton: .cancel { navigation.answer?(prompt, false) },
                    secondaryButton: .destructive(Text(L10n.tr("Reset Shortcuts"))) { navigation.answer?(prompt, true) }
                )
            }
        }
    }

    private var sidebar: some View {
        ScrollView(.vertical, showsIndicators: false) {
            VStack(alignment: .leading, spacing: 0) {
                ForEach(SettingsSidebarSection.allCases, id: \.self) { section in
                    if let title = section.title {
                        Text(title)
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(.secondary)
                            .padding(.leading, 10)
                            .padding(.top, 12)
                            .padding(.bottom, 4)
                    }

                    VStack(alignment: .leading, spacing: 2) {
                        ForEach(section.pages, id: \.self) { page in
                            let selected = navigation.page == page
                            let hasWarning = model.sidebarWarning(for: page)
                            let unread = page == .about && model.controller.updates?.hasUnreadNotes == true
                            let dimmed = model.sidebarDimmed(for: page)
                            let showsOffBadge = model.sidebarShowsOffBadge(for: page)
                            Button { navigation.select(page) } label: {
                                HStack(spacing: 10) {
                                    SettingsSidebarIcon(style: page.iconStyle, selected: selected, dimmed: dimmed)

                                    let title = Text(page.title)
                                        .font(.system(size: 13, weight: selected ? .medium : .regular))
                                        .foregroundStyle(selected ? .white : (dimmed ? .secondary : .primary))
                                        .multilineTextAlignment(.leading)
                                        .fixedSize(horizontal: false, vertical: true)
                                    if showsOffBadge {
                                        let off = Text(L10n.tr("Off"))
                                            .font(.system(size: 11, weight: .regular))
                                            .foregroundStyle(selected ? .white.opacity(0.85) : .secondary)
                                        ViewThatFits(in: .horizontal) {
                                            HStack { title.fixedSize(); Spacer(minLength: 0); off.fixedSize() }
                                            VStack(alignment: .leading, spacing: 2) { title; off }
                                        }
                                        .frame(maxWidth: .infinity, alignment: .leading)
                                    } else {
                                        title.frame(maxWidth: .infinity, alignment: .leading)
                                    }

                                    if unread {
                                        Circle().fill(.red).frame(width: 8, height: 8)
                                    } else if hasWarning {
                                        Image(systemName: "exclamationmark.triangle.fill")
                                            .symbolRenderingMode(selected ? .monochrome : .multicolor)
                                            .font(.system(size: 12))
                                            .foregroundStyle(selected ? .white.opacity(0.95) : .orange)
                                            .accessibilityHidden(true)
                                    }

                                }
                                .padding(.horizontal, 9)
                                .padding(.vertical, 5)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .contentShape(RoundedRectangle(cornerRadius: 8.5, style: .continuous))
                                .background {
                                    RoundedRectangle(cornerRadius: 8.5, style: .continuous)
                                        .fill(selected ? Color.accentColor : Color.clear)
                                }
                            }
                            .buttonStyle(.plain)
                            .contentShape(.focusEffect, RoundedRectangle(cornerRadius: 8.5, style: .continuous))
                            .accessibilityIdentifier("settings-tab-" + page.rawValue)
                            .accessibilityLabel(page.title)
                            .accessibilityValue(unread ? L10n.tr("Unread release notes") :
                                                    showsOffBadge ? L10n.tr("Off") : (hasWarning ? L10n.tr("Attention needed") : ""))
                            .accessibilityAddTraits(selected ? .isSelected : [])
                        }
                    }
                }
            }
            .padding(.top, 44)
            .padding(.horizontal, 10)
            .padding(.bottom, 12)
        }
        .frame(width: 204)
        .frame(maxHeight: .infinity)
        .background(SettingsSidebarBackdrop())
        .accessibilityElement(children: .contain)
        .accessibilityLabel(L10n.tr("Settings pages"))
    }

    private var detailPane: some View {
        VStack(spacing: 0) {
            HStack {
                Text(navigation.page.title)
                    .font(.system(size: 15, weight: .semibold))
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 20)
            .frame(height: 46)
            .background(Color(nsColor: .windowBackgroundColor))

            Rectangle()
                .fill(Color.primary.opacity(0.07))
                .frame(height: 1)

            SettingsPageView(model: model, page: navigation.page)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }
}
