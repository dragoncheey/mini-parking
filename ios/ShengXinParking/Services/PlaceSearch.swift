import MapKit
import Observation
import ParkingCore

/// 选中的地点（GCJ-02）。
struct PickedPlace: Hashable {
    var name: String
    var address: String
    var coordinate: Coordinate
}

extension Coordinate {
    var clCoordinate: CLLocationCoordinate2D { CLLocationCoordinate2D(latitude: latitude, longitude: longitude) }

    init(_ coordinate: CLLocationCoordinate2D) {
        self.init(latitude: coordinate.latitude, longitude: coordinate.longitude)
    }
}

extension MKMapItem {
    /// 国内 MapKit 的搜索结果是 GCJ-02，和地图底图一致。
    var coordinateValue: Coordinate {
        if #available(iOS 26.0, *) {
            return Coordinate(location.coordinate)
        }
        return Coordinate(placemark.coordinate)
    }

    var addressText: String {
        if #available(iOS 26.0, *) {
            return address?.shortAddress ?? address?.fullAddress ?? ""
        }
        return placemark.title ?? ""
    }

    var place: PickedPlace {
        PickedPlace(name: name ?? addressText, address: addressText, coordinate: coordinateValue)
    }
}

/// 地点搜索：输入时给联想，选中后解析出坐标。
@MainActor
@Observable
final class PlaceSearch: NSObject, MKLocalSearchCompleterDelegate {
    var query = "" {
        didSet { updateQuery() }
    }
    private(set) var completions: [MKLocalSearchCompletion] = []
    private(set) var isSearching = false

    @ObservationIgnored private let completer = MKLocalSearchCompleter()

    override init() {
        super.init()
        completer.delegate = self
        completer.resultTypes = [.pointOfInterest, .address]
    }

    /// 联想结果优先目的地附近。
    func setRegion(center: Coordinate) {
        completer.region = MKCoordinateRegion(center: center.clCoordinate, latitudinalMeters: 30_000, longitudinalMeters: 30_000)
    }

    private func updateQuery() {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty {
            completions = []
            completer.cancel()
        } else {
            completer.queryFragment = trimmed
        }
    }

    func resolve(_ completion: MKLocalSearchCompletion) async -> PickedPlace? {
        isSearching = true
        defer { isSearching = false }
        let response = try? await MKLocalSearch(request: MKLocalSearch.Request(completion: completion)).start()
        guard let item = response?.mapItems.first else { return nil }
        var place = item.place
        if place.name.isEmpty { place.name = completion.title }
        if place.address.isEmpty { place.address = completion.subtitle }
        return place
    }

    nonisolated func completerDidUpdateResults(_ completer: MKLocalSearchCompleter) {
        let results = completer.results
        MainActor.assumeIsolated { completions = Array(results.prefix(12)) }
    }

    nonisolated func completer(_ completer: MKLocalSearchCompleter, didFailWithError error: Error) {
        MainActor.assumeIsolated { completions = [] }
    }

    /// 地图上点选/拖动选点后，反查地名和地址。
    static func reverseGeocode(_ coordinate: Coordinate) async -> (name: String, address: String)? {
        if #available(iOS 26.0, *) {
            let location = CLLocation(latitude: coordinate.latitude, longitude: coordinate.longitude)
            guard let request = MKReverseGeocodingRequest(location: location),
                  let item = try? await request.mapItems.first else { return nil }
            return (item.name ?? item.addressText, item.addressText)
        }
        // 旧系统用 CoreLocation 的反向地理编码，它按 WGS-84 理解坐标。
        let wgs = ChinaCoordinate.gcj02ToWgs84(coordinate)
        let placemark = try? await CLGeocoder().reverseGeocodeLocation(CLLocation(latitude: wgs.latitude, longitude: wgs.longitude)).first
        guard let placemark else { return nil }
        let address = [placemark.locality, placemark.subLocality, placemark.thoroughfare, placemark.subThoroughfare]
            .compactMap { $0 }
            .joined()
        return (placemark.name ?? address, address)
    }
}
