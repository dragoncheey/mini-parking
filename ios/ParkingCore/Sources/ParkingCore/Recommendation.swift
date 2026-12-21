import Foundation

public enum ParkingScope: String, CaseIterable, Hashable, Sendable {
    case all
    case offstreet
    case street

    public var label: String {
        switch self {
        case .all: return "全部类型"
        case .offstreet: return "停车场/车库"
        case .street: return "路边停车"
        }
    }
}

public enum SortMode: String, CaseIterable, Hashable, Sendable {
    case comprehensive
    case price
    case distance

    public var label: String {
        switch self {
        case .comprehensive: return "综合推荐"
        case .price: return "价格最低"
        case .distance: return "离得最近"
        }
    }
}

/// 推荐结果里的一项：停车场 + 按当前时长、车型、目的地算出来的费用和距离。
public struct Recommendation: Identifiable, Hashable, Sendable {
    public var lot: ParkingLot
    public var id: String { lot.id }

    public var fee: Double?
    public var priceKnown: Bool
    public var feeText: String
    public var durationText: String
    public var distanceMeters: Double?
    public var distanceText: String
    public var distanceSource: DistanceSource
    public var walkingMinutes: Double
    public var walkSummaryText: String
    public var drivingMeters: Double?
    public var drivingMinutes: Double?
    public var drivingText: String
    public var recommendedEntranceIndex: Int?
    public var recommendedEntranceLabel: String
    public var routeHintText: String
    public var pricingText: String
    public var radiusDistanceMeters: Double?
    public var score: Double
    public var tags: [String]
    public var rank: Int
    public var isBest: Bool
    public var reason: String

    /// 路内/路外（新数据由上报人选择；老数据按名称关键词推测）。
    public var parkingType: ParkingScope? { Recommendations.detectParkingType(lot) }
    public var parkingTypeText: String { parkingType == .street ? "路内" : "路外" }
    public var priceBubbleText: String {
        guard priceKnown, let fee else { return "价格?" }
        return fee == 0 ? "免费" : "¥\(JS.string(fee))"
    }
}

/// 推荐排序（utils/recommendation.js）。
public enum Recommendations {
    public static let pageSize = 10
    /// 新停车场的初始可信度，与 server/db.js computeCredibility(0, 0) 保持一致。
    public static let initialConfidence = 60.0
    static let unknownPriceScoreOffset = 100_000.0
    public static let unknownPriceText = "价格待补充"
    public static let reportedTagText = "有车主反馈"
    public static let reviewTagText = "建议复核"
    static let reportPenaltyPerReport = 2.0
    static let maxPenalizedReports = 3.0

    public static let warningTags: Set<String> = [reviewTagText, unknownPriceText, reportedTagText]

    static func daysSince(_ dateText: String, now: Date) -> Double {
        guard let date = JS.parseDate(dateText) else { return 999 }
        return max(0, ((now.timeIntervalSince1970 * 1000 - date.timeIntervalSince1970 * 1000) / 86_400_000).rounded(.down))
    }

    static func freshnessPenalty(_ updatedAt: String, now: Date) -> Double {
        let days = daysSince(updatedAt, now: now)
        if days <= 14 { return 0 }
        if days <= 45 { return 2 }
        return 6
    }

    static func confidencePenalty(_ confidence: Double) -> Double {
        let value = confidence.isFinite ? confidence : 50
        return max(0, (85 - value) / 8)
    }

    public static func estimateWalkingMinutes(_ distanceMeters: Double?, extraMinutes: Double) -> Double {
        let distance = distanceMeters.flatMap { $0.isFinite ? $0 : nil } ?? 0
        let penalty = extraMinutes.isFinite ? extraMinutes : 0
        return max(1, (distance / 80 + penalty).rounded(.up))
    }

    static func estimateRouteWalkingMinutes(_ seconds: Double, extraMinutes: Double) -> Double {
        let penalty = extraMinutes.isFinite ? extraMinutes : 0
        return max(1, (seconds / 60 + penalty).rounded(.up))
    }

    static func walkSummaryText(_ distanceMeters: Double?, _ source: DistanceSource, _ walkingMinutes: Double) -> String {
        guard let distanceMeters, distanceMeters.isFinite else { return "距离待定位" }
        let distanceText = Geo.formatDistance(distanceMeters)
        let minutes = JS.string(walkingMinutes)
        return source == .route
            ? "步行 \(distanceText) · 约\(minutes)分钟"
            : "直线 \(distanceText) · 步行约\(minutes)分钟"
    }

