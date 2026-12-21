import Foundation

public enum EntranceKind: String, Codable, CaseIterable, Hashable, Sendable {
    case entrance
    case exit
    case both

    public var label: String {
        switch self {
        case .entrance: return "入口"
        case .exit: return "出口"
        case .both: return "出入口"
        }
    }

    public var shortLabel: String {
        switch self {
        case .entrance: return "入"
        case .exit: return "出"
        case .both: return "出入"
        }
    }

    /// 能进车的口（入口/出入口）。
    public var isDrivable: Bool { self != .exit }
}

/// 停车场出入口。停车场本身的坐标是「中心点」，出入口是开车真正要去的点。
public struct Entrance: Codable, Hashable, Sendable {
    public var kind: EntranceKind
    public var name: String
    public var latitude: Double
    public var longitude: Double
    public var note: String

    public init(kind: EntranceKind, name: String = "", latitude: Double, longitude: Double, note: String = "") {
        self.kind = kind
        self.name = name
        self.latitude = latitude
        self.longitude = longitude
        self.note = note
    }

    public var coordinate: Coordinate { Coordinate(latitude: latitude, longitude: longitude) }
}

/// 出入口规则（utils/entrances.js）。
public enum Entrances {
    public static let maxCount = 8
    public static let maxNameLength = 20
    public static let maxNoteLength = 40
    /// 出入口离停车场中心点的最大距离。再远基本是选点选错了。
    public static let maxDistanceMeters = 1000.0

    static func coordinateValue(_ value: Double?, min lower: Double, max upper: Double) -> Double? {
        guard let value, value.isFinite, value >= lower, value <= upper else { return nil }
        return value
    }

    /// 丢掉坐标无效的项，名称/备注截断，最多保留 8 个。
    public static func normalize(_ entrances: [Entrance]) -> [Entrance] {
        entrances.compactMap { raw -> Entrance? in
            guard let latitude = coordinateValue(raw.latitude, min: -90, max: 90),
                  let longitude = coordinateValue(raw.longitude, min: -180, max: 180) else { return nil }
            return Entrance(
                kind: raw.kind,
                name: raw.name.jsTrimmed.prefixString(maxNameLength),
                latitude: latitude,
                longitude: longitude,
                note: raw.note.jsTrimmed.prefixString(maxNoteLength)
            )
        }
        .prefix(maxCount)
        .map { $0 }
    }

    /// 没起名字时按类型和序号叫「入口1」「出入口2」。
    public static func label(_ entrance: Entrance, index: Int?) -> String {
        if !entrance.name.isEmpty { return entrance.name }
        guard let index else { return entrance.kind.label }
        return "\(entrance.kind.label)\(index + 1)"
    }

    public struct Indexed: Hashable, Sendable {
        public var entrance: Entrance
        public var index: Int
        public var label: String

        public var coordinate: Coordinate { entrance.coordinate }
    }

    /// 开车导航的目标：能进车的口。没有的话返回空数组，由调用方回退到中心点。
    public static func drivable(_ entrances: [Entrance]) -> [Indexed] {
        normalize(entrances).enumerated()
            .map { Indexed(entrance: $0.element, index: $0.offset, label: label($0.element, index: $0.offset)) }
            .filter { $0.entrance.kind.isDrivable }
    }

    public struct FarEntrance: Hashable, Sendable {
        public var index: Int
        public var label: String
        public var distanceMeters: Double
    }

    /// 离中心点太远的出入口。中心点无效时不判断。
    public static func far(from center: Coordinate?, _ entrances: [Entrance]) -> [FarEntrance] {
        normalize(entrances).enumerated().compactMap { index, entrance in
            guard let distance = Geo.distanceMeters(center, entrance.coordinate), distance > maxDistanceMeters else { return nil }
            return FarEntrance(index: index, label: label(entrance, index: index), distanceMeters: distance)
        }
    }

    /// 停车场所有可用来算距离的点：中心点 + 全部出入口。
    public static func accessPoints(location: Coordinate?, entrances: [Entrance]) -> [Coordinate] {
        var points: [Coordinate] = []
        if let location,
           coordinateValue(location.latitude, min: -90, max: 90) != nil,
           coordinateValue(location.longitude, min: -180, max: 180) != nil {
            points.append(location)
        }
        points.append(contentsOf: normalize(entrances).map(\.coordinate))
        return points
    }

    /// 地图上出入口标记的文字：推荐的口加「荐·」。
    public static func markerText(_ entrance: Entrance, recommended: Bool) -> String {
        let text = entrance.name.isEmpty ? entrance.kind.label : "\(entrance.kind.shortLabel)·\(entrance.name)"
        return recommended ? "荐·\(text)" : text
    }
}

/// 解码时宽松处理单个出入口：坐标可以是字符串，kind 不认识就当「出入口」。
struct RawEntrance: Decodable {
    var entrance: Entrance?

    enum CodingKeys: String, CodingKey { case kind, name, latitude, longitude, note }

    init(from decoder: Decoder) throws {
        guard let container = try? decoder.container(keyedBy: CodingKeys.self),
              let latitude = container.lenientDouble(.latitude),
              let longitude = container.lenientDouble(.longitude) else {
            entrance = nil
            return
        }
        let kind = container.lenientString(.kind).flatMap(EntranceKind.init(rawValue:)) ?? .both
        entrance = Entrance(
            kind: kind,
            name: container.lenientString(.name) ?? "",
            latitude: latitude,
            longitude: longitude,
            note: container.lenientString(.note) ?? ""
        )
    }
}
