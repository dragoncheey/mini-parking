import Foundation

/// 服务端附加的一段路线：entranceIndex 是出入口下标，-1 表示停车场中心点。
public struct RouteLeg: Codable, Hashable, Sendable {
    public var entranceIndex: Int
    public var meters: Double
    public var seconds: Double?

    public init(entranceIndex: Int, meters: Double, seconds: Double?) {
        self.entranceIndex = entranceIndex
        self.meters = meters
        self.seconds = seconds
    }

    enum CodingKeys: String, CodingKey { case entranceIndex, meters, seconds }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let index = c.lenientDouble(.entranceIndex) ?? .nan
        guard index.isFinite, index == index.rounded(), index >= Double(Routes.centerIndex),
              let meters = c.lenientDouble(.meters), meters >= 0 else {
            throw DecodingError.dataCorrupted(.init(codingPath: decoder.codingPath, debugDescription: "invalid leg"))
        }
        entranceIndex = Int(index)
        self.meters = JS.round(meters)
        seconds = c.lenientDouble(.seconds).flatMap { $0 >= 0 ? $0 : nil }
    }
}

/// lot.routes：{ provider, walking: [...], driving: [...] }
public struct LotRoutes: Codable, Hashable, Sendable {
    public var provider: String
    public var walking: [RouteLeg]
    public var driving: [RouteLeg]

    public init(provider: String, walking: [RouteLeg], driving: [RouteLeg]) {
        self.provider = provider
        self.walking = walking
        self.driving = driving
    }

    enum CodingKeys: String, CodingKey { case provider, walking, driving }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        provider = c.lenientString(.provider) ?? ""
        walking = c.lenient(LossyArray<RouteLeg>.self, .walking)?.elements ?? []
        driving = c.lenient(LossyArray<RouteLeg>.self, .driving)?.elements ?? []
    }
}

public enum DistanceSource: String, Hashable, Sendable {
    /// 地图路线服务算出的步行/驾车路线。
    case route
    /// 路线缺失时的直线兜底，界面上必须写「直线」。
    case straight
}

/// 步行到目的地的一段：有路线用路线，没有时用直线兜底。
public struct WalkingLeg: Hashable, Sendable {
    public var entranceIndex: Int
    public var meters: Double
    public var seconds: Double
    public var source: DistanceSource
}

public struct RankedEntrance: Hashable, Sendable {
    public var entrance: Entrance
    public var index: Int
    public var label: String
    public var walk: WalkingLeg?
    public var drive: RouteLeg?
    /// 开到这个口 + 从这个口走到目的地的耗时（秒）；缺数据时为 nil。
    public var cost: Double?
    public var order: Int
}

public struct RouteSummary: Hashable, Sendable {
    public var walking: WalkingLeg?
    public var walkingLegs: [WalkingLeg]
    public var driving: RouteLeg?
    public var drivingLegs: [RouteLeg]
    public var rankedEntrances: [RankedEntrance]
    public var recommendedEntrance: RankedEntrance?
}

/// 路线距离（utils/routes.js）。
/// 停车场的「距离」不按地图直线算：步行 = 目的地 ↔ 出入口的步行路线；驾车 = 当前位置 → 能进车的入口。
/// 路线由服务端附在停车场数据上；服务未配置或请求失败时才退回直线距离，并明确标为「直线」。
public enum Routes {
    public static let centerIndex = -1
    public static let walkingMetersPerMinute = 80.0

    struct Target {
        var entranceIndex: Int
        var coordinate: Coordinate
    }

    public static func normalize(_ routes: LotRoutes) -> LotRoutes? {
        routes.walking.isEmpty && routes.driving.isEmpty ? nil : routes
    }

    private static func centerTarget(_ lot: ParkingLot) -> Target? {
        guard let location = lot.location, location.isValid else { return nil }
        return Target(entranceIndex: centerIndex, coordinate: location)
    }

    /// 步行目标：全部出入口（车行出口通常也能走人）；没标出入口时用中心点。
    static func walkingTargets(_ lot: ParkingLot) -> [Target] {
        let entrances = Entrances.normalize(lot.entrances)
        if !entrances.isEmpty {
            return entrances.enumerated().map { Target(entranceIndex: $0.offset, coordinate: $0.element.coordinate) }
        }
        return centerTarget(lot).map { [$0] } ?? []
    }

    static func walkingSeconds(fromMeters meters: Double) -> Double {
        (meters / walkingMetersPerMinute) * 60
    }

    private static func findLeg(_ legs: [RouteLeg], _ entranceIndex: Int) -> RouteLeg? {
        legs.first { $0.entranceIndex == entranceIndex }
    }

