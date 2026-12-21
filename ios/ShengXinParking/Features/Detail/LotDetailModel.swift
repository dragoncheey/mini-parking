import Observation
import ParkingCore
import SwiftUI

/// 详情页里每个出入口的一行：到目的地的步行距离、驾车距离、是否推荐。
struct EntranceRow: Identifiable, Hashable {
    var index: Int
    var entrance: Entrance
    var label: String
    var recommended: Bool
    var routeText: String
    var id: Int { index }
}

@MainActor
@Observable
final class LotDetailModel {
    let lotId: String
    private let app: AppModel

    private(set) var lot: ParkingLot?
    private(set) var detail: Recommendation?
    private(set) var userVote: String?
    private(set) var reports = ReportSummary()
    private(set) var loading = true
    private(set) var entranceRows: [EntranceRow] = []
    private(set) var voteUp = 0
    private(set) var voteDown = 0

    init(lotId: String, app: AppModel) {
        self.lotId = lotId
        self.app = app
    }

    var routeDestination: Coordinate? { app.destination?.coordinate ?? app.userLocation }
    var canEdit: Bool {
        guard let lot, let user = app.user, !lot.ownerId.isEmpty else { return false }
        return lot.ownerId == user.id
    }
    var canVote: Bool { app.isLoggedIn && !canEdit }
    var vehicleText: String {
        app.currentVehicle.map { "\($0.plateDisplay) · \($0.vehicleType.label)" } ?? "默认计费"
    }

    var areaText: String {
        guard let lot, !lot.area.isEmpty else { return "" }
        return "已圈范围 \(Area.formatSize(Area.squareMeters(lot.area)))"
    }

    var entranceSummaryText: String {
        [areaText, entranceRows.isEmpty ? "" : "\(entranceRows.count) 个出入口"]
            .filter { !$0.isEmpty }
            .joined(separator: " · ")
    }

    func load() async {
        loading = true
        defer { loading = false }
        do {
            let response = try await app.api.parkingLot(id: lotId, destination: routeDestination, origin: app.userLocation)
            lot = response.lot
            userVote = response.userVote
            reports = response.reports
        } catch {
            app.showToast("加载失败，请检查网络")
            return
        }
        guard let lot else { return }
        if app.isLoggedIn { await app.refreshVehicles() }
        detail = Recommendations.recommend(
            lots: [lot],
            durationMinutes: app.durationMinutes,
            destination: routeDestination,
            vehicleType: app.currentVehicle?.vehicleType.rawValue
        ).first
        voteUp = lot.voteStats.up
        voteDown = lot.voteStats.down
        buildEntranceRows(lot)
    }

    private func buildEntranceRows(_ lot: ParkingLot) {
        let summary = Routes.summarize(lot, destination: routeDestination)
        let recommended = summary.recommendedEntrance?.index
        entranceRows = lot.entrances.enumerated().map { index, entrance in
            let walk = summary.walkingLegs.first { $0.entranceIndex == index }
            let drive = summary.drivingLegs.first { $0.entranceIndex == index }
            return EntranceRow(
                index: index,
                entrance: entrance,
                label: Entrances.label(entrance, index: index),
                recommended: index == recommended,
                routeText: [walk.map { "距目的地\(Routes.walkingLegText($0))" } ?? "", Routes.drivingText(drive)]
                    .filter { !$0.isEmpty }
                    .joined(separator: " · ")
            )
        }
    }

    // MARK: - 操作

    func vote(up: Bool) async {
        guard let lot else { return }
        let value = up ? "up" : "down"
        if value == userVote {
            app.showToast("已经评价过了")
            return
        }
        if canEdit {
            app.showToast("自己上报的信息不能评价")
            return
        }
        guard app.isLoggedIn else {
            app.showToast("请先登录再评价")
            return
        }
        do {
            let result = try await app.api.vote(lotId: lot.id, up: up)
            userVote = value
            voteUp = result.upvotes
            voteDown = result.downvotes
            app.lotsDirty = true
            app.showToast("已更新评价")
        } catch {
            if !error.isSessionExpired { app.showToast("评价失败，请检查网络") }
        }
    }

    func report(_ type: ReportType, note: String) async {
        guard let lot else { return }
        do {
            try await app.api.report(lotId: lot.id, type: type, note: note.trimmingCharacters(in: .whitespacesAndNewlines))
            app.lotsDirty = true
            app.showToast("已反馈，谢谢")
            await load()
        } catch {
            if !error.isSessionExpired { app.showToast("反馈失败，请重试") }
        }
    }

    /// 返回 true 表示已删除，页面应关闭。
    func delete() async -> Bool {
        guard let lot, canEdit else { return false }
        do {
            try await app.api.deleteLot(id: lot.id)
            app.lotsDirty = true
            app.showToast("已删除")
            return true
        } catch {
            if !error.isSessionExpired { app.showToast("删除失败，请重试") }
            return false
        }
    }
}
