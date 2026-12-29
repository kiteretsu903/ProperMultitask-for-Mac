import Foundation

public struct KeyCombo: Codable, Equatable, Hashable, Sendable {
    public let keyCode: UInt32
    public let modifiers: UInt64
    public let keyName: String

    public init(keyCode: UInt32, modifiers: UInt64, keyName: String) {
        self.keyCode = keyCode
        self.modifiers = modifiers
        self.keyName = keyName
    }

    public static let shiftBit: UInt64 = 1 << 17
    public static let controlBit: UInt64 = 1 << 18
    public static let optionBit: UInt64 = 1 << 19
    public static let commandBit: UInt64 = 1 << 20
    public static let modifierMask: UInt64 = shiftBit | controlBit | optionBit | commandBit
    public static let requiredModifierMask: UInt64 = controlBit | optionBit | commandBit

    public static let functionKeys: [UInt32: String] = [
        122: "F1", 120: "F2", 99: "F3", 118: "F4",
        96: "F5", 97: "F6", 98: "F7", 100: "F8",
        101: "F9", 109: "F10", 103: "F11", 111: "F12",
        105: "F13", 107: "F14", 113: "F15", 106: "F16",
        64: "F17", 79: "F18", 80: "F19", 90: "F20",
    ]

    public static let specialKeyNames: [UInt32: String] = [
        36: "↩", 76: "⌤", 48: "⇥", 49: "Space",
        51: "⌫", 117: "⌦", 53: "⎋",
        123: "←", 124: "→", 125: "↓", 126: "↑",
        115: "↖", 119: "↘", 116: "⇞", 121: "⇟",
        71: "⌧",
    ]

    public static let numberRowKeyCodes: [UInt32] = [18, 19, 20, 21, 23, 22, 26, 28, 25]
    public static let modifierKeyCodes: Set<UInt32> = [54, 55, 56, 57, 58, 59, 60, 61, 62, 63]
    public static let reservedSingleCommandKeyCodes: Set<UInt32> = [0, 4, 6, 7, 8, 9, 12, 13, 48]
    public static let switcherReservedKeyCodes: Set<UInt32> = [50, 53, 123, 124, 125, 126]
    public static let switcherReservedKeyNames: Set<String> = ["w", "q"]
    public static let defaultAppPanelCustom = KeyCombo(keyCode: 118, modifiers: 0, keyName: "F4")
    public static let commandTabSwitcher = KeyCombo(keyCode: 48, modifiers: commandBit, keyName: "Tab")
    public static let optionTabSwitcher = KeyCombo(keyCode: 48, modifiers: optionBit, keyName: "Tab")

    public enum WindowSwitcherValidation: Equatable, Sendable {
        case valid
        case requiresModifier
        case shiftReserved
        case reservedBySystem
        case unsupportedKey
    }

    public var isValid: Bool {
        keyCode < 128 &&
            keyCode != 53 &&
            !Self.modifierKeyCodes.contains(keyCode) &&
            (modifiers & ~Self.modifierMask) == 0 &&
            ((modifiers & Self.requiredModifierMask) != 0 || Self.functionKeys[keyCode] != nil)
    }

    public var isReservedBySystem: Bool {
        (modifiers == Self.commandBit && Self.reservedSingleCommandKeyCodes.contains(keyCode)) ||
            (modifiers == (Self.commandBit | Self.shiftBit) && keyCode == 48)
    }

    public var isAcceptable: Bool {
        isValid && !isReservedBySystem
    }

