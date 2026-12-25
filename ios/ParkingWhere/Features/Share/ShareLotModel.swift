import Observation
import ParkingCore
import SwiftUI
import UIKit

/// 一张现场照片：本地压缩好的 JPEG，上传成功后带上服务端地址。
struct EvidenceItem: Identifiable {
    let id = UUID()
    var preview: UIImage?
    var jpeg: Data?
    var photo: EvidencePhoto?
    var uploading = false
    var failed = false

    var isUploaded: Bool { photo != nil }
}

/// 分享/编辑停车场（pages/add/add.js）。
@MainActor
@Observable
final class ShareLotModel {
    let editLotId: String?
    private let app: AppModel

    var form = LotFormState()
    private(set) var photos: [EvidenceItem] = []
    private(set) var recognitionStatus = "未采集照片"
    private(set) var recognitionHint = "拍收费牌最有用，入口照片能帮别人找到位置。"
    private(set) var recognitionWarnings: [String] = []
    private(set) var isRecognizing = false
    private(set) var saving = false
    private(set) var loading = false
    /// 编辑时加载失败或不是上报人：页面显示原因并返回。
    private(set) var blockedReason: String?

    init(editLotId: String?, app: AppModel) {
        self.editLotId = editLotId
        self.app = app
    }

    var isEditing: Bool { editLotId != nil }
    var title: String { isEditing ? "编辑停车场" : "分享停车场" }
    var intro: String {
        isEditing
            ? "你正在编辑自己分享的停车场。如果改了收费规则，旧的点赞/踩会清空，可信度回到初始值，等待其他车主重新确认。"
            : "拍一张收费牌，大部分信息会自动填好。你的分享会帮附近车主少花冤枉钱。"
    }
    var saveTitle: String { isEditing ? "保存修改" : "发布" }
    var canAddPhotos: Bool { photos.count < AppConfig.maxEvidencePhotos }

    // MARK: - 加载

    func load() async {
        guard let editLotId, !loading else { return }
        loading = true
        defer { loading = false }
        guard let lot = try? await app.api.parkingLot(id: editLotId, destination: nil, origin: nil).lot else {
            blockedReason = "未找到停车场"
            return
        }
        guard let user = app.user, !lot.ownerId.isEmpty, lot.ownerId == user.id else {
            blockedReason = "只能维护自己上报的信息"
            return
        }
        form = LotFormState(lot: lot)
        photos = lot.evidencePhotos.map { EvidenceItem(photo: $0) }
        recognitionStatus = lot.evidencePhotos.isEmpty ? "未采集照片" : lot.recognitionStatus
        recognitionHint = lot.evidencePhotos.isEmpty
            ? "可补充拍摄入口或收费牌，帮助其他用户复核。"
            : "已载入原有现场图片。改了收费规则时可信度会重置。"
    }

    // MARK: - 照片

    func addImages(_ images: [UIImage]) async {
        let room = AppConfig.maxEvidencePhotos - photos.count
        guard room > 0 else {
            app.showToast("最多 \(AppConfig.maxEvidencePhotos) 张照片")
            return
        }
        let newItems = images.prefix(room).map { image in
            EvidenceItem(preview: image, jpeg: ImageTools.evidenceJPEG(from: image))
        }
        photos.append(contentsOf: newItems)
        recognitionStatus = "已采集，待识别/复核"
        if !form.hasLocation {
            await useCurrentLocation(showToast: false)
        }
        for item in newItems {
            await upload(item.id)
        }
        recognitionHint = photos.contains(where: \.failed)
            ? "部分照片尚未上传成功，识别或发布时会自动重试上传。"
            : "照片已上传。点「识别照片并自动填写」，收费规则会自动回填，发布前请核对。"
    }

    func removePhoto(_ id: UUID) {
        photos.removeAll { $0.id == id }
        if photos.isEmpty {
            recognitionStatus = "未采集照片"
            recognitionHint = "拍收费牌最有用，入口照片能帮别人找到位置。"
        }
    }

