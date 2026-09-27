import AppKit
import TaskbarCore

@MainActor final class ShelfSettingsWindow: NSObject {
    let window: NSWindow
    private let settings: Settings
    private var sliders: [NSSlider] = []
    private var amounts: [NSTextField] = []
    private let appearanceChoice = NSPopUpButton()
    private let animationChoice = NSPopUpButton()
    init(settings: Settings) {
        self.settings = settings
        window = NSWindow(contentRect: NSRect(x: 0,y: 0,width: 510,height: 454),styleMask: [.titled,.closable],backing: .buffered,defer: false)
        super.init()
        window.title = "Launchpad Settings"; window.isReleasedWhenClosed = false; window.center()
        let content = NSView(frame: NSRect(x: 0,y: 0,width: 510,height: 454)); window.contentView = content
        let description = NSTextField(wrappingLabelWithString: "Choose the panel size, apps per page, appearance and animation. The grid fits smaller displays automatically.")
        description.frame = NSRect(x: 24,y: 387,width: 462,height: 42); content.addSubview(description)
        let labels = ["Columns", "Rows", "Panel width", "Panel height"]
        let ranges: [(Double,Double)] = [(6,12),(4,7),(760,1440),(570,1000)]
        for index in 0..<4 {
            let y = CGFloat(341-index*44)
            let label = NSTextField(labelWithString: labels[index]); label.frame = NSRect(x: 24,y: y+3,width: 110,height: 20); content.addSubview(label)
            let slider = NSSlider(value: 0,minValue: ranges[index].0,maxValue: ranges[index].1,target: self,action: #selector(change(_:)))
            slider.tag = index; slider.frame = NSRect(x: 132,y: y,width: 260,height: 26)
            slider.isContinuous = false; slider.setAccessibilityLabel(labels[index]); slider.setAccessibilityIdentifier("shelf-setting-\(index)")
            if index < 2 { slider.numberOfTickMarks = Int(ranges[index].1-ranges[index].0+1); slider.allowsTickMarkValuesOnly = true }
            sliders.append(slider); content.addSubview(slider)
            let amount = NSTextField(labelWithString: ""); amount.frame = NSRect(x: 400,y: y+3,width: 86,height: 20); amounts.append(amount); content.addSubview(amount)
        }
        let appearanceLabel = NSTextField(labelWithString: "Appearance")
        appearanceLabel.frame = NSRect(x: 24,y: 169,width: 110,height: 20); content.addSubview(appearanceLabel)
        appearanceChoice.frame = NSRect(x: 132,y: 164,width: 260,height: 28)
        appearanceChoice.addItems(withTitles: ShelfAppearance.allCases.map(\.title))
        appearanceChoice.target = self; appearanceChoice.action = #selector(changeAppearance(_:))
        appearanceChoice.setAccessibilityLabel("Launchpad appearance")
        appearanceChoice.setAccessibilityIdentifier("shelf-appearance")
        content.addSubview(appearanceChoice)
        let animationLabel = NSTextField(labelWithString: "Animation")
        animationLabel.frame = NSRect(x: 24,y: 125,width: 110,height: 20); content.addSubview(animationLabel)
        animationChoice.frame = NSRect(x: 132,y: 120,width: 260,height: 28)
        animationChoice.addItems(withTitles: ShelfAnimation.allCases.map(\.title))
        animationChoice.target = self; animationChoice.action = #selector(changeAnimation(_:))
        animationChoice.setAccessibilityLabel("Launchpad animation")
        animationChoice.setAccessibilityIdentifier("shelf-animation")
        content.addSubview(animationChoice)
        let note = NSTextField(wrappingLabelWithString: "Centered taskbars open Launchpad at the display center. Left-aligned taskbars open it above the grid icon.")
        note.font = .systemFont(ofSize: 11); note.textColor = .secondaryLabelColor; note.frame = NSRect(x: 24,y: 61,width: 462,height: 36); content.addSubview(note)
        let reset = NSButton(title: "Reset Size & Grid",target: self,action: #selector(reset)); reset.frame = NSRect(x: 20,y: 16,width: 166,height: 30); content.addSubview(reset)
        let done = NSButton(title: "Done",target: self,action: #selector(close)); done.keyEquivalent = "\r"; done.frame = NSRect(x: 395,y: 16,width: 92,height: 30); content.addSubview(done)
        refresh()
    }
    func show() { refresh(); NSApp.activate(ignoringOtherApps: true); window.makeKeyAndOrderFront(nil) }
    private func refresh() {
        appearanceChoice.selectItem(at: ShelfAppearance.allCases.firstIndex(of: settings.shelfAppearance) ?? 0)
        animationChoice.selectItem(at: ShelfAnimation.allCases.firstIndex(of: settings.shelfAnimation) ?? 0)
        let value = settings.shelfConfiguration
        let values = [Double(value.columns),Double(value.rows),value.width,value.height]
        for i in 0..<4 { sliders[i].doubleValue = values[i]; amounts[i].stringValue = "\(Int(values[i]))"+(i > 1 ? " pt" : "") }
    }
    @objc private func change(_ sender: NSSlider) {
        settings.shelfConfiguration = ShelfConfiguration(columns: Int(sliders[0].doubleValue.rounded()),rows: Int(sliders[1].doubleValue.rounded()),width: (sliders[2].doubleValue/10).rounded()*10,height: (sliders[3].doubleValue/10).rounded()*10)
        refresh()
    }
    @objc private func changeAppearance(_ sender: NSPopUpButton) {
        guard ShelfAppearance.allCases.indices.contains(sender.indexOfSelectedItem) else { return }
        settings.shelfAppearance = ShelfAppearance.allCases[sender.indexOfSelectedItem]
        refresh()
    }
    @objc private func changeAnimation(_ sender: NSPopUpButton) {
        guard ShelfAnimation.allCases.indices.contains(sender.indexOfSelectedItem) else { return }
        settings.shelfAnimation = ShelfAnimation.allCases[sender.indexOfSelectedItem]
        refresh()
    }
    @objc private func reset() { settings.shelfConfiguration = .init(); refresh() }
    @objc private func close() { window.orderOut(nil) }
}