    public var windowSwitcherValidation: WindowSwitcherValidation {
        let trimmedName = keyName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard keyCode < 128,
              !trimmedName.isEmpty,
              !Self.modifierKeyCodes.contains(keyCode),
              (modifiers & ~Self.modifierMask) == 0 else {
            return .unsupportedKey
        }
        if keyCode == 53 {
            return .unsupportedKey
        }
        if (modifiers & Self.shiftBit) != 0 {
            return .shiftReserved
        }
        if (modifiers & Self.requiredModifierMask) == 0 {
            return .requiresModifier
        }
        if modifiers == Self.commandBit && Self.reservedSingleCommandKeyCodes.contains(keyCode) && keyCode != 48 {
            return .reservedBySystem
        }
        if Self.switcherReservedKeyCodes.contains(keyCode) ||
            Self.switcherReservedKeyNames.contains(trimmedName.lowercased()) {
            return .unsupportedKey
        }
        return .valid
    }

    public var isAcceptableForWindowSwitcher: Bool {
        windowSwitcherValidation == .valid
    }

    public var switcherReverse: KeyCombo {
        KeyCombo(keyCode: keyCode, modifiers: modifiers | Self.shiftBit, keyName: keyName)
    }

    /// Extra modifier added to held switcher modifier(s) for switching app groups with Left/Right.
    /// Both ⌘Tab and ⌥Tab map group switching to ⌥⌘← / ⌥⌘→.
    public var switcherGroupModifiers: UInt64 {
        let held = modifiers & Self.requiredModifierMask
        if (held & Self.commandBit) != 0 && (held & Self.optionBit) == 0 {
            return held | Self.optionBit
        }
        if (held & Self.optionBit) != 0 && (held & Self.commandBit) == 0 {
            return held | Self.commandBit
        }
        if (held & Self.commandBit) == 0 && (held & Self.optionBit) == 0 {
            return held | Self.optionBit
        }
        if (held & Self.controlBit) == 0 {
            return held | Self.controlBit
        }
        return held | Self.shiftBit
    }

    public var windowSwitcherPreset: WindowSwitcherShortcutPreset {
        if sameBinding(.commandTabSwitcher) { return .commandTab }
        if sameBinding(.optionTabSwitcher) { return .optionTab }
        return .custom
    }

    public func normalizedForWindowSwitcher() -> KeyCombo {
        if sameBinding(.commandTabSwitcher) { return .commandTabSwitcher }
        if sameBinding(.optionTabSwitcher) { return .optionTabSwitcher }
        if keyCode == 48 { return KeyCombo(keyCode: 48, modifiers: modifiers, keyName: "Tab") }
        return self
    }

    public static func modifierSymbols(for modifiers: UInt64) -> String {
        ((modifiers & controlBit) != 0 ? "⌃" : "") +
            ((modifiers & optionBit) != 0 ? "⌥" : "") +
            ((modifiers & shiftBit) != 0 ? "⇧" : "") +
            ((modifiers & commandBit) != 0 ? "⌘" : "")
    }

    public var switcherKeyTitle: String {
        if keyCode == 48 { return "Tab" }
        return keyName == "Space" ? L10n.tr("Space") : keyName
    }

    public var switcherPairTitle: String {
        "\(title) / \(switcherReverse.title)"
    }

    public var title: String {
        let displayKey = keyName == "Space" ? L10n.tr("Space") : keyName
        return Self.modifierSymbols(for: modifiers) + displayKey
    }

    public func sameBinding(_ other: Self) -> Bool {
        keyCode == other.keyCode && modifiers == other.modifiers
    }

    public func matches(keyCode: UInt32, modifiers: UInt64) -> Bool {
        self.keyCode == keyCode && self.modifiers == (modifiers & Self.modifierMask)
    }
}

