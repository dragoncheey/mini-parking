import MapKit
import ParkingCore
import SwiftUI

struct HomeView: View {
    @Environment(AppModel.self) private var app
    @State private var model: HomeModel
    @State private var showDestinationPicker = false
    @State private var showDurationPicker = false
    @State private var navigationRequest: NavigationRequest?
    @State private var appeared = false

    static let durationPresets: [(minutes: Double, label: String)] = [
        (30, "30分钟"), (60, "1小时"), (120, "2小时"), (240, "4小时"), (480, "8小时"), (1440, "1天")
    ]

    init(app: AppModel) {
        _model = State(initialValue: HomeModel(app: app))
    }

    var body: some View {
        VStack(spacing: 0) {
            header
            mapSection
            resultPanel
        }
        .background(Theme.background)
        .navigationTitle("省心停车")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button { app.open(.profile) } label: {
                    AvatarView(url: app.user?.avatarUrl ?? "", text: app.user?.avatarText ?? "我", size: 30)
                }
                .accessibilityLabel("我的")
            }
        }
        .sheet(isPresented: $showDestinationPicker) {
            DestinationPickerView(
                title: "选择目的地",
                initialCenter: app.destination?.coordinate ?? app.userLocation,
                allowCurrentLocation: true
            ) { picked in
                Task {
                    if let picked {
                        await model.setDestination(Destination(name: picked.name.isEmpty ? "已选目的地" : picked.name, address: picked.address, coordinate: picked.coordinate), manual: true)
                    } else {
                        await model.locateCurrentDestination(showToast: true, force: true)
                    }
                }
            }
        }
        .sheet(isPresented: $showDurationPicker) {
            DurationPickerSheet(minutes: app.durationMinutes) { model.setDuration($0) }
                .presentationDetents([.height(320)])
        }
        .navigationChooser($navigationRequest)
        .task { await model.bootstrap() }
        .onAppear {
            // 第一次出现由 bootstrap 负责加载；之后每次从别的页面返回再检查是否需要刷新。
            if appeared {
                Task { await model.onReturn() }
            } else {
                appeared = true
            }
        }
    }

    // MARK: - 顶部：目的地 + 停车时长 + 车辆

    private var header: some View {
        VStack(alignment: .leading, spacing: 10) {
            Button { showDestinationPicker = true } label: {
                HStack(spacing: 10) {
                    Circle()
                        .strokeBorder(model.hasDestination ? Theme.brand : Color.secondary, lineWidth: 4)
                        .frame(width: 16, height: 16)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(model.locating ? "正在定位…" : "停车目的地")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        Text(app.destination?.name ?? (model.locating ? "正在定位" : "点此选择目的地"))
                            .font(.headline)
                            .foregroundStyle(.primary)
                            .lineLimit(1)
                    }
                    Spacer()
                    Text("更换").font(.subheadline).foregroundStyle(Theme.brand)
                }
                .padding(12)
                .background(Theme.card, in: RoundedRectangle(cornerRadius: 12))
            }
            .buttonStyle(.plain)

            HStack(spacing: 8) {
                Text("停多久").font(.subheadline).foregroundStyle(.secondary)
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 6) {
                        ForEach(Self.durationPresets, id: \.minutes) { preset in
                            ChipButton(title: preset.label, isOn: app.durationMinutes == preset.minutes) {
                                model.setDuration(preset.minutes)
                            }
                        }
                        let isCustom = !Self.durationPresets.contains { $0.minutes == app.durationMinutes }
                        ChipButton(title: isCustom ? model.durationText : "自定义", isOn: isCustom) {
                            showDurationPicker = true
                        }
                    }
                }
            }

            Button { app.openRequiringLogin(.vehicles) } label: {
                HStack {
                    if let vehicle = app.currentVehicle {
                        Text("按 \(vehicle.plateDisplay)（\(vehicle.vehicleType.label)）计费")
                    } else {
                        Text("未设置车辆，按停车场默认规则计费")
                    }
                    Spacer()
                    Text(app.currentVehicle == nil ? "添加车辆 ›" : "切换 ›").foregroundStyle(Theme.brand)
                }
                .font(.footnote)
                .foregroundStyle(.secondary)
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal)
        .padding(.vertical, 10)
    }

    // MARK: - 地图

    private var mapSection: some View {
        ZStack(alignment: .bottom) {
            HomeMapView(model: model) { lotId in
                if model.tap(lotId) { app.open(.detail(lotId: lotId)) }
            } onEntranceTap: { lot, index in
                navigationRequest = NavigationRequest(lot: lot, destination: app.destination?.coordinate, entranceIndex: index)
            }
            .frame(height: model.mapTall ? 420 : 230)

            HStack(alignment: .bottom) {
                if model.selectedLotId != nil {
                    Button { model.showAll() } label: {
                        Label("全部停车场", systemImage: "chevron.left")
                            .font(.footnote.weight(.semibold))
                            .padding(.horizontal, 10)
                            .padding(.vertical, 7)
                            .background(.regularMaterial, in: Capsule())
                    }
                    .buttonStyle(.plain)
                }
                Spacer()
                Button { app.openRequiringLogin(.share(editLotId: nil)) } label: {
                    Label("分享停车场", systemImage: "plus")
                        .font(.footnote.weight(.semibold))
                        .padding(.horizontal, 12)
                        .padding(.vertical, 8)
                        .foregroundStyle(.white)
                        .background(Theme.brand, in: Capsule())
                }
                .buttonStyle(.plain)
                VStack(spacing: 8) {
                    mapToolButton(model.mapTall ? "chevron.up" : "chevron.down", label: model.mapTall ? "缩小地图" : "放大地图") {
                        withAnimation { model.mapTall.toggle() }
                    }
                    mapToolButton("location", label: "定位到当前位置") {
                        Task { await model.locateCurrentDestination(showToast: true, force: true) }
                    }
                }
            }
            .padding(10)
        }
    }

    private func mapToolButton(_ systemImage: String, label: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: systemImage)
                .font(.system(size: 15, weight: .semibold))
                .frame(width: 36, height: 36)
                .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 9))
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
    }

    // MARK: - 结果列表

    private var resultPanel: some View {
        VStack(spacing: 0) {
            HStack {
                Picker("排序", selection: $model.sortMode) {
                    ForEach(SortMode.allCases, id: \.self) { mode in
                        Text(mode.label).tag(mode)
                    }
                }
                .pickerStyle(.segmented)
                Menu {
                    Picker("停车场类型", selection: $model.scope) {
                        ForEach(ParkingScope.allCases, id: \.self) { scope in
                            Text(scope.label).tag(scope)
                        }
                    }
                } label: {
                    HStack(spacing: 2) {
                        Text(model.scope.label)
                        Image(systemName: "chevron.down").font(.caption2)
                    }
                    .font(.footnote)
                    .foregroundStyle(model.scope == .all ? Color.primary : Theme.brand)
                }
            }
            .padding(.horizontal)
            .padding(.vertical, 8)

            if !model.recommendations.isEmpty {
                HStack {
                    Text("\(model.radiusWidened ? "附近较少，已扩大到" : "")\(model.radiusText)内 \(model.recommendations.count) 个停车场 · 停 \(model.durationText)")
                    Spacer()
                    if let cheapest = model.cheapestFeeText {
                        Text("最低 \(cheapest)").foregroundStyle(Theme.brand)
                    }
                }
                .font(.caption)
                .foregroundStyle(.secondary)
                .padding(.horizontal)
                .padding(.bottom, 6)
            }

            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(spacing: 10) {
                        if model.loading && model.recommendations.isEmpty {
                            ForEach(0..<3, id: \.self) { _ in
                                RoundedRectangle(cornerRadius: 14).fill(Theme.card).frame(height: 96).redacted(reason: .placeholder)
                            }
                        } else if model.recommendations.isEmpty {
                            emptyState
                        } else {
                            ForEach(model.recommendations) { item in
                                LotCardView(
                                    item: item,
                                    durationText: model.durationText,
                                    isSelected: item.id == model.selectedLotId,
                                    onTap: {
                                        if model.tap(item.id) { app.open(.detail(lotId: item.id)) }
                                    },
                                    onDetail: { app.open(.detail(lotId: item.id)) },
                                    onNavigate: {
                                        navigationRequest = NavigationRequest(lot: item.lot, destination: app.destination?.coordinate, entranceIndex: nil)
                                    }
                                )
                                .id(item.id)
                            }
                            Text("已经看完全部推荐")
                                .font(.caption)
                                .foregroundStyle(.tertiary)
                                .padding(.vertical, 8)
                        }
                    }
                    .padding(.horizontal)
                    .padding(.bottom, 20)
                }
                .refreshable { await model.refresh() }
                .onChange(of: model.selectedLotId) { _, id in
                    if let id { withAnimation { proxy.scrollTo(id, anchor: .top) } }
                }
            }
        }
    }

    private var emptyState: some View {
        VStack(spacing: 10) {
            Text(model.emptyTitle).font(.headline)
            Text(model.emptyText)
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
            HStack {
                Button("选择目的地") { showDestinationPicker = true }
                    .buttonStyle(.borderedProminent)
                    .tint(Theme.brand)
                if model.hasDestination {
                    Button("分享停车场") { app.openRequiringLogin(.share(editLotId: nil)) }
                        .buttonStyle(.bordered)
                }
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 28)
    }
}
