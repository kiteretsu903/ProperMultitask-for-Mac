import AppKit
import SwiftUI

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

enum SettingsPrompt: Identifiable {
    case resetCategories
    case restartRectangle(closeAfter: Bool)

    var id: String {
        switch self {
        case .resetCategories: return "reset-categories"
        case .restartRectangle: return "restart-rectangle"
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

@MainActor struct SettingsRootView: View {
    @ObservedObject var model: SettingsPanelModel
    @ObservedObject var navigation: SettingsNavigation

    var body: some View {
        HStack(spacing: 0) {
            sidebar
            Divider()
            detailPane
        }
        .ignoresSafeArea()
        .alert(item: $navigation.prompt) { prompt in
            switch prompt {
            case .resetCategories:
                Alert(
                    title: Text("Reset custom categories?"),
                    message: Text("Custom categories and app assignments will be replaced with the default categories."),
                    primaryButton: .cancel { navigation.answer?(prompt, false) },
                    secondaryButton: .destructive(Text("Reset Categories")) { navigation.answer?(prompt, true) }
                )
            case .restartRectangle(let closeAfter):
                Alert(
                    title: Text("Restart Rectangle to apply the gap?"),
                    message: Text("Your updated gap is saved. Restart Rectangle to use it for new window arrangements."),
                    primaryButton: .default(Text("Restart Rectangle")) { navigation.answer?(prompt, true) },
                    secondaryButton: .cancel(Text(closeAfter ? "Later" : "Cancel")) { navigation.answer?(prompt, false) }
                )
            }
        }
    }

    private var sidebar: some View {
        VStack(alignment: .leading, spacing: 3) {
            ForEach(SettingsPage.allCases, id: \.self) { page in
                if page == .exclusions {
                    Divider()
                        .padding(.vertical, 6)
                        .padding(.horizontal, 6)
                }
                let selected = navigation.page == page
                Button { navigation.select(page) } label: {
                    HStack(spacing: 10) {
                        ZStack {
                            RoundedRectangle(cornerRadius: 5.5, style: .continuous)
                                .fill(selected ? Color.white.opacity(0.22) : page.tint)
                            Image(systemName: page.symbol)
                                .font(.system(size: 12, weight: .semibold))
                                .foregroundStyle(.white)
                        }
                        .frame(width: 22, height: 22)

                        Text(page.title)
                            .font(.system(size: 13, weight: selected ? .medium : .regular))
                            .foregroundStyle(selected ? .white : .primary)
                            .lineLimit(1)

                        Spacer(minLength: 0)
                    }
                    .padding(.horizontal, 9)
                    .padding(.vertical, 6)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .contentShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
                    .background {
                        RoundedRectangle(cornerRadius: 7, style: .continuous)
                            .fill(selected ? Color.accentColor : Color.clear)
                    }
                }
                .buttonStyle(.plain)
                .focusEffectDisabled()
                .accessibilityIdentifier("settings-tab-" + page.rawValue)
                .accessibilityLabel(page.title)
                .accessibilityAddTraits(selected ? .isSelected : [])
            }
            Spacer(minLength: 0)
        }
        .padding(.top, 46)
        .padding(.horizontal, 10)
        .padding(.bottom, 12)
        .frame(width: 190)
        .frame(maxHeight: .infinity)
        .background(SettingsSidebarBackdrop())
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Settings pages")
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

            Divider()

            SettingsPageView(model: model, page: navigation.page)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }
}
