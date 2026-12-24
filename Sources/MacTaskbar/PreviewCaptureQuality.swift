import AppKit

enum PreviewCaptureQuality: String, CaseIterable {
    case low, high, retina, native
    var limit: CGFloat {
        switch self {
        case .low: return 480
        case .high: return 960
        case .retina: return 1280
        case .native: return 0
        }
    }
    static let thumbnailOptions: [Self] = [.low,.high,.retina]
    static let fullSizeOptions: [Self] = [.high,.retina,.native]
    var thumbnailTitle: String {
        switch self {
        case .low: return "Standard (480 px)"
        case .high: return "High (960 px)"
        case .retina, .native: return "Best (1280 px)"
        }
    }
    var fullSizeTitle: String {
        switch self {
        case .low, .high: return "Standard (960 px)"
        case .retina: return "High (1280 px)"
        case .native: return "Original (1:1 px)"
        }
    }
    func pixels(for size: CGSize, scale: CGFloat) -> CGSize {
        let width = max(1,size.width * scale), height = max(1,size.height * scale)
        let ratio = limit == 0 ? 1 : min(1,limit / max(width,height))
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
        get { defaults.string(forKey:"previewFullQuality").flatMap(PreviewCaptureQuality.init(rawValue:)).flatMap { PreviewCaptureQuality.fullSizeOptions.contains($0) ? $0 : nil } ?? .native }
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
