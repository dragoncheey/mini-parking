import Foundation

/// 现场照片（停车场 evidence_photos）。
public struct EvidencePhoto: Codable, Hashable, Sendable {
    public var path: String
    public var uploadedUrl: String
    public var storageBucket: String
    public var storagePath: String

    public init(uploadedUrl: String, storageBucket: String = "", storagePath: String = "") {
        self.path = uploadedUrl
        self.uploadedUrl = uploadedUrl
        self.storageBucket = storageBucket
        self.storagePath = storagePath
    }

    /// 展示用地址：优先上传后的地址。
    public var displayURL: URL? { URL(string: uploadedUrl.isEmpty ? path : uploadedUrl) }

    enum CodingKeys: String, CodingKey { case path, uploadedUrl, storageBucket, storagePath, uploaded }

    public init(from decoder: Decoder) throws {
        if let single = try? decoder.singleValueContainer(), let text = try? single.decode(String.self) {
            path = text
            uploadedUrl = text
            storageBucket = ""
            storagePath = ""
            return
        }
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let path = container.lenientString(.path) ?? ""
        let uploadedUrl = container.lenientString(.uploadedUrl) ?? path
        self.path = path.isEmpty ? uploadedUrl : path
        self.uploadedUrl = uploadedUrl
        self.storageBucket = container.lenientString(.storageBucket) ?? ""
        self.storagePath = container.lenientString(.storagePath) ?? ""
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(uploadedUrl, forKey: .path)
        try container.encode(uploadedUrl, forKey: .uploadedUrl)
        try container.encode(storageBucket, forKey: .storageBucket)
        try container.encode(storagePath, forKey: .storagePath)
        try container.encode(true, forKey: .uploaded)
    }
}

public struct LotOwner: Hashable, Sendable {
    public var id: String
    public var nickname: String
    public var avatarUrl: String
    public var avatarText: String
    public var avatarColor: String
}

public struct LotAccess: Hashable, Sendable {
    /// 「怎么进」文字说明；没填时服务端给「入口待补充」。
    public var entrance: String
    public var walkingPenaltyMinutes: Double
    public var tags: [String]

    public static let placeholder = "入口待补充"
    public var hasEntranceTip: Bool { !entrance.isEmpty && entrance != Self.placeholder }
}

public struct VoteStats: Hashable, Sendable {
    public var up: Int
    public var down: Int
}

/// 停车场（服务端 normalizeLotRow 的输出，再按小程序 storage.normalizeParkingLot 兜底）。
public struct ParkingLot: Identifiable, Hashable, Sendable, Decodable {
    public var id: String
    public var name: String
    public var address: String
    public var source: String
    public var updatedAt: String
    public var confidence: Double
    public var rawConfidence: Double
    public var availability: String
    public var parkingType: String
    public var distanceHintMeters: Double?
    public var location: Coordinate?
    public var entrances: [Entrance]
    public var area: [Coordinate]
    public var routes: LotRoutes?
    public var access: LotAccess
    public var pricing: PricingRule
    public var evidencePhotos: [EvidencePhoto]
    public var recognitionStatus: String
    public var ownerId: String
    public var owner: LotOwner
    public var openReports: Int
    public var voteStats: VoteStats

    enum CodingKeys: String, CodingKey {
        case id, name, address, source, updatedAt, updated_at, created_at
        case confidence, credibility, rawConfidence, availability, parkingType, parking_type
        case distanceHintMeters, distance, location, latitude, longitude
        case entrances, area, routes, access, entrance_tip, walk_extra_minutes
        case pricing, evidence, evidence_photos, ownerId, owner_openid, owner, owner_nickname, owner_avatar
        case openReports, open_reports, voteStats, upvotes, downvotes
    }

    enum AccessKeys: String, CodingKey { case entrance, walkingPenaltyMinutes, tags }
    enum EvidenceKeys: String, CodingKey { case photos, recognitionStatus }
    enum OwnerKeys: String, CodingKey { case id, nickname, avatarUrl, avatarText, avatarColor }
    enum VoteKeys: String, CodingKey { case up, down }

    static let availabilityMap = [
        "plenty": "high", "few": "medium", "full": "low",
        "high": "high", "medium": "medium", "low": "low", "unknown": "unknown"
    ]

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        guard let id = c.lenientString(.id), !id.isEmpty else {
            throw DecodingError.dataCorrupted(.init(codingPath: decoder.codingPath, debugDescription: "missing id"))
        }
        self.id = id
        name = c.lenientString(.name) ?? ""
        address = c.lenientString(.address) ?? ""
        source = c.lenientString(.source) ?? "user"
        updatedAt = c.lenientString(.updatedAt) ?? c.lenientString(.updated_at) ?? c.lenientString(.created_at) ?? ""
        confidence = c.lenientDouble(.confidence) ?? c.lenientDouble(.credibility) ?? 50
        rawConfidence = c.lenientDouble(.rawConfidence) ?? confidence
        availability = Self.availabilityMap[c.lenientString(.availability) ?? ""] ?? "unknown"
        parkingType = c.lenientString(.parkingType) ?? c.lenientString(.parking_type) ?? "unknown"
        distanceHintMeters = c.lenientDouble(.distanceHintMeters) ?? c.lenientDouble(.distance)

