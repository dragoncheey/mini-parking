import Foundation

/// 经纬度。App 内统一使用 GCJ-02（与小程序、腾讯位置服务、国内 MapKit 底图一致）。
public struct Coordinate: Codable, Hashable, Sendable {
    public var latitude: Double
    public var longitude: Double

    public init(latitude: Double, longitude: Double) {
        self.latitude = latitude
        self.longitude = longitude
    }

    public var isValid: Bool { latitude.isFinite && longitude.isFinite }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        guard let latitude = container.lenientDouble(.latitude),
              let longitude = container.lenientDouble(.longitude) else {
            throw DecodingError.dataCorrupted(.init(codingPath: decoder.codingPath, debugDescription: "invalid coordinate"))
        }
        self.latitude = latitude
        self.longitude = longitude
    }

    enum CodingKeys: String, CodingKey { case latitude, longitude }
}

/// 纯几何计算（utils/geo.js）。这里只有「直线距离」，仅用于搜索范围和路线数据缺失时的兜底；
/// 展示和排序优先用 Routes 里的步行/驾车路线距离。
public enum Geo {
    static let earthRadiusMeters = 6_371_000.0

    private static func radians(_ degrees: Double) -> Double { degrees * .pi / 180 }

    public static func distanceMeters(_ origin: Coordinate?, _ target: Coordinate?) -> Double? {
        guard let origin, let target, origin.isValid, target.isValid else { return nil }
        let lat1 = radians(origin.latitude)
        let lat2 = radians(target.latitude)
        let deltaLat = radians(target.latitude - origin.latitude)
        let deltaLng = radians(target.longitude - origin.longitude)
        let a = sin(deltaLat / 2) * sin(deltaLat / 2)
            + cos(lat1) * cos(lat2) * sin(deltaLng / 2) * sin(deltaLng / 2)
        let c = 2 * atan2(sqrt(a), sqrt(1 - a))
        return JS.round(earthRadiusMeters * c)
    }

    public static func formatDistance(_ meters: Double?) -> String {
        guard let meters, meters.isFinite else { return "距离待定位" }
        if meters >= 1000 {
            return "\(JS.toFixed(meters / 1000, 1)) km"
        }
        return "\(JS.string(max(1, JS.round(meters)))) m"
    }
}

/// WGS-84（GPS / CoreLocation）与 GCJ-02（国内地图）互转。
/// CLLocationManager 给的是 WGS-84，停车场数据、MapKit 国内底图、腾讯路线服务都是 GCJ-02。
public enum ChinaCoordinate {
    private static let a = 6_378_245.0
    private static let ee = 0.006_693_421_622_965_943_23

    public static func isOutOfChina(_ coordinate: Coordinate) -> Bool {
        coordinate.longitude < 72.004 || coordinate.longitude > 137.8347
            || coordinate.latitude < 0.8293 || coordinate.latitude > 55.8271
    }

    public static func wgs84ToGcj02(_ coordinate: Coordinate) -> Coordinate {
        guard coordinate.isValid, !isOutOfChina(coordinate) else { return coordinate }
        let delta = offset(coordinate)
        return Coordinate(latitude: coordinate.latitude + delta.latitude, longitude: coordinate.longitude + delta.longitude)
    }

    /// 反算（迭代逼近，误差远小于 1 米）。用于把地图上的点交给只认 WGS-84 的系统接口（如反向地理编码）。
    public static func gcj02ToWgs84(_ coordinate: Coordinate) -> Coordinate {
        guard coordinate.isValid, !isOutOfChina(coordinate) else { return coordinate }
        var guess = coordinate
        for _ in 0..<4 {
            let shifted = wgs84ToGcj02(guess)
            guess = Coordinate(
                latitude: guess.latitude - (shifted.latitude - coordinate.latitude),
                longitude: guess.longitude - (shifted.longitude - coordinate.longitude)
            )
        }
        return guess
    }

    private static func offset(_ coordinate: Coordinate) -> Coordinate {
        let x = coordinate.longitude - 105
        let y = coordinate.latitude - 35
        var dLat = transformLatitude(x, y)
        var dLng = transformLongitude(x, y)
        let radLat = coordinate.latitude / 180 * .pi
        var magic = sin(radLat)
        magic = 1 - ee * magic * magic
        let sqrtMagic = sqrt(magic)
        dLat = (dLat * 180) / ((a * (1 - ee)) / (magic * sqrtMagic) * .pi)
        dLng = (dLng * 180) / (a / sqrtMagic * cos(radLat) * .pi)
        return Coordinate(latitude: dLat, longitude: dLng)
    }

    private static func transformLatitude(_ x: Double, _ y: Double) -> Double {
        var result = -100 + 2 * x + 3 * y + 0.2 * y * y + 0.1 * x * y + 0.2 * sqrt(abs(x))
        result += (20 * sin(6 * x * .pi) + 20 * sin(2 * x * .pi)) * 2 / 3
        result += (20 * sin(y * .pi) + 40 * sin(y / 3 * .pi)) * 2 / 3
        result += (160 * sin(y / 12 * .pi) + 320 * sin(y * .pi / 30)) * 2 / 3
        return result
    }

    private static func transformLongitude(_ x: Double, _ y: Double) -> Double {
        var result = 300 + x + 2 * y + 0.1 * x * x + 0.1 * x * y + 0.1 * sqrt(abs(x))
        result += (20 * sin(6 * x * .pi) + 20 * sin(2 * x * .pi)) * 2 / 3
        result += (20 * sin(x * .pi) + 40 * sin(x / 3 * .pi)) * 2 / 3
        result += (150 * sin(x / 12 * .pi) + 300 * sin(x / 30 * .pi)) * 2 / 3
        return result
    }
}