    static func buildWalkingLegs(_ lot: ParkingLot, destination: Coordinate?, routes: LotRoutes?) -> [WalkingLeg] {
        let routeLegs = routes?.walking ?? []
        return walkingTargets(lot).compactMap { target in
            if let routeLeg = findLeg(routeLegs, target.entranceIndex) {
                return WalkingLeg(
                    entranceIndex: target.entranceIndex,
                    meters: routeLeg.meters,
                    seconds: routeLeg.seconds ?? walkingSeconds(fromMeters: routeLeg.meters),
                    source: .route
                )
            }
            guard let meters = Geo.distanceMeters(destination, target.coordinate) else { return nil }
            return WalkingLeg(
                entranceIndex: target.entranceIndex,
                meters: meters,
                seconds: walkingSeconds(fromMeters: meters),
                source: .straight
            )
        }
    }

    private static func pickMin<T>(_ list: [T], _ value: (T) -> Double) -> T? {
        list.reduce(nil) { best, item in
            guard let best else { return item }
            return value(item) < value(best) ? item : best
        }
    }

    /// 开车该去哪个口：按「开到这个口 + 从这个口走到目的地」的耗时排序。
    /// 驾车耗时只有所有口都有数据时才参与比较，否则只比步行。
    static func rankEntrances(_ lot: ParkingLot, routes: LotRoutes?, walkingLegs: [WalkingLeg]) -> [RankedEntrance] {
        let drivable = Entrances.drivable(lot.entrances)
        let legs: [RouteLeg?] = drivable.map { entrance in routes.flatMap { findLeg($0.driving, entrance.index) } }
        let useDriving = !drivable.isEmpty && legs.allSatisfy { $0?.seconds != nil }

        return drivable.enumerated()
            .map { order, entrance -> RankedEntrance in
                let walk = walkingLegs.first { $0.entranceIndex == entrance.index }
                let drive = legs[order]
                var cost = walk?.seconds
                if useDriving, let driveSeconds = drive?.seconds {
                    cost = (cost ?? 0) + driveSeconds
                }
                return RankedEntrance(
                    entrance: entrance.entrance,
                    index: entrance.index,
                    label: entrance.label,
                    walk: walk,
                    drive: drive,
                    cost: cost,
                    order: order
                )
            }
            .jsSorted { a, b in
                switch (a.cost, b.cost) {
                case (nil, nil): return Double(a.order - b.order)
                case (nil, _): return 1
                case (_, nil): return -1
                case let (costA?, costB?): return JS.compareChain([costA - costB, Double(a.order - b.order)])
                }
            }
    }

    public static func rankDrivableEntrances(_ lot: ParkingLot, destination: Coordinate?) -> [RankedEntrance] {
        let routes = lot.routes.flatMap(normalize)
        return rankEntrances(lot, routes: routes, walkingLegs: buildWalkingLegs(lot, destination: destination, routes: routes))
    }

    public static func summarize(_ lot: ParkingLot, destination: Coordinate?) -> RouteSummary {
        let routes = lot.routes.flatMap(normalize)
        let walkingLegs = buildWalkingLegs(lot, destination: destination, routes: routes)
        // 只要有一条真实步行路线，就只在路线里挑：直线一定偏短，混着比会选错口。
        let routeWalkingLegs = walkingLegs.filter { $0.source == .route }
        let walking = pickMin(routeWalkingLegs.isEmpty ? walkingLegs : routeWalkingLegs) { $0.meters }

        let ranked = rankEntrances(lot, routes: routes, walkingLegs: walkingLegs)
        let recommended = ranked.count > 1 && ranked[0].cost != nil ? ranked[0] : nil

        let drivingLegs = routes?.driving ?? []
        let allDrivingTimed = !drivingLegs.isEmpty && drivingLegs.allSatisfy { $0.seconds != nil }
        let driving = ranked.first?.drive
            ?? pickMin(drivingLegs) { allDrivingTimed ? ($0.seconds ?? 0) : $0.meters }

        return RouteSummary(
            walking: walking,
            walkingLegs: walkingLegs,
            driving: driving,
            drivingLegs: drivingLegs,
            rankedEntrances: ranked,
            recommendedEntrance: recommended
        )
    }

    public static func minutes(fromSeconds seconds: Double) -> Double {
        max(1, (seconds / 60).rounded(.up))
    }

    public static func drivingText(_ leg: RouteLeg?) -> String {
        guard let leg else { return "" }
        var parts = ["驾车 \(Geo.formatDistance(leg.meters))"]
        if let seconds = leg.seconds { parts.append("\(JS.string(minutes(fromSeconds: seconds)))分钟") }
        return parts.joined(separator: " · ")
    }

    public static func walkingLegText(_ leg: WalkingLeg?) -> String {
        guard let leg else { return "" }
        return leg.source == .route
            ? "步行 \(Geo.formatDistance(leg.meters))"
            : "直线 \(Geo.formatDistance(leg.meters))"
    }
}
