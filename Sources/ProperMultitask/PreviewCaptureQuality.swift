import AppKit

enum PreviewCaptureQuality: String, CaseIterable {
    case standard, high, best, original
    var limit: CGFloat? {
        switch self {
        case .standard: return 480
        case .high: return 960
        case .best: return 1280
        case .original: return nil
        }
    }
    static let thumbnailOptions: [Self] = [.standard,.high,.best]
    static let fullSizeOptions: [Self] = [.high,.best,.original]
    var thumbnailTitle: String {
        switch self {
        case .standard: return "Standard (480 px)"
        case .high: return "High (960 px)"
        case .best, .original: return "Best (1280 px)"
        }
    }
    var fullSizeTitle: String {
        switch self {
        case .standard, .high: return "Standard (960 px)"
        case .best: return "High (1280 px)"
        case .original: return "Original (1:1 px)"
        }
    }
    func pixels(for size: CGSize, scale: CGFloat) -> CGSize {
        let width = max(1,size.width * scale), height = max(1,size.height * scale)
        let ratio = limit.map { min(1,$0 / max(width,height)) } ?? 1
        return CGSize(width:max(1,(width * ratio).rounded()),height:max(1,(height * ratio).rounded()))
    }
}

extension Settings {
    var previewImageCaching: Bool {
        get { defaults.object(forKey:"previewImageCaching") as? Bool ?? true }
        set { defaults.set(newValue,forKey:"previewImageCaching"); changed?() }
    }
    var previewSmoothTransition: Bool {
        get { defaults.object(forKey:"previewSmoothTransition") as? Bool ?? true }
        set { defaults.set(newValue,forKey:"previewSmoothTransition"); changed?() }
    }
    var previewSmallQuality: PreviewCaptureQuality {
        get { defaults.string(forKey:"previewSmallQuality").flatMap(PreviewCaptureQuality.init(rawValue:)).flatMap { PreviewCaptureQuality.thumbnailOptions.contains($0) ? $0 : nil } ?? .high }
        set { defaults.set(newValue.rawValue,forKey:"previewSmallQuality"); changed?() }
    }
    var previewFullQuality: PreviewCaptureQuality {
        get { defaults.string(forKey:"previewFullQuality").flatMap(PreviewCaptureQuality.init(rawValue:)).flatMap { PreviewCaptureQuality.fullSizeOptions.contains($0) ? $0 : nil } ?? .original }
        set { defaults.set(newValue.rawValue,forKey:"previewFullQuality"); changed?() }
    }
    var previewFullDelay: Double {
        get { bounded("previewFullDelay",in: 0...2000,fallback: 200) }
        set { defaults.set(newValue,forKey:"previewFullDelay"); changed?() }
    }
    var previewFullBackdrop: Bool {
        get { defaults.object(forKey:"previewFullBackdrop") as? Bool ?? false }
        set { defaults.set(newValue,forKey:"previewFullBackdrop"); changed?() }
    }
}