public enum ShortcutAction: String, Codable, CaseIterable, Hashable, Sendable, Identifiable {
    case toggleAppPanel
    case toggleRunningApps
    case toggleStickies
    case newSticky
    case newFloatingSticky
    case previousTaskbarWindow
    case nextTaskbarWindow
    case toggleAutoHideTaskbar
    case toggleDesktopScope
    case openSettings

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .toggleAppPanel: return L10n.tr("Toggle App Panel")
        case .toggleRunningApps: return L10n.tr("Toggle Running Apps")
        case .toggleStickies: return L10n.tr("Toggle Stickies")
        case .newSticky: return L10n.tr("New Sticky")
        case .newFloatingSticky: return L10n.tr("New Floating Sticky")
        case .previousTaskbarWindow: return L10n.tr("Previous Window")
        case .nextTaskbarWindow: return L10n.tr("Next Window")
        case .toggleAutoHideTaskbar: return L10n.tr("Toggle Auto-Hide Taskbar")
        case .toggleDesktopScope: return L10n.tr("Toggle Desktop Scope")
        case .openSettings: return L10n.tr("Open Settings")
        }
    }

    public var requiresStickiesEnabled: Bool {
        switch self {
        case .toggleStickies, .newSticky, .newFloatingSticky:
            return true
        default:
            return false
        }
    }

    public var requiresRunningAppsEnabled: Bool {
        self == .toggleRunningApps
    }

    public var hotKeyID: UInt32 {
        switch self {
        case .toggleAppPanel: return 1
        case .toggleStickies: return 2
        case .newSticky: return 3
        case .newFloatingSticky: return 4
        case .previousTaskbarWindow: return 5
        case .nextTaskbarWindow: return 6
        case .toggleAutoHideTaskbar: return 7
        case .toggleDesktopScope: return 8
        case .openSettings: return 9
        case .toggleRunningApps: return 10
        }
    }

    public static let stickiesActions: [Self] = [.toggleStickies, .newSticky, .newFloatingSticky]
    public static let taskbarActions: [Self] = [.previousTaskbarWindow, .nextTaskbarWindow, .toggleAutoHideTaskbar, .toggleDesktopScope]
}

public enum AppPanelShortcutMode: String, Codable, CaseIterable, Sendable {
    case off
    case doubleTapRightCommand
    case custom

    public var title: String {
        switch self {
        case .off: return L10n.tr("Off")
        case .doubleTapRightCommand: return L10n.tr("Double-tap Right ⌘")
        case .custom: return L10n.tr("Custom Shortcut")
        }
    }
}

public enum TaskbarSlotModifier: String, Codable, CaseIterable, Sendable {
    case off
    case option
    case control
    case controlOption
    case optionShift
    case controlShift
    case controlOptionCommand

    public var modifierMask: UInt64 {
        switch self {
        case .off: return 0
        case .option: return KeyCombo.optionBit
        case .control: return KeyCombo.controlBit
        case .controlOption: return KeyCombo.controlBit | KeyCombo.optionBit
        case .optionShift: return KeyCombo.optionBit | KeyCombo.shiftBit
        case .controlShift: return KeyCombo.controlBit | KeyCombo.shiftBit
        case .controlOptionCommand: return KeyCombo.controlBit | KeyCombo.optionBit | KeyCombo.commandBit
        }
    }

    public var symbolTitle: String {
        switch self {
        case .off: return ""
        case .option: return "⌥"
        case .control: return "⌃"
        case .controlOption: return "⌃⌥"
        case .optionShift: return "⌥⇧"
        case .controlShift: return "⌃⇧"
        case .controlOptionCommand: return "⌃⌥⌘"
        }
    }

    public var pickerTitle: String {
        switch self {
        case .off: return L10n.tr("Off")
        case .option: return L10n.tr("⌥  Option + 1–9")
        case .control: return L10n.tr("⌃  Control + 1–9")
        case .controlOption: return L10n.tr("⌃⌥  Control + Option + 1–9")
        case .optionShift: return L10n.tr("⌥⇧  Option + Shift + 1–9")
        case .controlShift: return L10n.tr("⌃⇧  Control + Shift + 1–9")
        case .controlOptionCommand: return L10n.tr("⌃⌥⌘  Control + Option + Command + 1–9")
        }
    }

    public var summaryTitle: String {
        self == .off ? L10n.tr("Off") : "\(symbolTitle)1–9"
    }

    public static func hotKeyID(forSlot slot: Int) -> UInt32 {
        UInt32(100 + slot)
    }

