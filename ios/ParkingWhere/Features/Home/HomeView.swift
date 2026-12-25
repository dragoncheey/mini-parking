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
    @State private var panelCollapsed = false
    /// 面板收起后仍露出的部分（把手、排序、汇总）的高度。
    @State private var panelTopHeight: CGFloat = 120
    /// 手指正在拖动面板的距离；松手或手势被系统打断时自动归零。
    @GestureState(resetTransaction: Transaction(animation: HomeView.panelAnimation)) private var panelDrag: CGFloat = 0

    private static let panelAnimation = Animation.snappy(duration: 0.3)
    private static let panelCornerRadius: CGFloat = 16
    /// 面板展开时，上方留给地图的高度。
    private static let mapHeight: CGFloat = 230

    static let durationPresets: [(minutes: Double, label: String)] = [
        (30, "30分钟"), (60, "1小时"), (120, "2小时"), (240, "4小时"), (480, "8小时"), (1440, "1天")
    ]

    init(app: AppModel) {
        _model = State(initialValue: HomeModel(app: app))
    }

    var body: some View {
        VStack(spacing: 0) {
            header
            GeometryReader { geometry in
                mapWithPanel(height: geometry.size.height)
            }
        }
        .background(Theme.background)
        .navigationTitle("停哪里")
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

    // MARK: - 地图和可收起的面板

    /// 地图铺满，面板盖在下半部分。面板高度固定，收起时整体下移，拖动过程中地图不用重新布局。
    private func mapWithPanel(height: CGFloat) -> some View {
        let expandedHeight = max(panelTopHeight, height - Self.mapHeight, height * 0.55)
        let travel = expandedHeight - panelTopHeight
        let settledOffset = panelCollapsed ? travel : 0
        let offset = min(travel, max(0, settledOffset + panelDrag))

        return ZStack(alignment: .bottom) {
            HomeMapView(model: model) { lotId in
                if model.tap(lotId) { app.open(.detail(lotId: lotId)) }
            } onEntranceTap: { lot, index in
                navigationRequest = NavigationRequest(lot: lot, destination: app.destination?.coordinate, entranceIndex: index)
            }
            // 让地图把内容放在面板上方露出的区域里。
            .safeAreaPadding(.bottom, max(0, expandedHeight - settledOffset - Self.panelCornerRadius))

            VStack(spacing: 0) {
                mapButtons
                resultPanel(showsList: !panelCollapsed || offset < travel)
                    .frame(height: expandedHeight, alignment: .top)
                    .background(alignment: .top) {
                        UnevenRoundedRectangle(topLeadingRadius: Self.panelCornerRadius, topTrailingRadius: Self.panelCornerRadius, style: .continuous)
                            .fill(Theme.background)
                            .shadow(color: .black.opacity(0.12), radius: 6, y: -2)
                            // 盖住屏幕底部的安全区。
                            .padding(.bottom, -60)
                    }
            }
            .offset(y: offset)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
    }

    private func setPanel(collapsed: Bool) {
        withAnimation(Self.panelAnimation) { panelCollapsed = collapsed }
    }

    /// 拖动面板。tapToggles 用于把手：没怎么移动就松手算点击，切换收起/展开。
    private func panelGesture(minimumDistance: CGFloat, tapToggles: Bool) -> some Gesture {
        DragGesture(minimumDistance: minimumDistance, coordinateSpace: .global)
            .updating($panelDrag) { value, state, _ in
                state = value.translation.height
            }
            .onEnded { value in
                if tapToggles, abs(value.translation.height) < 8, abs(value.translation.width) < 8 {
                    setPanel(collapsed: !panelCollapsed)
                } else if value.predictedEndTranslation.height > 60 {
                    setPanel(collapsed: true)
                } else if value.predictedEndTranslation.height < -60 {
                    setPanel(collapsed: false)
                }
            }
    }

    private var mapButtons: some View {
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
            mapToolButton("location", label: "定位到当前位置") {
                Task { await model.locateCurrentDestination(showToast: true, force: true) }
            }
        }
        .padding(10)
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

    // MARK: - 结果面板

    private var panelHandle: some View {
        VStack(spacing: 5) {
            Capsule()
                .fill(Color(.tertiaryLabel))
                .frame(width: 36, height: 5)
            Label(panelCollapsed ? "展开列表" : "收起列表", systemImage: panelCollapsed ? "chevron.up" : "chevron.down")
                .font(.caption.weight(.medium))
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity)
        .padding(.top, 8)
        .padding(.bottom, 6)
        .contentShape(Rectangle())
        .gesture(panelGesture(minimumDistance: 0, tapToggles: true))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(panelCollapsed ? "展开停车场列表" : "收起停车场列表")
        .accessibilityAddTraits(.isButton)
        .accessibilityAction { setPanel(collapsed: !panelCollapsed) }
    }

    /// 收起后仍然可见的部分。
    private var panelTop: some View {
        VStack(spacing: 0) {
            panelHandle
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
            }
            .contentShape(Rectangle())
            .simultaneousGesture(panelGesture(minimumDistance: 10, tapToggles: false))
        }
        .fixedSize(horizontal: false, vertical: true)
        .onGeometryChange(for: CGFloat.self) { proxy in
            proxy.size.height
        } action: { height in
            panelTopHeight = height
        }
    }

    private func resultPanel(showsList: Bool) -> some View {
        VStack(spacing: 0) {
            panelTop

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
                .modifier(PullDownToCollapse { setPanel(collapsed: true) })
                .onChange(of: model.selectedLotId) { _, id in
                    if let id { withAnimation { proxy.scrollTo(id, anchor: .top) } }
                }
            }
            .opacity(showsList ? 1 : 0)
            .allowsHitTesting(showsList)
            .accessibilityHidden(!showsList)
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
                if model.loadFailed {
                    Button("重试") { Task { await model.refresh() } }
                        .buttonStyle(.bordered)
                }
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

/// 列表已经在顶部时继续往下拉，就收起面板。只认手指拖动，不认惯性回弹。
/// iOS 17 没有滚动阶段的接口，仍可以拖把手和排序栏收起。
private struct PullDownToCollapse: ViewModifier {
    var onCollapse: () -> Void
    @State private var dragging = false

    func body(content: Content) -> some View {
        if #available(iOS 18.0, *) {
            content
                .onScrollPhaseChange { _, phase in
                    dragging = phase == .interacting
                }
                .onScrollGeometryChange(for: Bool.self) { geometry in
                    geometry.contentOffset.y + geometry.contentInsets.top < -40
                } action: { _, pulledDown in
                    if pulledDown && dragging { onCollapse() }
                }
        } else {
            content
        }
    }
}
