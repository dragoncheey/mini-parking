import MapKit
import Observation
import ParkingCore
import SwiftUI

/// 首页：目的地 + 停车时长 → 推荐附近停车场（pages/index/index.js）。
@MainActor
@Observable
final class HomeModel {
    private let app: AppModel

    private(set) var lots: [ParkingLot] = []
    private(set) var recommendations: [Recommendation] = []
    var sortMode: SortMode = .comprehensive {
        didSet { if oldValue != sortMode { applySort() } }
    }
    var scope: ParkingScope = .all {
        didSet { if oldValue != scope { rebuild() } }
    }
    private(set) var selectedLotId: String?
    private(set) var loading = false
    private(set) var locating = false
    private(set) var loadFailed = false
    private(set) var locationFailed = false
    private(set) var searchRadiusMeters = AppConfig.searchRadiusMeters
    var mapTall = false
    var cameraPosition: MapCameraPosition = .automatic

    private var bootstrapped = false
    private var manualDestinationAt: Date?
    private var lastVehicleType: String?

    init(app: AppModel) {
        self.app = app
    }

    var destination: Destination? { app.destination }
    var hasDestination: Bool { app.destination != nil }
    var radiusWidened: Bool { searchRadiusMeters > AppConfig.searchRadiusMeters }
    var radiusText: String { "\(Int((searchRadiusMeters / 1000).rounded())) 公里" }
    var durationText: String { Pricing.formatDuration(app.durationMinutes) }
    var vehicleType: String? { app.currentVehicle?.vehicleType.rawValue }

    var cheapestFeeText: String? {
        recommendations
            .filter(\.priceKnown)
            .min { ($0.fee ?? .infinity) < ($1.fee ?? .infinity) }?
            .feeText
    }

    var mapLots: [Recommendation] { Array(recommendations.prefix(AppConfig.maxMapLots)) }
    var selectedLot: Recommendation? { recommendations.first { $0.id == selectedLotId } }

    var emptyTitle: String {
        if locating { return "正在定位" }
        if !hasDestination { return locationFailed ? "没拿到你的位置" : "先选一个目的地" }
        if loadFailed { return "加载失败" }
        return "附近还没有停车场数据"
    }

    var emptyText: String {
        if locating { return "定位成功后会自动推荐附近停车场。" }
        if !hasDestination {
            return locationFailed
                ? "可以直接选择目的地，也可以在设置里打开定位权限后点地图右下角重试。"
                : "告诉我们你要去哪儿，会在目的地 3 公里内找最划算的停车场。"
        }
        if loadFailed { return "网络或服务暂时不可用，下拉列表可重试。" }
        if scope != .all { return "目的地 \(radiusText)内没有「\(scope.label)」，换个类型看看。" }
        return "目的地 \(radiusText)内暂无收录。去过附近的话，欢迎分享一个停车场。"
    }

    // MARK: - 生命周期

    func bootstrap() async {
        guard !bootstrapped else { return }
        bootstrapped = true
        await app.refreshVehicles()
        lastVehicleType = vehicleType
        // 先定位，把当前位置当目的地；定位失败再用上次保存的目的地。
        await locateCurrentDestination(showToast: false, force: false)
    }

    /// 从其他页面回到首页：上报/编辑过就重新拉取；只是切换了车辆就用已加载的数据重算。
    func onReturn() async {
        guard bootstrapped else { return }
        await app.refreshVehicles()
        if app.lotsDirty {
            app.lotsDirty = false
            await refresh()
        } else if vehicleType != lastVehicleType {
            rebuild()
        }
        lastVehicleType = vehicleType
    }

    // MARK: - 数据