    public func matches(_ combo: KeyCombo) -> Bool {
        self != .off &&
            combo.modifiers == modifierMask &&
            KeyCombo.numberRowKeyCodes.contains(combo.keyCode)
    }

    public func slotCombos() -> [(slot: Int, combo: KeyCombo)] {
        guard self != .off else { return [] }
        return KeyCombo.numberRowKeyCodes.enumerated().map { index, keyCode in
            let slot = index + 1
            return (slot, KeyCombo(keyCode: keyCode, modifiers: modifierMask, keyName: String(slot)))
        }
    }
}

public enum WindowSwitcherShortcutPreset: String, CaseIterable, Sendable {
    case commandTab
    case optionTab
    case custom

    public var title: String {
        switch self {
        case .commandTab: return "⌘Tab"
        case .optionTab: return L10n.tr("⌥Tab (Alt Tab)")
        case .custom: return L10n.tr("Custom…")
        }
    }
}

public enum ShortcutConflict: Equatable, Sendable {
    case action(ShortcutAction)
    case taskbarSlots(TaskbarSlotModifier)
    case windowSwitcher(KeyCombo)
}

public enum WindowSwitcherShortcutConflict: Equatable, Sendable {
    case actions([ShortcutAction])
    case taskbarSlots(TaskbarSlotModifier)
}

public struct ShortcutSettings: Codable, Equatable, Sendable {
    public var appPanelMode: AppPanelShortcutMode
    public var bindings: [ShortcutAction: KeyCombo]
    public var taskbarSlotModifier: TaskbarSlotModifier
    public var switcherShortcut: KeyCombo

    public var switcherCurrentDesktop = false
    public var switcherMinimized = true
    public var switcherHidden = true

    public static let defaults = Self()
    public static let disabled = Self(appPanelMode: .off, bindings: [:], taskbarSlotModifier: .off)

    public init(
        appPanelMode: AppPanelShortcutMode = .doubleTapRightCommand,
        bindings: [ShortcutAction: KeyCombo] = [:],
        taskbarSlotModifier: TaskbarSlotModifier = .off,
        switcherShortcut: KeyCombo = .commandTabSwitcher
    ) {
        self.appPanelMode = appPanelMode
        self.bindings = bindings
        self.taskbarSlotModifier = taskbarSlotModifier
        self.switcherShortcut = switcherShortcut.isAcceptableForWindowSwitcher
            ? switcherShortcut.normalizedForWindowSwitcher()
            : .commandTabSwitcher
    }

    private enum CodingKeys: String, CodingKey {
        case appPanelMode
        case bindings
        case taskbarSlotModifier
        case switcherShortcut
        case switcherCurrentDesktop, switcherMinimized, switcherHidden
    }

