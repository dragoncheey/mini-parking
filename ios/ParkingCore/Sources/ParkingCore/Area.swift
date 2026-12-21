import Foundation

/// 停车场范围（多边形，utils/area.js）。至少 3 个点，首尾不重复；空数组表示没圈范围。
public enum Area {
    public static let minPoints = 3
    public static let maxPoints = 30
    /// 顶点离停车场位置（中心点）的最大距离，与出入口一致。
    public static let maxDistanceMeters = 1000.0
    /// 聚焦到某个停车场时，范围太小就补一个最小视野。
    public static let minFocusSpanMeters = 160.0
    static let metersPerDegreeLatitude = 111_320.0

    static func toPoint(_ raw: Coordinate) -> Coordinate? {
        guard let latitude = Entrances.coordinateValue(raw.latitude, min: -90, max: 90),
              let longitude = Entrances.coordinateValue(raw.longitude, min: -180, max: 180) else { return nil }
        return Coordinate(
            latitude: JS.round(latitude * 1e6) / 1e6,
            longitude: JS.round(longitude * 1e6) / 1e6
        )
    }

    /// 丢掉无效点、相邻重复点和首尾重复的闭合点。不足 3 个点返回 []。
    public static func normalize(_ area: [Coordinate]) -> [Coordinate] {
        var points: [Coordinate] = []
        for raw in area {
            guard let point = toPoint(raw) else { continue }
            if let last = points.last, last == point { continue }
            points.append(point)
        }
        if points.count > 1, points.first == points.last {
            points.removeLast()
        }
        return points.count >= minPoints ? Array(points.prefix(maxPoints)) : []
    }

    private struct Planar { var x: Double; var y: Double }

    /// 以第一个点为原点投影成平面米坐标（停车场范围很小，等距投影足够准）。
    private static func project(_ points: [Coordinate]) -> [Planar] {
        guard let origin = points.first else { return [] }
        let metersPerDegreeLongitude = metersPerDegreeLatitude * cos(origin.latitude * .pi / 180)
        return points.map {
            Planar(
                x: ($0.longitude - origin.longitude) * metersPerDegreeLongitude,
                y: ($0.latitude - origin.latitude) * metersPerDegreeLatitude
            )
        }
    }

    public static func squareMeters(_ area: [Coordinate]) -> Double {
        let points = project(normalize(area))
        if points.count < minPoints { return 0 }
        var sum = 0.0
        for (index, point) in points.enumerated() {
            let next = points[(index + 1) % points.count]
            sum += point.x * next.y - next.x * point.y
        }
        return abs(sum) / 2
    }

    private static func cross(_ o: Planar, _ a: Planar, _ b: Planar) -> Double {
        (a.x - o.x) * (b.y - o.y) - (a.y - o.y) * (b.x - o.x)
    }

    private static func segmentsCross(_ p1: Planar, _ p2: Planar, _ p3: Planar, _ p4: Planar) -> Bool {
        let d1 = cross(p3, p4, p1)
        let d2 = cross(p3, p4, p2)
        let d3 = cross(p1, p2, p3)
        let d4 = cross(p1, p2, p4)
        return ((d1 > 0 && d2 < 0) || (d1 < 0 && d2 > 0)) && ((d3 > 0 && d4 < 0) || (d3 < 0 && d4 > 0))
    }

    /// 边是否交叉（点的顺序不对时会画成「8」字形）。
    public static func isSelfIntersecting(_ area: [Coordinate]) -> Bool {
        let points = project(area.compactMap(toPoint))
        let count = points.count
        if count < 4 { return false }
        for i in 0..<count {
            for j in (i + 1)..<count {
                let adjacent = j == i + 1 || (i == 0 && j == count - 1)
                if !adjacent && segmentsCross(points[i], points[(i + 1) % count], points[j], points[(j + 1) % count]) {
                    return true
                }
            }
        }
        return false
    }

    public static func farPoints(from center: Coordinate?, _ area: [Coordinate]) -> [(index: Int, distanceMeters: Double)] {
        normalize(area).enumerated().compactMap { index, point in
            guard let distance = Geo.distanceMeters(center, point), distance > maxDistanceMeters else { return nil }
            return (index, distance)
        }
    }

    /// 校验范围；没问题返回 nil。center 是停车场位置。
    public static func validate(center: Coordinate?, _ area: [Coordinate]) -> String? {
        let raw = area.compactMap(toPoint)
        if raw.isEmpty { return nil }
        let points = normalize(raw)
        if points.count < minPoints { return "停车场范围至少需要 \(minPoints) 个点" }
        if raw.count > maxPoints { return "停车场范围最多 \(maxPoints) 个点" }
        if isSelfIntersecting(points) { return "停车场范围的边有交叉，请按顺序沿边界点" }
        if let center, center.isValid, !farPoints(from: center, points).isEmpty {
            return "停车场范围离停车场位置超过 \(JS.string(maxDistanceMeters / 1000)) 公里，请检查"
        }
        return nil
    }

    public static func formatSize(_ squareMeters: Double) -> String {
        let value = squareMeters.isFinite ? squareMeters : 0
        if value >= 10000 { return "约 \(JS.toFixed(value / 10000, 1)) 万平方米" }
        return "约 \(JS.string(max(1, JS.round(value / 10) * 10))) 平方米"
    }

    /// 聚焦某个停车场时要放进视野的点：中心点 + 范围顶点 + 出入口。范围太小时在中心点周围补一圈。
    public static func focusPoints(location: Coordinate?, area: [Coordinate], entrances: [Coordinate]) -> [Coordinate] {
        var points: [Coordinate] = []
        if let location, location.isValid { points.append(location) }
        points.append(contentsOf: normalize(area))
        points.append(contentsOf: entrances.filter(\.isValid))
        guard !points.isEmpty else { return [] }

        let latitudes = points.map(\.latitude)
        let longitudes = points.map(\.longitude)
        let centerLatitude = (latitudes.min()! + latitudes.max()!) / 2
        let centerLongitude = (longitudes.min()! + longitudes.max()!) / 2
        let span = Geo.distanceMeters(
            Coordinate(latitude: latitudes.min()!, longitude: longitudes.min()!),
            Coordinate(latitude: latitudes.max()!, longitude: longitudes.max()!)
        ) ?? 0

        if span < minFocusSpanMeters {
            let half = minFocusSpanMeters / 2
            let latitudeDelta = half / metersPerDegreeLatitude
            let longitudeDelta = half / (metersPerDegreeLatitude * cos(centerLatitude * .pi / 180))
            points.append(Coordinate(latitude: centerLatitude + latitudeDelta, longitude: centerLongitude + longitudeDelta))
            points.append(Coordinate(latitude: centerLatitude - latitudeDelta, longitude: centerLongitude - longitudeDelta))
        }
        return points
    }
}
