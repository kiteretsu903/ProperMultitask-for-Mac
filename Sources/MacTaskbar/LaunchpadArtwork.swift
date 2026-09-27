import AppKit

@MainActor enum LaunchpadArtwork {
    static let image: NSImage? = {
        let sourceURL = Bundle.main.url(forResource: "LaunchpadRocket",withExtension: "png") ??
            URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
                .deletingLastPathComponent().appendingPathComponent("Resources/LaunchpadRocket.png")
        guard let source = NSImage(contentsOf: sourceURL) else { return nil }
        // Crop the selected generated artwork's transparent presentation margin.
        // Preserve its original pixels; fill the button with the square icon face.
        let crop = NSRect(x: source.size.width * 144/1280,y: source.size.height * 170/1280,
                          width: source.size.width * 964/1280,height: source.size.height * 964/1280)
        let image = NSImage(size: NSSize(width: 256,height: 256))
        image.lockFocus()
        source.draw(in: NSRect(x: 0,y: 0,width: 256,height: 256),from: crop,operation: .copy,fraction: 1)
        image.unlockFocus()
        image.isTemplate = false
        return image
    }()
}