    private struct DynamicKey: CodingKey {
        var stringValue: String
        var intValue: Int? { nil }
        init?(stringValue: String) { self.stringValue = stringValue }
        init?(intValue: Int) { nil }
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        appPanelMode = (try? container.decodeIfPresent(String.self, forKey: .appPanelMode))
            .flatMap(AppPanelShortcutMode.init(rawValue:)) ?? .doubleTapRightCommand
        taskbarSlotModifier = (try? container.decodeIfPresent(String.self, forKey: .taskbarSlotModifier))
            .flatMap(TaskbarSlotModifier.init(rawValue:)) ?? .off
        if let decodedSwitcher = try? container.decodeIfPresent(KeyCombo.self, forKey: .switcherShortcut),
           decodedSwitcher.isAcceptableForWindowSwitcher {
            switcherShortcut = decodedSwitcher.normalizedForWindowSwitcher()
        } else {
            switcherShortcut = .commandTabSwitcher
        }
        switcherCurrentDesktop = (try? container.decode(Bool.self, forKey: .switcherCurrentDesktop)) ?? Self.defaults.switcherCurrentDesktop
        switcherMinimized = (try? container.decode(Bool.self, forKey: .switcherMinimized)) ?? Self.defaults.switcherMinimized
        switcherHidden = (try? container.decode(Bool.self, forKey: .switcherHidden)) ?? Self.defaults.switcherHidden
        var decoded: [ShortcutAction: KeyCombo] = [:]
        if let bindingsContainer = try? container.nestedContainer(keyedBy: DynamicKey.self, forKey: .bindings) {
            for key in bindingsContainer.allKeys {
                if let action = ShortcutAction(rawValue: key.stringValue),
                   let combo = try? bindingsContainer.decode(KeyCombo.self, forKey: key),
                   combo.isAcceptable {
                    decoded[action] = combo
                }
            }
        }
        bindings = decoded
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(appPanelMode, forKey: .appPanelMode)
        try container.encode(taskbarSlotModifier, forKey: .taskbarSlotModifier)
        try container.encode(switcherShortcut, forKey: .switcherShortcut)
        try container.encode(switcherCurrentDesktop, forKey: .switcherCurrentDesktop)
        try container.encode(switcherMinimized, forKey: .switcherMinimized)
        try container.encode(switcherHidden, forKey: .switcherHidden)
        let rawBindings = Dictionary(uniqueKeysWithValues: bindings.map { ($0.key.rawValue, $0.value) })
        try container.encode(rawBindings, forKey: .bindings)
    }

    public mutating func resetShortcuts() {
        appPanelMode = Self.defaults.appPanelMode
        taskbarSlotModifier = Self.defaults.taskbarSlotModifier
        switcherShortcut = Self.defaults.switcherShortcut
        bindings = Self.defaults.bindings
    }

    public var hasDefaultShortcuts: Bool {
        let norm = normalized
        return norm.appPanelMode == .doubleTapRightCommand &&
            norm.taskbarSlotModifier == .off &&
            norm.switcherShortcut.sameBinding(.commandTabSwitcher) &&
            norm.bindings.keys.allSatisfy { $0 == .toggleAppPanel }
    }

    public var fingerprint: String {
        let bindingList = ShortcutAction.allCases
            .compactMap { action in bindings[action].map { "\(action.rawValue)=\($0.keyCode):\($0.modifiers)" } }
            .joined(separator: ",")
        return "\(switcherCurrentDesktop)|\(switcherMinimized)|\(switcherHidden)|\(switcherShortcut.keyCode):\(switcherShortcut.modifiers)|\(appPanelMode.rawValue)|\(taskbarSlotModifier.rawValue)|\(bindingList)"
    }

    public func switcherMatches(_ combo: KeyCombo) -> Bool {
        switcherShortcut.sameBinding(combo) || switcherShortcut.switcherReverse.sameBinding(combo)
    }

    public func conflictsWithWindowSwitcher(for slotModifier: TaskbarSlotModifier) -> Bool {
        slotModifier.matches(switcherShortcut) || slotModifier.matches(switcherShortcut.switcherReverse)
    }

    public var normalized: Self {
        var copy = self
        if copy.switcherShortcut.isAcceptableForWindowSwitcher {
            copy.switcherShortcut = copy.switcherShortcut.normalizedForWindowSwitcher()
        } else {
            copy.switcherShortcut = .commandTabSwitcher
        }
        if copy.conflictsWithWindowSwitcher(for: copy.taskbarSlotModifier) {
            copy.switcherShortcut = .commandTabSwitcher
        }
        var kept: [ShortcutAction: KeyCombo] = [:]

        if copy.appPanelMode == .custom,
           let appPanelCombo = copy.bindings[.toggleAppPanel],
           appPanelCombo.isAcceptable,
           !copy.taskbarSlotModifier.matches(appPanelCombo),
           !copy.switcherMatches(appPanelCombo) {
            kept[.toggleAppPanel] = appPanelCombo
        }

        for action in ShortcutAction.allCases where action != .toggleAppPanel {
            guard let combo = copy.bindings[action],
                  combo.isAcceptable,
                  !copy.taskbarSlotModifier.matches(combo),
                  !copy.switcherMatches(combo),
                  !kept.values.contains(where: { $0.sameBinding(combo) }) else {
                continue
            }
            kept[action] = combo
        }

        if copy.appPanelMode != .custom,
           let preserved = copy.bindings[.toggleAppPanel],
           preserved.isAcceptable,
           !copy.taskbarSlotModifier.matches(preserved),
           !copy.switcherMatches(preserved),
           !kept.values.contains(where: { $0.sameBinding(preserved) }) {
            kept[.toggleAppPanel] = preserved
        }

        copy.bindings = kept
        return copy
    }

