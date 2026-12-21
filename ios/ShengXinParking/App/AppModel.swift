import Foundation
import Observation
import ParkingCore

/// 停车目的地（GCJ-02）。
struct Destination: Codable, Hashable {
    var name: String
    var address: String
    var coordinate: Coordinate

    static let currentLocationName = "当前位置"
    var isCurrentLocation: Bool { name == Self.currentLocationName }
}

struct ToastMessage: Identifiable, Equatable {
    let id = UUID()
    var text: String
}

/// App 内跳转。
enum Route: Hashable {
    case detail(lotId: String)
    case share(editLotId: String?)
    case vehicles
    case profile
}

/// 全局状态：登录、车辆、目的地、停车时长。对应小程序的 app.globalData + 本地存储。
@MainActor
@Observable
final class AppModel {
    let api = APIClient()
    let location = LocationProvider()

    private(set) var user: AppUser?
    private(set) var token: String?
    var isLoggedIn: Bool { user != nil && token != nil }

    private(set) var vehicles: [Vehicle] = []
    private(set) var currentVehicleId: String
    var currentVehicle: Vehicle? {
        vehicles.first { $0.id == currentVehicleId } ?? vehicles.first
    }

    var destination: Destination? {
        didSet { save(destination, forKey: Keys.destination) }
    }
    /// 用户当前位置（GCJ-02），用来请求驾车路线距离。
    var userLocation: Coordinate?
    var durationMinutes: Double {
        didSet { defaults.set(durationMinutes, forKey: Keys.duration) }
    }

    /// 上报/编辑/删除/评价后置为 true，首页回来时重新拉取。
    var lotsDirty = false
    var path: [Route] = []
    var toast: ToastMessage?

    private let defaults = UserDefaults.standard

    private enum Keys {
        static let token = "auth_token"
        static let user = "parkingCurrentUser"
        static let vehicle = "parkingCurrentVehicleId"
        static let destination = "parkingDestination"
        static let duration = "parkingDurationMinutes"
    }

    init() {
        currentVehicleId = defaults.string(forKey: Keys.vehicle) ?? ""
        let savedDuration = defaults.double(forKey: Keys.duration)
        durationMinutes = savedDuration > 0 ? savedDuration : AppConfig.defaultDurationMinutes
        destination = Self.load(Destination.self, from: defaults, key: Keys.destination)
        token = KeychainStore.read(Keys.token)
        user = token == nil ? nil : Self.load(AppUser.self, from: defaults, key: Keys.user)
        if user == nil { token = nil }

        api.tokenProvider = { [weak self] in self?.token }
        api.onUnauthorized = { [weak self] in self?.handleSessionExpired() }
    }

    // MARK: - 提示

    func showToast(_ text: String) {
        toast = ToastMessage(text: text)
    }

    // MARK: - 登录

    func signIn(token: String, user: AppUser) {
        self.token = token
        self.user = user
        KeychainStore.write(token, for: Keys.token)
        save(user, forKey: Keys.user)
        lotsDirty = true
    }

    func updateUser(_ user: AppUser) {
        guard isLoggedIn else { return }
        self.user = user
        save(user, forKey: Keys.user)
    }

    /// 退出或注销：清掉本机登录态和车辆，云端数据不动（注销时服务端已删）。
    func signOut() {
        token = nil
        user = nil
        vehicles = []
        currentVehicleId = ""
        KeychainStore.delete(Keys.token)
        defaults.removeObject(forKey: Keys.user)
        defaults.removeObject(forKey: Keys.vehicle)
        lotsDirty = true
    }

    private var lastExpiredToastAt = Date.distantPast

    private func handleSessionExpired() {
        guard isLoggedIn else { return }
        signOut()
        if Date().timeIntervalSince(lastExpiredToastAt) > 10 {
            lastExpiredToastAt = Date()
            showToast("登录已过期，请在“我的”重新登录")
        }
    }

    // MARK: - 车辆

    @discardableResult
    func refreshVehicles() async -> Bool {
        guard isLoggedIn else {
            vehicles = []
            return true
        }
        do {
            vehicles = try await api.vehicles()
            if let current = currentVehicle, current.id != currentVehicleId {
                selectVehicle(current.id)
            } else if vehicles.isEmpty, !currentVehicleId.isEmpty {
                selectVehicle("")
            }
            return true
        } catch {
            return false
        }
    }

    func selectVehicle(_ id: String) {
        currentVehicleId = id
        defaults.set(id, forKey: Keys.vehicle)
    }

    func replaceVehicles(_ list: [Vehicle]) {
        vehicles = list
        if !list.contains(where: { $0.id == currentVehicleId }) {
            selectVehicle(list.first?.id ?? "")
        }
    }

    // MARK: - 跳转

    func open(_ route: Route) {
        path.append(route)
    }

    /// 需要登录的入口：没登录时先去「我的」。
    func openRequiringLogin(_ route: Route) {
        open(isLoggedIn ? route : .profile)
    }

    // MARK: - 存储

    private func save<T: Encodable>(_ value: T?, forKey key: String) {
        guard let value, let data = try? JSONEncoder().encode(value) else {
            defaults.removeObject(forKey: key)
            return
        }
        defaults.set(data, forKey: key)
    }

    private static func load<T: Decodable>(_ type: T.Type, from defaults: UserDefaults, key: String) -> T? {
        guard let data = defaults.data(forKey: key) else { return nil }
        return try? JSONDecoder().decode(type, from: data)
    }
}

extension Error {
    /// 给用户看的错误说明。
    var userMessage: String {
        (self as? APIError)?.userMessage ?? "操作失败，请稍后重试"
    }

    var isSessionExpired: Bool {
        (self as? APIError)?.isUnauthorized == true
    }
}
