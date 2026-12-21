import Foundation

/// 导航目标：停车场中心点，或某个能进车的出入口。
public struct NavigationTarget: Hashable, Sendable {
    public var title: String
    /// 交给地图 App 的目的地名称，例如「星河广场停车场 · 北门入口」。
    public var name: String
    public var address: String
    public var coordinate: Coordinate
    public var recommended: Bool
}

/// 导航和复制位置（utils/location.js 的纯逻辑部分）。
public enum Navigation {
    static let maxCopiedEntrances = 5

    /// 有能进车的出入口时，每个口一项；否则导航到停车场中心点。
    /// 有距离数据时按「开到口 + 走到目的地」排序，第一个标为推荐。
    public static func targets(for lot: ParkingLot, destination: Coordinate?) -> [NavigationTarget] {
        let ranked = Routes.rankDrivableEntrances(lot, destination: destination)
        let showRecommended = ranked.count > 1 && ranked[0].cost != nil
        if !ranked.isEmpty {
            return ranked.enumerated().map { position, entrance in
                let recommended = showRecommended && position == 0
                return NavigationTarget(
                    title: "导航到\(entrance.label)\(recommended ? "（推荐）" : "")",
                    name: "\(lot.name) · \(entrance.label)",
                    address: [entrance.entrance.note, lot.address].filter { !$0.isEmpty }.joined(separator: " · "),
                    coordinate: entrance.entrance.coordinate,
                    recommended: recommended
                )
            }
        }
        guard let location = lot.location, location.isValid else { return [] }
        return [NavigationTarget(title: "导航到停车场", name: lot.name, address: lot.address, coordinate: location, recommended: false)]
    }

    /// 导航到某个出入口（index 是它在 lot.entrances 里的位置）。
    public static func target(for lot: ParkingLot, entranceIndex: Int) -> NavigationTarget? {
        let entrances = Entrances.normalize(lot.entrances)
        guard entrances.indices.contains(entranceIndex) else {
            return targets(for: lot, destination: nil).first
        }
        let entrance = entrances[entranceIndex]
        let label = Entrances.label(entrance, index: entranceIndex)
        return NavigationTarget(
            title: "导航到\(label)",
            name: "\(lot.name) · \(label)",
            address: [entrance.note, lot.address].filter { !$0.isEmpty }.joined(separator: " · "),
            coordinate: entrance.coordinate,
            recommended: false
        )
    }

    /// 复制给别人的位置文字：名称、地址、坐标，以及最多 5 个能进车的口。
    public static func copiedText(for lot: ParkingLot) -> String {
        let entranceLines = Entrances.drivable(lot.entrances)
            .prefix(maxCopiedEntrances)
            .map { "\($0.label)：\(JS.string($0.entrance.latitude)),\(JS.string($0.entrance.longitude))" }
        let location = lot.location.map { "\(JS.string($0.latitude)),\(JS.string($0.longitude))" } ?? ""
        return ([lot.name, lot.address, "\(entranceLines.isEmpty ? "" : "停车场")坐标：\(location)"] + entranceLines)
            .filter { !$0.isEmpty }
            .joined(separator: "\n")
    }
}