    public func activeBinding(
        for action: ShortcutAction,
        stickiesEnabled: Bool = true,
        runningAppsEnabled: Bool = true
    ) -> KeyCombo? {
        if action == .toggleAppPanel {
            guard appPanelMode == .custom else { return nil }
            return bindings[.toggleAppPanel].flatMap { $0.isAcceptable ? $0 : nil }
        }
        if action.requiresStickiesEnabled && !stickiesEnabled {
            return nil
        }
        if action.requiresRunningAppsEnabled && !runningAppsEnabled {
            return nil
        }
        return bindings[action].flatMap { $0.isAcceptable ? $0 : nil }
    }

    public func activeSingleBindings(
        stickiesEnabled: Bool = true,
        runningAppsEnabled: Bool = true
    ) -> [(ShortcutAction, KeyCombo)] {
        ShortcutAction.allCases.compactMap { action in
            activeBinding(
                for: action,
                stickiesEnabled: stickiesEnabled,
                runningAppsEnabled: runningAppsEnabled
            ).map { (action, $0) }
        }
    }

    public func conflict(for combo: KeyCombo, assigningTo target: ShortcutAction) -> ShortcutConflict? {
        if taskbarSlotModifier.matches(combo) {
            return .taskbarSlots(taskbarSlotModifier)
        }
        if switcherMatches(combo) {
            return .windowSwitcher(switcherShortcut)
        }
        for action in ShortcutAction.allCases where action != target {
            if action == .toggleAppPanel && appPanelMode != .custom { continue }
            if let existing = bindings[action], existing.sameBinding(combo) {
                return .action(action)
            }
        }
        return nil
    }

    public func conflictingActions(for slotModifier: TaskbarSlotModifier) -> [ShortcutAction] {
        guard slotModifier != .off else { return [] }
        return ShortcutAction.allCases.filter { action in
            if action == .toggleAppPanel && appPanelMode != .custom { return false }
            guard let existing = bindings[action] else { return false }
            return slotModifier.matches(existing)
        }
    }

    public func switcherConflict(for combo: KeyCombo) -> WindowSwitcherShortcutConflict? {
        guard combo.isAcceptableForWindowSwitcher else { return nil }
        let normalized = combo.normalizedForWindowSwitcher()
        let reverse = normalized.switcherReverse
        if taskbarSlotModifier.matches(normalized) || taskbarSlotModifier.matches(reverse) {
            return .taskbarSlots(taskbarSlotModifier)
        }
        let actions = ShortcutAction.allCases.filter { action in
            if action == .toggleAppPanel && appPanelMode != .custom { return false }
            guard let existing = bindings[action] else { return false }
            return existing.sameBinding(normalized) || existing.sameBinding(reverse)
        }
        if !actions.isEmpty {
            return .actions(actions)
        }
        return nil
    }

    public mutating func assign(_ combo: KeyCombo?, to action: ShortcutAction, replacingConflicts: Bool = false) {
        guard let combo else {
            bindings.removeValue(forKey: action)
            return
        }
        guard combo.isAcceptable else { return }
        if replacingConflicts {
            if taskbarSlotModifier.matches(combo) {
                taskbarSlotModifier = .off
            }
            if switcherMatches(combo) {
                switcherShortcut = .commandTabSwitcher
            }
            for other in ShortcutAction.allCases where other != action {
                if let existing = bindings[other], existing.sameBinding(combo) {
                    bindings.removeValue(forKey: other)
                }
            }
        } else if conflict(for: combo, assigningTo: action) != nil {
            return
        }
        bindings[action] = combo
    }