    static func isWithinSearchRadius(_ distanceMeters: Double?, _ radiusMeters: Double) -> Bool {
        if !radiusMeters.isFinite || radiusMeters <= 0 { return true }
        guard let distanceMeters, distanceMeters.isFinite else { return false }
        return distanceMeters <= radiusMeters
    }

    /// 搜索范围判断用：中心点或任一出入口到目的地的直线距离（与服务端 nearby_parking_lots 一致）。
    static func nearestStraightDistance(_ destination: Coordinate?, _ lot: ParkingLot) -> Double? {
        Entrances.accessPoints(location: lot.location, entrances: lot.entrances).reduce(nil) { best, point in
            guard let distance = Geo.distanceMeters(destination, point) else { return best }
            guard let best else { return distance }
            return distance < best ? distance : best
        }
    }

    static func collectTags(_ item: Recommendation, cheapestFee: Double) -> [String] {
        var tags: [String] = []
        if !item.priceKnown {
            tags.append(unknownPriceText)
        } else if item.fee == 0 {
            tags.append("当前时长免费")
        } else if item.fee == cheapestFee {
            tags.append("费用最低")
        }
        if item.walkingMinutes <= 5 { tags.append("步行近") }
        if item.lot.openReports > 0 { tags.append(reportedTagText) }
        // 只有可信度跌破初始值（有人踩过）才提示复核
        if item.lot.confidence.isFinite && item.lot.confidence < initialConfidence { tags.append(reviewTagText) }
        return tags
    }

    static func buildReason(_ item: Recommendation, cheapestFee: Double) -> String {
        var parts: [String] = []
        if !item.priceKnown {
            parts.append("收费规则待补充")
        } else if item.fee == 0 {
            parts.append("\(item.durationText)内预计免费")
        } else {
            parts.append("\(item.durationText)预计\(item.feeText)")
        }
        parts.append("步行约\(JS.string(item.walkingMinutes))分钟")
        if item.priceKnown, let fee = item.fee, fee > cheapestFee {
            parts.append("但距离或可信度更均衡")
        }
        return parts.joined(separator: "，")
    }

    /// 综合推荐：费用 + 步行时间 × 0.8 + 可信度/新鲜度/反馈惩罚，分数越低越靠前。
    public static func recommend(
        lots: [ParkingLot],
        durationMinutes: Double,
        destination: Coordinate?,
        searchRadiusMeters: Double = 0,
        vehicleType: String? = nil,
        walkMinuteValue: Double = 0.8,
        now: Date = Date()
    ) -> [Recommendation] {
        let duration = max(1, durationMinutes.isFinite && durationMinutes != 0 ? durationMinutes : 60)
        let vehicle = vehicleType.flatMap { $0.isEmpty ? nil : $0 }

        let priced = lots.map { lot -> Recommendation in
            let straightDistance = nearestStraightDistance(destination, lot)
            let radiusDistance = straightDistance ?? lot.distanceHintMeters
            // 展示、排序用路线距离：目的地 ↔ 出入口的步行路线；路线缺失时才退回直线，并标明「直线」。
            let summary = Routes.summarize(lot, destination: destination)
            let walking = summary.walking
            let distanceMeters = walking?.meters ?? lot.distanceHintMeters
            let distanceSource = walking?.source ?? .straight
            let penalty = lot.access.walkingPenaltyMinutes
            let walkingMinutes = walking?.source == .route
                ? estimateRouteWalkingMinutes(walking!.seconds, extraMinutes: penalty)
                : estimateWalkingMinutes(distanceMeters, extraMinutes: penalty)
            let driving = summary.driving
            let recommendedEntrance = summary.recommendedEntrance
            let priceKnown = Pricing.isPricingKnown(lot.pricing, vehicleType: vehicle)
            let fee: Double? = priceKnown
                ? Pricing.fee(durationMinutes: duration, pricing: lot.pricing, vehicleType: vehicle)
                : nil
            let score = (fee ?? unknownPriceScoreOffset)
                + walkingMinutes * walkMinuteValue
                + confidencePenalty(lot.confidence)
                + freshnessPenalty(lot.updatedAt, now: now)
                + min(Double(lot.openReports), maxPenalizedReports) * reportPenaltyPerReport
            let drivingText = Routes.drivingText(driving)

            return Recommendation(
                lot: lot,
                fee: fee,
                priceKnown: priceKnown,
                feeText: priceKnown ? Pricing.formatMoney(fee) : unknownPriceText,
                durationText: Pricing.formatDuration(duration),
                distanceMeters: distanceMeters,
                distanceText: Geo.formatDistance(distanceMeters),
                distanceSource: distanceSource,
                walkingMinutes: walkingMinutes,
                walkSummaryText: walkSummaryText(distanceMeters, distanceSource, walkingMinutes),
                drivingMeters: driving?.meters,
                drivingMinutes: driving?.seconds.map(Routes.minutes(fromSeconds:)),
                drivingText: drivingText,
                recommendedEntranceIndex: recommendedEntrance?.index,
                recommendedEntranceLabel: recommendedEntrance?.label ?? "",
                routeHintText: [drivingText, recommendedEntrance.map { "建议从\($0.label)进" } ?? ""]
                    .filter { !$0.isEmpty }
                    .joined(separator: " · "),
                pricingText: Pricing.describe(lot.pricing, vehicleType: vehicle),
                radiusDistanceMeters: radiusDistance,
                score: JS.round(score * 10) / 10,
                tags: [],
                rank: 0,
                isBest: false,
                reason: ""
            )
        }
        .filter { isWithinSearchRadius($0.radiusDistanceMeters, searchRadiusMeters) }

        let cheapestFee = priced.reduce(Double.infinity) { current, item in
            item.priceKnown ? min(current, item.fee ?? .infinity) : current
        }

        return priced
            .map { item -> Recommendation in
                var next = item
                next.tags = collectTags(item, cheapestFee: cheapestFee)
                return next
            }
            .jsSorted { a, b in
                JS.compareChain([
                    a.score - b.score,
                    (a.fee ?? .infinity) - (b.fee ?? .infinity),
                    a.walkingMinutes - b.walkingMinutes
                ])
            }
            .enumerated()
            .map { index, item -> Recommendation in
                var next = item
                next.rank = index + 1
                next.isBest = index == 0
                next.reason = buildReason(item, cheapestFee: cheapestFee)
                return next
            }
    }

