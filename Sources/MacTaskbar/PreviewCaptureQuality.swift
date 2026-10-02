import AppKit

enum PreviewCaptureQuality: String, CaseIterable {
    case thumbnail, low, standard, high, retina, native
    var limit: CGFloat {
        switch self {
        case .thumbnail: return 320
        case .low: return 480
        case .standard: return 640
        case .high: return 960
        case .retina: return 1280
        case .native: return 0
        }
    }
    static let thumbnailOptions: [Self] = [.low,.high,.retina]
    static let fullSizeOptions: [Self] = [.high,.retina,.native]
    var thumbnailChoice: Self {
        switch self {
        case .thumbnail,.low: return .low
        case .standard,.high: return .high
        case .retina,.native: return .retina
        }
    }
    var fullSizeChoice: Self {
        switch self {
        case .thumbnail,.low,.standard,.high: return .high
        case .retina: return .retina
        case .native: return .native
        }
    }
    var thumbnailTitle: String {
        switch thumbnailChoice {
        case .low: return "Standard (480 px)"
        case .high: return "High (960 px)"
        default: return "Best (1280 px)"
        }
    }
    var fullSizeTitle: String {
        switch fullSizeChoice {
        case .high: return "Standard (960 px)"
        case .retina: return "High (1280 px)"
        default: return "Original (1:1 px)"
        }
    }
    func pixels(for size: CGSize, scale: CGFloat) -> CGSize {
        let width = max(1,size.width * scale), height = max(1,size.height * scale)
        let ratio = limit == 0 ? 1 : min(1,limit / max(width,height))
        return CGSize(width:max(1,(width * ratio).rounded()),height:max(1,(height * ratio).rounded()))
    }
}

/// Pixel-cache budget, independent of capture quality and freshness.
enum PreviewCacheBudget: Int, CaseIterable {
    case off = 0, economical = 128, balanced = 256, generous = 512
    var bytes: Int { rawValue * 1024 * 1024 }
    var title: String {
        switch self {
        case .off: return "Off"
        case .economical: return "Save memory (128 MiB)"
        case .balanced: return "Balanced (256 MiB)"
        case .generous: return "More cached previews (512 MiB)"
        }
    }
}

extension Settings {
    var previewCacheBudget: PreviewCacheBudget {
        get { (defaults.object(forKey:"previewCacheBudget") as? Int).flatMap(PreviewCacheBudget.init(rawValue:)) ?? .economical }
        set { defaults.set(newValue.rawValue,forKey:"previewCacheBudget"); changed?() }
    }
    var previewSmoothTransition: Bool {
        get { defaults.object(forKey:"previewSmoothTransition") as? Bool ?? true }
        set { defaults.set(newValue,forKey:"previewSmoothTransition"); changed?() }
    }
    var previewSmallQuality: PreviewCaptureQuality {
        get { (defaults.string(forKey:"previewSmallQuality").flatMap(PreviewCaptureQuality.init(rawValue:)) ?? .high).thumbnailChoice }
        set { defaults.set(newValue.thumbnailChoice.rawValue,forKey:"previewSmallQuality"); changed?() }
    }
    var previewFullQuality: PreviewCaptureQuality {
        get { (defaults.string(forKey:"previewFullQuality").flatMap(PreviewCaptureQuality.init(rawValue:)) ?? .native).fullSizeChoice }
        set { defaults.set(newValue.fullSizeChoice.rawValue,forKey:"previewFullQuality"); changed?() }
    }
    private func boundedPreviewValue(_ key: String, fallback: Double, maximum: Double) -> Double {
        let value = defaults.object(forKey:key) as? Double ?? fallback
        return value.isFinite ? min(maximum,max(0,value)) : fallback
    }
    var previewFullDelay: Double {
        get { boundedPreviewValue("previewFullDelay",fallback:1500,maximum:2000) }
        set { defaults.set(newValue.isFinite ? min(2000,max(0,newValue)) : 1500,forKey:"previewFullDelay"); changed?() }
    }
    var previewCacheLifespan: Double {
        get { boundedPreviewValue("previewCacheLifespan",fallback:30,maximum:60) }
        set { defaults.set(newValue.isFinite ? min(60,max(0,newValue)) : 30,forKey:"previewCacheLifespan"); changed?() }
    }
}