    @discardableResult
    private func upload(_ id: UUID) async -> Bool {
        guard let index = photos.firstIndex(where: { $0.id == id }) else { return false }
        if photos[index].isUploaded { return true }
        guard let jpeg = photos[index].jpeg else { return false }
        photos[index].uploading = true
        photos[index].failed = false
        do {
            let photo = try await app.api.uploadImage(jpeg)
            if let current = photos.firstIndex(where: { $0.id == id }) {
                photos[current].photo = photo
                photos[current].uploading = false
            }
            return true
        } catch {
            if let current = photos.firstIndex(where: { $0.id == id }) {
                photos[current].uploading = false
                photos[current].failed = true
            }
            if error.isSessionExpired {
                recognitionHint = "登录已过期，请重新登录后再上传照片。"
            } else {
                app.showToast("图片上传失败")
            }
            return false
        }
    }

    /// 识别和发布前确保照片都已上传（失败的重试一次）。
    private func ensureUploaded(_ items: [EvidenceItem]) async -> [EvidencePhoto]? {
        var uploaded: [EvidencePhoto] = []
        for item in items {
            guard await upload(item.id), let photo = photos.first(where: { $0.id == item.id })?.photo else {
                return nil
            }
            uploaded.append(photo)
        }
        return uploaded
    }

    // MARK: - 识别

    func recognize() async {
        guard !photos.isEmpty else {
            app.showToast("请先拍照")
            return
        }
        isRecognizing = true
        recognitionStatus = "识别中"
        recognitionHint = "正在读取照片并请求识别接口。"
        defer { isRecognizing = false }

        guard let uploaded = await ensureUploaded(Array(photos.prefix(AppConfig.maxRecognitionPhotos))) else {
            recognitionStatus = "识别失败，待人工复核"
            recognitionHint = "照片上传失败，请检查网络后重试。"
            return
        }
        do {
            let result = try await app.api.recognize(form: form.recognitionForm, textHint: form.notes, photos: uploaded)
            form.apply(result)
            recognitionWarnings = result.warnings
            recognitionStatus = "已识别，可信度 \(JS.string(result.confidence))"
            recognitionHint = result.evidenceSummary.isEmpty ? "已根据照片和定位回填字段，请保存前复核。" : result.evidenceSummary
            app.showToast("识别完成")
        } catch {
            recognitionStatus = "识别失败，待人工复核"
            let requestId = (error as? APIError)?.requestId ?? ""
            recognitionHint = "\(error.userMessage)\(requestId.isEmpty ? "" : "（requestId: \(requestId)）")"
            app.showToast("识别失败")
        }
    }

    // MARK: - 位置

    func useCurrentLocation(showToast: Bool = true) async {
        do {
            let coordinate = try await app.location.currentLocation()
            app.userLocation = coordinate
            form.setLocation(coordinate)
            if showToast { app.showToast("已用当前位置") }
        } catch {
            if showToast { app.showToast("无法获取定位") }
        }
    }

    func applyPicked(_ place: PickedPlace) {
        if form.name.trimmingCharacters(in: .whitespaces).isEmpty { form.name = place.name }
        if !place.address.isEmpty { form.address = place.address }
        form.setLocation(place.coordinate)
    }

    // MARK: - 保存

    /// 返回 true 表示已保存，页面应关闭。
    func save() async -> Bool {
        guard app.isLoggedIn else {
            app.showToast("请先登录")
            return false
        }
        if let message = form.validate() {
            app.showToast(message)
            return false
        }
        saving = true
        defer { saving = false }
        guard let uploaded = await ensureUploaded(photos) else {
            app.showToast("有照片没上传成功，请删除后重拍，或检查网络后重试")
            return false
        }
        let payload = form.payload(evidencePhotos: uploaded)
        do {
            if let editLotId {
                try await app.api.updateLot(id: editLotId, payload)
                app.showToast("已保存修改")
            } else {
                try await app.api.createLot(payload)
                app.showToast("已发布，谢谢分享")
            }
            app.lotsDirty = true
            return true
        } catch {
            app.showToast(error.isSessionExpired ? "登录已过期，请重新登录" : error.userMessage)
            return false
        }
    }
}
