import MapKit
import ParkingCore
import SwiftUI
import UIKit

struct LotDetailView: View {
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    @State private var model: LotDetailModel
    @State private var navigationRequest: NavigationRequest?
    @State private var showOwnerMenu = false
    @State private var confirmDelete = false
    @State private var showReportTypes = false
    @State private var reportType: ReportType?
    @State private var reportNote = ""
    @State private var showReportLogin = false
    @State private var viewerIndex: Int?

    init(lotId: String, app: AppModel) {
        _model = State(initialValue: LotDetailModel(lotId: lotId, app: app))
    }

    var body: some View {
        Group {
            if let lot = model.lot, let detail = model.detail {
                content(lot: lot, detail: detail)
            } else if model.loading {
                ProgressView("加载中…").frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ContentUnavailableView(
                    "没找到这个停车场",
                    systemImage: "parkingsign.circle",
                    description: Text("可能已被删除，或网络暂时不可用。")
                )
            }
        }
        .background(Theme.background)
        .navigationTitle("停车场详情")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if model.canEdit {
                ToolbarItem(placement: .topBarTrailing) {
                    Menu("管理") {
                        Button("编辑信息", systemImage: "pencil") { app.open(.share(editLotId: model.lotId)) }
                        Button("删除这个停车场", systemImage: "trash", role: .destructive) { confirmDelete = true }
                    }
                }
            }
        }
        .task { await model.load() }
        .onAppear {
            // 从编辑页回来时刷新。
            if app.lotsDirty, model.lot != nil { Task { await model.load() } }
        }
        .navigationChooser($navigationRequest)
        .alert("删除停车场", isPresented: $confirmDelete) {
            Button("删除", role: .destructive) {
                Task { if await model.delete() { dismiss() } }
            }
            Button("取消", role: .cancel) {}
        } message: {
            Text("确定删除「\(model.lot?.name ?? "")」吗？它的评价和反馈会一起删除，无法恢复。")
        }
        .confirmationDialog("哪里不对？", isPresented: $showReportTypes, titleVisibility: .visible) {
            ForEach(ReportType.allCases, id: \.self) { type in
                Button(type.label) {
                    reportNote = ""
                    reportType = type
                }
            }
            Button("取消", role: .cancel) {}
        }
        .alert(reportType?.label ?? "", isPresented: Binding(get: { reportType != nil }, set: { if !$0 { reportType = nil } })) {
            TextField(reportType?.notePlaceholder ?? "", text: $reportNote)
            Button("提交") {
                if let type = reportType { Task { await model.report(type, note: reportNote) } }
            }
            Button("取消", role: .cancel) {}
        } message: {
            Text("反馈会提醒上报人更新，也会提示其他车主注意。")
        }
        .alert("登录后才能反馈", isPresented: $showReportLogin) {
            Button("去登录") { app.open(.profile) }
            Button("取消", role: .cancel) {}
        } message: {
            Text("反馈会提醒上报人更新，也会提示其他车主注意。")
        }
        .fullScreenCover(item: Binding(get: { viewerIndex.map(PhotoIndex.init) }, set: { viewerIndex = $0?.value })) { item in
            PhotoViewer(urls: model.lot?.evidencePhotos.compactMap(\.displayURL) ?? [], index: item.value)
        }
    }

    private struct PhotoIndex: Identifiable {
        var value: Int
        var id: Int { value }
    }

    private func content(lot: ParkingLot, detail: Recommendation) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                hero(lot: lot, detail: detail)
                feePanel(lot: lot, detail: detail)
                pricingSection(lot: lot, detail: detail)
                accessSection(lot: lot)
                photoSection(lot: lot)
                trustSection(lot: lot)
            }
            .padding()
        }
        .safeAreaInset(edge: .bottom) { bottomBar(lot: lot) }
    }

    // MARK: - 区块

    private func hero(lot: ParkingLot, detail: Recommendation) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(lot.name).font(.title2.weight(.bold))
            if !lot.address.isEmpty {
                Text(lot.address).font(.subheadline).foregroundStyle(.secondary)
            }
            if !detail.tags.isEmpty {
                HStack(spacing: 4) { ForEach(detail.tags, id: \.self) { TagView(text: $0) } }
            }
        }
    }

    private func feePanel(lot: ParkingLot, detail: Recommendation) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(detail.priceKnown ? "停 \(detail.durationText) 预计" : "收费规则")
                Spacer()
                Text(model.vehicleText)
            }
            .font(.footnote)
            .foregroundStyle(.secondary)
            Text(detail.feeText)
                .font(.system(size: 34, weight: .bold))
                .foregroundStyle(!detail.priceKnown ? Theme.warn : (detail.fee == 0 ? Theme.brand : .primary))
            Text(detail.reason).font(.subheadline).foregroundStyle(.secondary)
            Divider()
            HStack {
                stat(detail.distanceText, detail.distanceSource == .route ? "步行到目的地" : "直线距离")
                stat("\(JS.string(detail.walkingMinutes)) 分钟", "步行")
                stat(JS.string(lot.confidence), "可信度")
            }
        }
        .card()
    }

    private func stat(_ value: String, _ label: String) -> some View {
        VStack(spacing: 2) {
            Text(value).font(.headline)
            Text(label).font(.caption).foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity)
    }

    private func sectionTitle(_ title: String, side: String = "") -> some View {
        HStack {
            Text(title).font(.headline)
            Spacer()
            if !side.isEmpty { Text(side).font(.caption).foregroundStyle(.secondary) }
        }
    }

    private func pricingSection(lot: ParkingLot, detail: Recommendation) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            sectionTitle("收费规则")
            Text(detail.pricingText).font(.body)
            if let cap = lot.pricing.maxDailyPrice, cap > 0 {
                Text("单日封顶 \(JS.string(cap)) 元").font(.footnote).foregroundStyle(.secondary)
            }
            if let notes = lot.pricing.notes, !notes.isEmpty, notes != detail.pricingText {
                Text("收费牌原文：\(notes)").font(.footnote).foregroundStyle(.secondary)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .card()
    }

    private func accessSection(lot: ParkingLot) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            sectionTitle("怎么进", side: model.entranceSummaryText)
            if !model.entranceRows.isEmpty || !lot.area.isEmpty {
                EntranceMapView(lot: lot, rows: model.entranceRows) { index in
                    navigationRequest = NavigationRequest(lot: lot, destination: model.routeDestination, entranceIndex: index)
                }
                .frame(height: 200)
                .clipShape(RoundedRectangle(cornerRadius: 12))
            }
            ForEach(model.entranceRows) { row in
                Button {
                    navigationRequest = NavigationRequest(lot: lot, destination: model.routeDestination, entranceIndex: row.index)
                } label: {
                    HStack(alignment: .top, spacing: 10) {
                        Text(row.entrance.kind.label)
                            .font(.caption.weight(.semibold))
                            .padding(.horizontal, 6)
                            .padding(.vertical, 3)
                            .foregroundStyle(.white)
                            .background(row.entrance.kind.color, in: RoundedRectangle(cornerRadius: 5))
                        VStack(alignment: .leading, spacing: 2) {
                            HStack(spacing: 6) {
                                Text(row.label).font(.subheadline.weight(.semibold))
                                if row.recommended { TagView(text: "推荐") }
                            }
                            if !row.routeText.isEmpty {
                                Text(row.routeText).font(.caption).foregroundStyle(.secondary)
                            }
                            if !row.entrance.note.isEmpty {
                                Text(row.entrance.note).font(.caption).foregroundStyle(.secondary)
                            }
                        }
                        Spacer()
                        Text("导航 ›").font(.footnote).foregroundStyle(Theme.brand)
                    }
                }
                .buttonStyle(.plain)
            }
            if lot.access.hasEntranceTip {
                Text(lot.access.entrance).font(.body)
            } else if model.entranceRows.isEmpty {
                Text("暂无出入口信息，导航会带你到停车场位置。").font(.footnote).foregroundStyle(.secondary)
            }
        }
        .card()
    }

    private func photoSection(lot: ParkingLot) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            sectionTitle("现场图片", side: lot.recognitionStatus)
            if lot.evidencePhotos.isEmpty {
                Text("暂未上传图片。").font(.footnote).foregroundStyle(.secondary)
            } else {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 96), spacing: 8)], spacing: 8) {
                    ForEach(Array(lot.evidencePhotos.enumerated()), id: \.offset) { index, photo in
                        AsyncImage(url: photo.displayURL) { image in
                            image.resizable().scaledToFill()
                        } placeholder: {
                            Color(.tertiarySystemFill)
                        }
                        .frame(height: 96)
                        .clipShape(RoundedRectangle(cornerRadius: 8))
                        .contentShape(Rectangle())
                        .onTapGesture { viewerIndex = index }
                        .accessibilityLabel("现场图片 \(index + 1)")
                        .accessibilityAddTraits(.isButton)
                    }
                }
            }
        }
        .card()
    }

    private func trustSection(lot: ParkingLot) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            sectionTitle("信息靠谱吗", side: "赞 \(model.voteUp) · 踩 \(model.voteDown)")
            HStack(spacing: 10) {
                AvatarView(url: lot.owner.avatarUrl, text: lot.owner.avatarText, color: Theme.color(hex: lot.owner.avatarColor), size: 36)
                VStack(alignment: .leading, spacing: 2) {
                    Text(lot.owner.nickname).font(.subheadline.weight(.semibold))
                    Text("\(lot.isUserShared ? "用户分享" : "手动录入") · 基础可信度 \(JS.string(lot.rawConfidence))")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            if model.canVote {
                HStack {
                    voteButton(title: "信息准确", systemImage: "hand.thumbsup", up: true)
                    voteButton(title: "需要复核", systemImage: "exclamationmark.triangle", up: false)
                }
            } else if model.canEdit {
                Text("这是你分享的停车场，其他用户会评价它的准确性。").font(.footnote).foregroundStyle(.secondary)
            } else {
                Text("登录后可以评价这条信息，帮助大家排序更准。").font(.footnote).foregroundStyle(.secondary)
            }

            if model.reports.total > 0 {
                VStack(alignment: .leading, spacing: 4) {
                    Text("\(model.reports.total) 位车主反馈信息有误：\(model.reports.summaryText)")
                        .font(.footnote.weight(.semibold))
                    ForEach(model.reports.latest, id: \.self) { item in
                        Text("“\(item.note)”").font(.footnote)
                    }
                    if model.canEdit {
                        Text("核实后点右上角「管理 → 编辑信息」更新，保存后这些反馈会标记为已处理。")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                .foregroundStyle(Theme.warn)
                .padding(10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Theme.warnSoft, in: RoundedRectangle(cornerRadius: 10))
            }

            if !model.canEdit {
                Button("信息不对？反馈给其他车主 ›") {
                    if app.isLoggedIn { showReportTypes = true } else { showReportLogin = true }
                }
                .font(.footnote)
                .foregroundStyle(Theme.brand)
            }
        }
        .card()
    }

    private func voteButton(title: String, systemImage: String, up: Bool) -> some View {
        let active = model.userVote == (up ? "up" : "down")
        return Button {
            Task { await model.vote(up: up) }
        } label: {
            Label(title, systemImage: active ? systemImage + ".fill" : systemImage)
                .frame(maxWidth: .infinity)
        }
        .buttonStyle(.bordered)
        .tint(active ? (up ? Theme.brand : Theme.warn) : .secondary)
    }

    private func bottomBar(lot: ParkingLot) -> some View {
        HStack(spacing: 12) {
            Button {
                UIPasteboard.general.string = Navigation.copiedText(for: lot)
                app.showToast("已复制")
            } label: {
                Label("复制位置", systemImage: "doc.on.doc")
            }
            .buttonStyle(.bordered)
            ShareLink(item: Navigation.copiedText(for: lot)) {
                Label("分享", systemImage: "square.and.arrow.up")
            }
            .buttonStyle(.bordered)
            Button {
                navigationRequest = NavigationRequest(lot: lot, destination: model.routeDestination, entranceIndex: nil)
            } label: {
                Text("导航去这里").frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent)
            .tint(Theme.brand)
        }
        .labelStyle(.iconOnly)
        .controlSize(.large)
        .padding(.horizontal)
        .padding(.vertical, 10)
        .background(.bar)
    }
}

/// 详情页小地图：停车场中心点 + 范围 + 全部出入口，点出入口直接导航。
struct EntranceMapView: View {
    var lot: ParkingLot
    var rows: [EntranceRow]
    var onEntranceTap: (Int) -> Void

    var body: some View {
        let focus = Area.focusPoints(location: lot.location, area: lot.area, entrances: lot.entrances.map(\.coordinate))
        Map(initialPosition: MapFraming.position(for: focus, padding: 0.3, minimumMeters: 160) ?? .automatic) {
            if !lot.area.isEmpty {
                MapPolygon(coordinates: lot.area.map(\.clCoordinate))
                    .foregroundStyle(Theme.brand.opacity(0.15))
                    .stroke(Theme.brand, lineWidth: 2)
            }
            if let location = lot.location {
                Annotation("", coordinate: location.clCoordinate, anchor: .bottom) {
                    MapBubble(text: "停车场")
                }
            }
            ForEach(rows) { row in
                Annotation("", coordinate: row.entrance.coordinate.clCoordinate, anchor: .bottom) {
                    EntranceMarker(entrance: row.entrance, recommended: row.recommended)
                        .onTapGesture { onEntranceTap(row.index) }
                }
            }
        }
    }
}