    func refresh() async {
        guard let destination = app.destination else {
            clear()
            return
        }
        loading = true
        loadFailed = false
        defer { loading = false }
        // 带上当前位置，服务端会算到各停车场入口的驾车路线距离；目的地用来算步行路线距离。
        let origin = app.userLocation
        do {
            var result = try await app.api.parkingLots(near: destination.coordinate, origin: origin, radiusMeters: AppConfig.searchRadiusMeters)
            var radius = AppConfig.searchRadiusMeters
            if result.count < AppConfig.minResultsBeforeWidening {
                let wide = try await app.api.parkingLots(near: destination.coordinate, origin: origin, radiusMeters: AppConfig.wideSearchRadiusMeters)
                if wide.count > result.count {
                    result = wide
                    radius = AppConfig.wideSearchRadiusMeters
                }
            }
            searchRadiusMeters = radius
            lots = result
            rebuild()
        } catch {
            loadFailed = true
            clear()
            app.showToast("加载失败，请检查网络")
        }
    }

    private func clear() {
        lots = []
        recommendations = []
        selectedLotId = nil
        frameOverview()
    }

    /// 用已加载的停车场按当前时长、车型、类型筛选重新算推荐。
    func rebuild() {
        guard let destination = app.destination else { return }
        let base = Recommendations.recommend(
            lots: Recommendations.filter(lots, scope: scope),
            durationMinutes: app.durationMinutes,
            destination: destination.coordinate,
            searchRadiusMeters: searchRadiusMeters,
            vehicleType: vehicleType
        )
        recommendations = Recommendations.sort(base, mode: sortMode)
        selectedLotId = nil
        frameOverview()
    }

    private func applySort() {
        recommendations = Recommendations.sort(recommendations, mode: sortMode)
        selectedLotId = nil
        frameOverview()
    }

    func setDuration(_ minutes: Double) {
        let clamped = min(AppConfig.maxDurationMinutes, max(1, minutes.rounded()))
        guard clamped != app.durationMinutes else { return }
        app.durationMinutes = clamped
        rebuild()
    }

    // MARK: - 地图

    private func frameOverview() {
        var points: [Coordinate] = []
        if let destination = app.destination { points.append(destination.coordinate) }
        points.append(contentsOf: mapLots.compactMap(\.lot.location))
        if let position = MapFraming.position(for: points, padding: 0.15, minimumMeters: 800) {
            withAnimation { cameraPosition = position }
        }
    }

    /// 选中一个停车场：地图聚焦到它的范围和出入口，画出范围，标出出入口。
    func select(_ lotId: String) {
        guard let item = recommendations.first(where: { $0.id == lotId }) else { return }
        selectedLotId = lotId
        let lot = item.lot
        let points = Area.focusPoints(location: lot.location, area: lot.area, entrances: lot.entrances.map(\.coordinate))
        if let position = MapFraming.position(for: points, padding: 0.3, minimumMeters: 160) {
            withAnimation { cameraPosition = position }
        }
    }

    func showAll() {
        selectedLotId = nil
        frameOverview()
    }

    /// 点列表或地图上的停车场：先在地图上看范围和出入口；再点一次进详情。返回 true 表示应进入详情。
    func tap(_ lotId: String) -> Bool {
        if lotId == selectedLotId { return true }
        select(lotId)
        return false
    }

    // MARK: - 目的地

    func setDestination(_ destination: Destination, manual: Bool) async {
        if manual { manualDestinationAt = Date() }
        app.destination = destination
        await refresh()
    }

    func locateCurrentDestination(showToast: Bool, force: Bool) async {
        let startedAt = Date()
        locating = true
        do {
            let coordinate = try await app.location.currentLocation()
            app.userLocation = coordinate
            locating = false
            locationFailed = false
            // 定位期间用户已经手动选了目的地：不覆盖。
            if !force, let manualAt = manualDestinationAt, manualAt > startedAt { return }
            await setDestination(Destination(name: Destination.currentLocationName, address: "", coordinate: coordinate), manual: false)
            if showToast { app.showToast("已切换到当前位置") }
        } catch {
            locating = false
            locationFailed = true
            app.userLocation = nil
            if app.destination != nil, lots.isEmpty, !loading { await refresh() }
            if showToast { app.showToast(error.localizedDescription) }
        }
    }
}
