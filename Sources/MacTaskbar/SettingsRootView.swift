import SwiftUI

@MainActor final class SettingsNavigation: ObservableObject {
    @Published private(set) var page = SettingsPage.general
    @Published var prompt: SettingsPrompt?
    var changed: (() -> Void)?
    var answer: ((SettingsPrompt,Bool) -> Void)?
    func select(_ page:SettingsPage) {
        guard self.page != page else { return }
        self.page = page; changed?()
    }
}

enum SettingsPrompt: Identifiable {
    case resetCategories
    case restartRectangle(closeAfter:Bool)
    var id: String { switch self { case .resetCategories: return "reset-categories"; case .restartRectangle: return "restart-rectangle" } }
}

@MainActor struct SettingsRootView: View {
    @ObservedObject var model: SettingsPanelModel
    @ObservedObject var navigation: SettingsNavigation
    @FocusState private var focusedPage: SettingsPage?
    var body: some View {
        VStack(spacing:0) {
            HStack(spacing:4) {
                ForEach(SettingsPage.allCases,id:\.self) { page in
                    Button { navigation.select(page) } label: {
                        VStack(spacing:5) {
                            Image(systemName:page.symbol).font(.system(size:21)).frame(height:24)
                            Text(page.title).font(.system(size:11)).lineLimit(1)
                        }
                        .frame(maxWidth:.infinity).frame(height:54)
                        .contentShape(RoundedRectangle(cornerRadius:9))
                        .background {
                            RoundedRectangle(cornerRadius:9)
                                .fill(Color.primary.opacity(navigation.page == page ? 0.09 : 0))
                        }
                    }
                    .buttonStyle(.plain).focused($focusedPage,equals:page)
                    .accessibilityIdentifier("settings-tab-"+page.rawValue)
                    .accessibilityLabel(page.title)
                    .accessibilityAddTraits(navigation.page == page ? .isSelected : [])
                }
            }
            .padding(.horizontal,10).padding(.vertical,8).background(.bar)
            .accessibilityElement(children:.contain).accessibilityLabel("Settings pages")
            Divider()
            ZStack {
                ForEach(SettingsPage.allCases,id:\.self) { page in
                    SettingsPageView(model:model,page:page)
                        .opacity(navigation.page == page ? 1 : 0)
                        .allowsHitTesting(navigation.page == page)
                        .disabled(navigation.page != page)
                        .accessibilityHidden(navigation.page != page)
                }
            }
        }
        .onChange(of:navigation.page) { _, page in focusedPage = page }
        .alert(item:$navigation.prompt) { prompt in
            switch prompt {
            case .resetCategories:
                Alert(title:Text("Reset custom groups?"),
                    message:Text("Added groups, renamed groups and manual app assignments will be replaced with the current app categories. Custom mode and the new app setting will be kept."),
                    primaryButton:.cancel { navigation.answer?(prompt,false) },
                    secondaryButton:.destructive(Text("Reset Groups")) { navigation.answer?(prompt,true) })
            case .restartRectangle(let closeAfter):
                Alert(title:Text("Restart Rectangle to apply the gap?"),
                    message:Text("Your updated gap is saved. Restart Rectangle to use it for new window arrangements."),
                    primaryButton:.default(Text("Restart Rectangle")) { navigation.answer?(prompt,true) },
                    secondaryButton:.cancel(Text(closeAfter ? "Later" : "Cancel")) { navigation.answer?(prompt,false) })
            }
        }
    }
}