    public static func sort(_ recommendations: [Recommendation], mode: SortMode) -> [Recommendation] {
        recommendations
            .jsSorted { a, b in
                let aFee = a.fee ?? .infinity
                let bFee = b.fee ?? .infinity
                let aDistance = a.distanceMeters ?? .infinity
                let bDistance = b.distanceMeters ?? .infinity
                switch mode {
                case .price:
                    return JS.compareChain([aFee - bFee, aDistance - bDistance, a.score - b.score])
                case .distance:
                    return JS.compareChain([aDistance - bDistance, aFee - bFee, a.score - b.score])
                case .comprehensive:
                    return JS.compareChain([a.score - b.score, aFee - bFee, aDistance - bDistance])
                }
            }
            .enumerated()
            .map { index, item in
                var next = item
                next.rank = index + 1
                next.isBest = index == 0
                return next
            }
    }

    public static func summary(_ recommendations: [Recommendation]) -> String {
        guard let best = recommendations.first else {
            return "目的地 3 公里内还没有匹配的停车场，可以换个目的地、清空搜索词，或先录入停车场。"
        }
        let priced = recommendations.filter(\.priceKnown)
        guard var cheapest = priced.first else {
            return "附近停车场的收费规则都还没补充，\(best.lot.name) 距离最合适。"
        }
        for item in priced where (item.fee ?? .infinity) < (cheapest.fee ?? .infinity) {
            cheapest = item
        }
        if best.id == cheapest.id {
            return "综合推荐 \(best.lot.name)：\(best.reason)。"
        }
        return "费用最低是 \(cheapest.lot.name)（\(cheapest.feeText)），但综合距离和可信度，更推荐 \(best.lot.name)。"
    }

    /// 新数据由上报人选择类型；老数据没有这个字段时才按名称关键词推测。推测不出返回 nil。
    public static func detectParkingType(_ lot: ParkingLot) -> ParkingScope? {
        if lot.parkingType == "street" { return .street }
        if lot.parkingType == "offstreet" { return .offstreet }
        let text = [lot.name, lot.address, lot.access.tags.joined(separator: " "), lot.access.entrance]
            .filter { !$0.isEmpty }
            .joined(separator: " ")
            .lowercased()
        if ["路侧", "路内", "路边", "公共停车点"].contains(where: text.contains) { return .street }
        if ["室内", "地下", "停车楼", "停车场"].contains(where: text.contains) { return .offstreet }
        return nil
    }

    public static func filter(_ lots: [ParkingLot], scope: ParkingScope) -> [ParkingLot] {
        scope == .all ? lots : lots.filter { detectParkingType($0) == scope }
    }
}