        if let location = c.lenient(Coordinate.self, .location) {
            self.location = location
        } else if let latitude = c.lenientDouble(.latitude), let longitude = c.lenientDouble(.longitude) {
            self.location = Coordinate(latitude: latitude, longitude: longitude)
        } else {
            self.location = nil
        }

        entrances = Entrances.normalize(Self.decodeJSONArray(RawEntrance.self, c, .entrances).compactMap(\.entrance))
        area = Area.normalize(Self.decodeJSONArray(Coordinate.self, c, .area))
        routes = c.lenient(LotRoutes.self, .routes).flatMap(Routes.normalize)

        let accessContainer = try? c.nestedContainer(keyedBy: AccessKeys.self, forKey: .access)
        let entranceTip = accessContainer?.lenientString(.entrance) ?? c.lenientString(.entrance_tip) ?? ""
        access = LotAccess(
            entrance: entranceTip.isEmpty ? LotAccess.placeholder : entranceTip,
            walkingPenaltyMinutes: JS.or(accessContainer?.lenientDouble(.walkingPenaltyMinutes), c.lenientDouble(.walk_extra_minutes)) ?? 0,
            tags: accessContainer?.lenient([String].self, .tags) ?? []
        )

        pricing = c.lenient(PricingRule.self, .pricing) ?? PricingRule()

        let evidenceContainer = try? c.nestedContainer(keyedBy: EvidenceKeys.self, forKey: .evidence)
        evidencePhotos = evidenceContainer?.lenient(LossyArray<EvidencePhoto>.self, .photos)?.elements
            ?? c.lenient(LossyArray<EvidencePhoto>.self, .evidence_photos)?.elements
            ?? []
        recognitionStatus = evidenceContainer?.lenientString(.recognitionStatus)
            ?? (evidencePhotos.isEmpty ? "无照片证据" : "已上传现场图片")

        let ownerContainer = try? c.nestedContainer(keyedBy: OwnerKeys.self, forKey: .owner)
        ownerId = c.lenientString(.ownerId) ?? c.lenientString(.owner_openid) ?? ownerContainer?.lenientString(.id) ?? ""
        let ownerName = ownerContainer?.lenientString(.nickname)
            ?? c.lenientString(.owner_nickname).flatMap { $0.isEmpty ? nil : $0 }
            ?? (source == "user" ? "用户分享" : "官方数据")
        owner = LotOwner(
            id: ownerContainer?.lenientString(.id) ?? ownerId,
            nickname: ownerName,
            avatarUrl: ownerContainer?.lenientString(.avatarUrl) ?? c.lenientString(.owner_avatar) ?? "",
            avatarText: ownerContainer?.lenientString(.avatarText) ?? (ownerName.isEmpty ? "用" : String(ownerName.prefix(1))),
            avatarColor: ownerContainer?.lenientString(.avatarColor) ?? (source == "user" ? "#166a5b" : "#5d6f7d")
        )

        openReports = Int(c.lenientDouble(.openReports) ?? c.lenientDouble(.open_reports) ?? 0)

        let voteContainer = try? c.nestedContainer(keyedBy: VoteKeys.self, forKey: .voteStats)
        voteStats = VoteStats(
            up: Int(c.lenientDouble(.upvotes) ?? voteContainer?.lenientDouble(.up) ?? 0),
            down: Int(c.lenientDouble(.downvotes) ?? voteContainer?.lenientDouble(.down) ?? 0)
        )
    }

    /// 字段可能是数组，也可能是 JSON 字符串（老数据）。
    private static func decodeJSONArray<T: Decodable>(_ type: T.Type, _ c: KeyedDecodingContainer<CodingKeys>, _ key: CodingKeys) -> [T] {
        if let list = c.lenient(LossyArray<T>.self, key) { return list.elements }
        if let text = c.lenientString(key), let data = text.data(using: .utf8),
           let list = try? JSONDecoder().decode(LossyArray<T>.self, from: data) {
            return list.elements
        }
        return []
    }

    public var hasLocation: Bool { location?.isValid == true }
    public var isUserShared: Bool { source == "user" }
}

// MARK: - 车辆

public enum VehicleType: String, Codable, CaseIterable, Hashable, Sendable {
    case newEnergy = "new_energy"
    case fuel

    public var label: String {
        switch self {
        case .newEnergy: return "新能源小型车"
        case .fuel: return "燃油小型车"
        }
    }
}

public struct Vehicle: Identifiable, Hashable, Sendable, Decodable {
    public var id: String
    public var plateNumber: String
    public var vehicleType: VehicleType

