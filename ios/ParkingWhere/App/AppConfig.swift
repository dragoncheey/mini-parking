import Foundation

enum AppConfig {
    /// 线上后端（与小程序共用同一套 API）。
    static let productionBaseURL = URL(string: "https://parking.kuaidianfanfan.com")!

    /// Debug 版可以在 Xcode Scheme 的环境变量里设 `API_BASE_URL=http://127.0.0.1:8787` 连本地后端。
    static var baseURL: URL {
        #if DEBUG
        if let override = ProcessInfo.processInfo.environment["API_BASE_URL"], let url = URL(string: override) {
            return url
        }
        #endif
        return productionBaseURL
    }

    /// 调试包不带 Sign in with Apple 能力，这样免费 Apple ID 也能签名装到自己的 iPhone。
    static var supportsAppleSignIn: Bool {
        #if DEBUG
        return false
        #else
        return true
        #endif
    }

    /// 连的是线上后端（没有用 API_BASE_URL 换成本地后端）。
    static var usesProductionBackend: Bool { baseURL == productionBaseURL }

    static let requestTimeout: TimeInterval = 30
    static let recognitionTimeout: TimeInterval = 60

    /// 目的地 3 公里内搜索；结果太少时自动放大到 10 公里一次。
    static let searchRadiusMeters = 3000.0
    static let wideSearchRadiusMeters = 10000.0
    static let minResultsBeforeWidening = 3
    /// 地图上最多画多少个停车场标记。
    static let maxMapLots = 12

    static let defaultDurationMinutes = 30.0
    static let maxDurationMinutes = 7.0 * 1440 + 23 * 60 + 59

    /// 证据照片：最长边和 JPEG 质量（与小程序压缩后的体积相当）。
    static let evidenceImageMaxDimension: CGFloat = 1600
    static let evidenceImageQuality: CGFloat = 0.7
    static let maxEvidencePhotos = 6
    static let maxRecognitionPhotos = 3

    /// 默认地图中心（没有定位和目的地时）。
    static let fallbackCenter = (latitude: 31.23041, longitude: 121.4737)
}
