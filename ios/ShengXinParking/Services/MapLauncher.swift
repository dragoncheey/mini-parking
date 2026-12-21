import MapKit
import ParkingCore
import UIKit

/// 交给手机上的地图 App 导航。坐标都是 GCJ-02：Apple 地图国内版、高德、腾讯直接用；百度要声明 coord_type=gcj02。
enum MapApp: String, CaseIterable, Identifiable {
    case apple
    case amap
    case baidu
    case tencent

    var id: String { rawValue }

    var name: String {
        switch self {
        case .apple: return "Apple 地图"
        case .amap: return "高德地图"
        case .baidu: return "百度地图"
        case .tencent: return "腾讯地图"
        }
    }

    private var scheme: String? {
        switch self {
        case .apple: return nil
        case .amap: return "iosamap://"
        case .baidu: return "baidumap://"
        case .tencent: return "qqmap://"
        }
    }

    var isInstalled: Bool {
        guard let scheme, let url = URL(string: scheme) else { return true }
        return UIApplication.shared.canOpenURL(url)
    }

    static var installed: [MapApp] { allCases.filter(\.isInstalled) }

    private func url(for target: NavigationTarget) -> URL? {
        let latitude = JS.string(target.coordinate.latitude)
        let longitude = JS.string(target.coordinate.longitude)
        var components: URLComponents
        switch self {
        case .apple:
            return nil
        case .amap:
            components = URLComponents(string: "iosamap://path")!
            components.queryItems = [
                URLQueryItem(name: "sourceApplication", value: "省心停车"),
                URLQueryItem(name: "dlat", value: latitude),
                URLQueryItem(name: "dlon", value: longitude),
                URLQueryItem(name: "dname", value: target.name),
                URLQueryItem(name: "dev", value: "0"),
                URLQueryItem(name: "t", value: "0")
            ]
        case .baidu:
            components = URLComponents(string: "baidumap://map/direction")!
            components.queryItems = [
                URLQueryItem(name: "destination", value: "latlng:\(latitude),\(longitude)|name:\(target.name)"),
                URLQueryItem(name: "coord_type", value: "gcj02"),
                URLQueryItem(name: "mode", value: "driving"),
                URLQueryItem(name: "src", value: "ios.kuaidianfanfan.parking")
            ]
        case .tencent:
            components = URLComponents(string: "qqmap://map/routeplan")!
            components.queryItems = [
                URLQueryItem(name: "type", value: "drive"),
                URLQueryItem(name: "to", value: target.name),
                URLQueryItem(name: "tocoord", value: "\(latitude),\(longitude)"),
                URLQueryItem(name: "referer", value: "shengxinparking")
            ]
        }
        return components.url
    }

    @MainActor
    func open(_ target: NavigationTarget) {
        if self == .apple {
            let coordinate = CLLocationCoordinate2D(latitude: target.coordinate.latitude, longitude: target.coordinate.longitude)
            let item: MKMapItem
            if #available(iOS 26.0, *) {
                item = MKMapItem(location: CLLocation(latitude: coordinate.latitude, longitude: coordinate.longitude), address: nil)
            } else {
                item = MKMapItem(placemark: MKPlacemark(coordinate: coordinate))
            }
            item.name = target.name
            item.openInMaps(launchOptions: [MKLaunchOptionsDirectionsModeKey: MKLaunchOptionsDirectionsModeDriving])
            return
        }
        if let url = url(for: target) {
            UIApplication.shared.open(url)
        }
    }
}