    public init(id: String, plateNumber: String, vehicleType: VehicleType) {
        self.id = id
        self.plateNumber = plateNumber
        self.vehicleType = vehicleType
    }

    enum CodingKeys: String, CodingKey { case id, plate, plateNumber, type, vehicleType }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        guard let id = c.lenientString(.id) else {
            throw DecodingError.dataCorrupted(.init(codingPath: decoder.codingPath, debugDescription: "missing id"))
        }
        self.id = id
        plateNumber = c.lenientString(.plate) ?? c.lenientString(.plateNumber) ?? ""
        let type = c.lenientString(.type) ?? c.lenientString(.vehicleType) ?? ""
        vehicleType = VehicleType(rawValue: type) ?? .fuel
    }

    public var plateDisplay: String { Plate.format(plateNumber) }
}

// MARK: - 账号

/// 当前登录用户（服务端 users 表一行）。id 用 openid，和停车场的 ownerId 对得上。
public struct AppUser: Codable, Hashable, Sendable {
    public var id: String
    public var nickname: String
    public var avatarUrl: String

    public init(id: String, nickname: String, avatarUrl: String) {
        self.id = id
        self.nickname = nickname
        self.avatarUrl = avatarUrl
    }

    enum CodingKeys: String, CodingKey { case id, openid, nickname, avatarUrl, avatar_url }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = c.lenientString(.openid) ?? c.lenientString(.id) ?? ""
        nickname = c.lenientString(.nickname) ?? ""
        avatarUrl = c.lenientString(.avatarUrl) ?? c.lenientString(.avatar_url) ?? ""
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(id, forKey: .id)
        try c.encode(nickname, forKey: .nickname)
        try c.encode(avatarUrl, forKey: .avatarUrl)
    }

    public var displayName: String { nickname.isEmpty ? "停车用户" : nickname }
    public var avatarText: String { String(displayName.prefix(1)) }
}

// MARK: - 反馈

public enum ReportType: String, CaseIterable, Codable, Hashable, Sendable {
    case priceWrong = "price_wrong"
    case closed
    case locationWrong = "location_wrong"
    case entranceWrong = "entrance_wrong"
    case other

    public var label: String {
        switch self {
        case .priceWrong: return "收费变了"
        case .closed: return "停车场关了/不对外"
        case .locationWrong: return "位置不对"
        case .entranceWrong: return "出入口不对"
        case .other: return "其他问题"
        }
    }

    public var notePlaceholder: String {
        self == .priceWrong ? "现在怎么收费？例如：每小时 8 元" : "补充说明（选填）"
    }
}

public struct ReportSummary: Decodable, Hashable, Sendable {
    public struct Item: Decodable, Hashable, Sendable {
        public var type: String
        public var note: String
        public var createdAt: String
    }

    public var total: Int
    public var byType: [String: Int]
    public var latest: [Item]

    public init(total: Int = 0, byType: [String: Int] = [:], latest: [Item] = []) {
        self.total = total
        self.byType = byType
        self.latest = latest
    }

    /// 「收费变了 2、位置不对 1」。
    public var summaryText: String {
        ReportType.allCases
            .compactMap { type in byType[type.rawValue].flatMap { $0 > 0 ? "\(type.label) \($0)" : nil } }
            .joined(separator: "、")
    }
}

// MARK: - 识别结果

/// /api/recognize-parking 返回的 recognition（utils/recognition.js normalizeRecognition 的输出）。
public struct RecognitionResult: Decodable, Hashable, Sendable {
    public var name: String
    public var address: String
    public var entrance: String
    public var latitude: Double?
    public var longitude: Double?
    public var pricing: PricingRule
    public var availability: String
    public var walkingPenaltyMinutes: Double?
    public var confidence: Double
    public var evidenceSummary: String
    public var warnings: [String]

    enum CodingKeys: String, CodingKey {
        case name, address, entrance, location, pricing, availability, walkingPenaltyMinutes, confidence, evidenceSummary, warnings
    }

    enum LocationKeys: String, CodingKey { case latitude, longitude }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        name = c.lenientString(.name) ?? ""
        address = c.lenientString(.address) ?? ""
        entrance = c.lenientString(.entrance) ?? ""
        let locationContainer = try? c.nestedContainer(keyedBy: LocationKeys.self, forKey: .location)
        latitude = locationContainer?.lenientDouble(.latitude)
        longitude = locationContainer?.lenientDouble(.longitude)
        pricing = c.lenient(PricingRule.self, .pricing) ?? PricingRule()
        availability = c.lenientString(.availability) ?? ""
        walkingPenaltyMinutes = c.lenientDouble(.walkingPenaltyMinutes)
        confidence = c.lenientDouble(.confidence) ?? 0
        evidenceSummary = c.lenientString(.evidenceSummary) ?? ""
        warnings = c.lenient([String].self, .warnings) ?? []
    }
}