    public mutating func setTaskbarSlotModifier(_ modifier: TaskbarSlotModifier, clearingConflicts: Bool = false) {
        if modifier == .off {
            taskbarSlotModifier = .off
            return
        }
        let switcherConflicting = conflictsWithWindowSwitcher(for: modifier)
        let conflicts = conflictingActions(for: modifier)
        if switcherConflicting || !conflicts.isEmpty {
            guard clearingConflicts else { return }
            if switcherConflicting {
                switcherShortcut = .commandTabSwitcher
            }
            for action in conflicts {
                bindings.removeValue(forKey: action)
            }
        }
        taskbarSlotModifier = modifier
    }

    @discardableResult
    public mutating func setSwitcherShortcut(_ combo: KeyCombo, replacingConflicts: Bool = false) -> Bool {
        guard combo.isAcceptableForWindowSwitcher else { return false }
        let normalized = combo.normalizedForWindowSwitcher()
        let reverse = normalized.switcherReverse
        if switcherConflict(for: normalized) != nil {
            guard replacingConflicts else { return false }
            if taskbarSlotModifier.matches(normalized) || taskbarSlotModifier.matches(reverse) {
                taskbarSlotModifier = .off
            }
        }
        for action in ShortcutAction.allCases {
            if let existing = bindings[action],
               existing.sameBinding(normalized) || existing.sameBinding(reverse) {
                bindings.removeValue(forKey: action)
            }
        }
        switcherShortcut = normalized
        return true
    }
}

public enum TaskbarShortcutNavigation {
    public struct WindowEntry<ID: Equatable>: Equatable {
        public let id: ID
        public let focused: Bool
        public let minimized: Bool
        public let appHidden: Bool

        public init(id: ID, focused: Bool, minimized: Bool, appHidden: Bool) {
            self.id = id
            self.focused = focused
            self.minimized = minimized
            self.appHidden = appHidden
        }

        public var isActivelyFocused: Bool {
            focused && !minimized && !appHidden
        }
    }

    public struct SlotItem<ID: Equatable>: Equatable {
        public let pinnedBundleID: String?
        public let windows: [WindowEntry<ID>]

        public init(pinnedBundleID: String?, windows: [WindowEntry<ID>]) {
            self.pinnedBundleID = pinnedBundleID
            self.windows = windows
        }
    }

    public enum SlotDecision<ID: Equatable>: Equatable {
        case launchPinned(String)
        case toggleSingleWindow(ID)
        case activateWindow(ID)
    }

    public static func resolveSlot<ID>(_ item: SlotItem<ID>) -> SlotDecision<ID>? {
        if item.windows.isEmpty {
            return item.pinnedBundleID.map(SlotDecision.launchPinned)
        }
        if item.windows.count == 1 {
            return .toggleSingleWindow(item.windows[0].id)
        }
        if let focusedIndex = item.windows.firstIndex(where: \.isActivelyFocused) {
            let nextIndex = (focusedIndex + 1) % item.windows.count
            return .activateWindow(item.windows[nextIndex].id)
        }
        let target = item.windows.first { !$0.minimized && !$0.appHidden } ?? item.windows[0]
        return .activateWindow(target.id)
    }

    public static func stepWindow<ID>(in windows: [WindowEntry<ID>], forward: Bool) -> ID? {
        guard !windows.isEmpty else { return nil }
        if windows.count == 1 { return windows[0].id }
        if let focusedIndex = windows.firstIndex(where: \.isActivelyFocused) {
            let nextIndex = (focusedIndex + (forward ? 1 : windows.count - 1)) % windows.count
            return windows[nextIndex].id
        }
        return forward ? windows[0].id : windows[windows.count - 1].id
    }
}
