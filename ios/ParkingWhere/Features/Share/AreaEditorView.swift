import MapKit
import ParkingCore
import SwiftUI

/// 在地图上圈停车场范围、标出入口（pages/area/area.js）。出入口的名称、备注回到表单里填。
struct AreaEditorView: View {
    enum Mode: String, CaseIterable {
        case area = "圈范围"
        case entrance = "标出入口"
    }

    enum Move: Equatable {
        case vertex(Int)
        case entrance(Int)
    }

    let center: Coordinate
    var onDone: ([Coordinate], [Entrance]) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var area: [Coordinate]
    @State private var entrances: [Entrance]
    @State private var mode: Mode
    @State private var satellite = true
    @State private var position: MapCameraPosition
    @State private var pendingMove: Move?
    @State private var pendingEntrancePoint: Coordinate?
    @State private var vertexMenu: Int?
    @State private var entranceMenu: Int?
    @State private var kindChangeIndex: Int?
    @State private var confirmClear = false
    @State private var invalidMessage: String?
    @State private var message: ToastMessage?
    @State private var lastAnnotationTap = Date.distantPast

    init(center: Coordinate, area: [Coordinate], entrances: [Entrance], onDone: @escaping ([Coordinate], [Entrance]) -> Void) {
        self.center = center
        self.onDone = onDone
        let normalizedArea = Area.normalize(area)
        let normalizedEntrances = Entrances.normalize(entrances)
        _area = State(initialValue: normalizedArea)
        _entrances = State(initialValue: normalizedEntrances)
        // 已经圈过范围就直接进「标出入口」，否则先圈范围。
        _mode = State(initialValue: normalizedArea.isEmpty ? .area : .entrance)
        let focus = Area.focusPoints(location: center, area: normalizedArea, entrances: normalizedEntrances.map(\.coordinate))
        _position = State(initialValue: MapFraming.position(for: focus, padding: 0.4, minimumMeters: 200) ?? .automatic)
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                VStack(spacing: 8) {
                    Picker("模式", selection: $mode) {
                        ForEach(Mode.allCases, id: \.self) { mode in
                            Text(label(for: mode)).tag(mode)
                        }
                    }
                    .pickerStyle(.segmented)
                    .onChange(of: mode) { _, _ in pendingMove = nil }
                    Text(hintText)
                        .font(.footnote)
                        .foregroundStyle(pendingMove == nil ? Color.secondary : Theme.danger)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .padding()

                mapView

                HStack {
                    if pendingMove != nil {
                        Button("取消移动") { pendingMove = nil }
                    } else {
                        Button("撤销", action: undo)
                            .disabled(mode == .area ? area.isEmpty : entrances.isEmpty)
                        if mode == .area {
                            Button("清空范围", role: .destructive) { confirmClear = true }
                                .disabled(area.isEmpty)
                        }
                    }
                    Spacer()
                    Button(satellite ? "标准地图" : "卫星图") { satellite.toggle() }
                }
                .buttonStyle(.bordered)
                .padding()
            }
            .navigationTitle("范围和出入口")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成", action: finish).fontWeight(.semibold)
                }
            }
            .confirmationDialog("这是什么口？", isPresented: Binding(get: { pendingEntrancePoint != nil }, set: { if !$0 { pendingEntrancePoint = nil } }), titleVisibility: .visible) {
                ForEach(EntranceKind.allCases, id: \.self) { kind in
                    Button(kind.label) {
                        if let point = pendingEntrancePoint {
                            entrances.append(Entrance(kind: kind, latitude: point.latitude, longitude: point.longitude))
                        }
                        pendingEntrancePoint = nil
                    }
                }
                Button("取消", role: .cancel) { pendingEntrancePoint = nil }
            }
            .confirmationDialog("第 \((vertexMenu ?? 0) + 1) 个点", isPresented: Binding(get: { vertexMenu != nil }, set: { if !$0 { vertexMenu = nil } }), titleVisibility: .visible) {
                Button("移动这个点") { if let index = vertexMenu { pendingMove = .vertex(index) } }
                Button("删除这个点", role: .destructive) {
                    if let index = vertexMenu, area.indices.contains(index) { area.remove(at: index) }
                }
                Button("取消", role: .cancel) {}
            }
            .confirmationDialog(entranceMenuTitle, isPresented: Binding(get: { entranceMenu != nil }, set: { if !$0 { entranceMenu = nil } }), titleVisibility: .visible) {
                Button("修改类型") {
                    let index = entranceMenu
                    Task { @MainActor in
                        try? await Task.sleep(for: .milliseconds(350))
                        kindChangeIndex = index
                    }
                }
                Button("移动位置") { if let index = entranceMenu { pendingMove = .entrance(index) } }
                Button("删除这个出入口", role: .destructive) {
                    if let index = entranceMenu, entrances.indices.contains(index) { entrances.remove(at: index) }
                }
                Button("取消", role: .cancel) {}
            }
            .confirmationDialog("改成", isPresented: Binding(get: { kindChangeIndex != nil }, set: { if !$0 { kindChangeIndex = nil } }), titleVisibility: .visible) {
                ForEach(EntranceKind.allCases, id: \.self) { kind in
                    Button(kind.label) {
                        if let index = kindChangeIndex, entrances.indices.contains(index) { entrances[index].kind = kind }
                    }
                }
                Button("取消", role: .cancel) {}
            }
            .alert("清空范围", isPresented: $confirmClear) {
                Button("清空", role: .destructive) {
                    area = []
                    pendingMove = nil
                }
                Button("取消", role: .cancel) {}
            } message: {
                Text("确定清空已经圈的范围吗？出入口不受影响。")
            }
            .alert("范围还不能保存", isPresented: Binding(get: { invalidMessage != nil }, set: { if !$0 { invalidMessage = nil } })) {
                Button("知道了", role: .cancel) {}
            } message: {
                Text("\(invalidMessage ?? "")。可以继续调整，或点「清空范围」不圈范围。")
            }
            .toast($message)
        }
    }

    // MARK: - 地图

    private var mapView: some View {
        MapReader { proxy in
            Map(position: $position) {
                UserAnnotation()
                if area.count >= Area.minPoints {
                    MapPolygon(coordinates: area.map(\.clCoordinate))
                        .foregroundStyle(Theme.brand.opacity(0.18))
                        .stroke(Theme.brand, lineWidth: 2)
                } else if area.count == 2 {
                    // 还不够 3 个点时先用虚线连起来，看得出画到哪了。
                    MapPolyline(coordinates: area.map(\.clCoordinate))
                        .stroke(Theme.brand, style: StrokeStyle(lineWidth: 3, dash: [6, 4]))
                }

                Annotation("", coordinate: center.clCoordinate, anchor: .bottom) {
                    MapBubble(text: "停车场位置", background: Color(red: 0.09, green: 0.125, blue: 0.118))
                        .allowsHitTesting(false)
                }

                if mode == .area {
                    ForEach(Array(area.enumerated()), id: \.offset) { index, point in
                        Annotation("", coordinate: point.clCoordinate) {
                            Text("\(index + 1)")
                                .font(.caption2.weight(.bold))
                                .foregroundStyle(.white)
                                .frame(width: 24, height: 24)
                                .background(pendingMove == .vertex(index) ? Theme.danger : Theme.brand, in: Circle())
                                .overlay(Circle().strokeBorder(.white, lineWidth: 2))
                                .onTapGesture {
                                    lastAnnotationTap = Date()
                                    vertexMenu = index
                                }
                                .accessibilityLabel("第 \(index + 1) 个点")
                                .accessibilityAddTraits(.isButton)
                        }
                    }
                }

                ForEach(Array(entrances.enumerated()), id: \.offset) { index, entrance in
                    Annotation("", coordinate: entrance.coordinate.clCoordinate, anchor: .bottom) {
                        MapBubble(
                            text: Entrances.markerText(entrance, recommended: false),
                            background: pendingMove == .entrance(index) ? Theme.danger : entrance.kind.color
                        )
                        .onTapGesture {
                            lastAnnotationTap = Date()
                            entranceMenu = index
                        }
                        .accessibilityLabel(Entrances.label(entrance, index: index))
                        .accessibilityAddTraits(.isButton)
                    }
                }
            }
            .mapStyle(satellite ? .hybrid : .standard)
            .onTapGesture { screenPoint in
                // 点在已有标记上时交给标记自己处理（弹菜单），不要再往地图上加点。
                guard Date().timeIntervalSince(lastAnnotationTap) > 0.4,
                      !hitsMarker(screenPoint, proxy: proxy),
                      let coordinate = proxy.convert(screenPoint, from: .local) else { return }
                handleTap(Coordinate(coordinate))
            }
        }
    }

    /// 点击位置是否落在某个标记上：范围点是以坐标为中心的小圆，出入口气泡在坐标上方。
    private func hitsMarker(_ point: CGPoint, proxy: MapProxy) -> Bool {
        if mode == .area {
            for vertex in area {
                if let p = proxy.convert(vertex.clCoordinate, to: .local), hypot(p.x - point.x, p.y - point.y) < 18 {
                    return true
                }
            }
        }
        for entrance in entrances {
            if let p = proxy.convert(entrance.coordinate.clCoordinate, to: .local),
               abs(p.x - point.x) < 44, point.y <= p.y + 4, point.y >= p.y - 34 {
                return true
            }
        }
        return false
    }

    // MARK: - 编辑

    private func label(for mode: Mode) -> String {
        let count = mode == .area ? area.count : entrances.count
        return count > 0 ? "\(mode.rawValue) \(count)" : mode.rawValue
    }

    private var entranceMenuTitle: String {
        guard let index = entranceMenu, entrances.indices.contains(index) else { return "" }
        return Entrances.label(entrances[index], index: index)
    }

    private var hintText: String {
        if let pendingMove {
            switch pendingMove {
            case .vertex(let index): return "点地图，把第 \(index + 1) 个点移到新位置"
            case .entrance: return "点地图，把选中的出入口移到新位置"
            }
        }
        if mode == .entrance {
            return entrances.isEmpty
                ? "在地图上点入口、出口的位置（车辆进出的口）"
                : "已标 \(entrances.count) 个出入口。点地图继续添加，点已有的可修改"
        }
        if area.isEmpty { return "沿停车场边界（比如小区围墙）依次点拐角，至少 3 个点" }
        if area.count < Area.minPoints { return "已点 \(area.count) 个，至少 \(Area.minPoints) 个点" }
        return "已圈 \(area.count) 个点，\(Area.formatSize(Area.squareMeters(area)))。点数字可移动或删除"
    }

    private func isNearCenter(_ point: Coordinate) -> Bool {
        guard let distance = Geo.distanceMeters(center, point), distance > Entrances.maxDistanceMeters else { return true }
        message = ToastMessage(text: "离停车场位置约 \(Geo.formatDistance(distance))，请在 \(JS.string(Entrances.maxDistanceMeters / 1000)) 公里内")
        return false
    }

    private func roundedPoint(_ point: Coordinate) -> Coordinate {
        Coordinate(latitude: (point.latitude * 1e6).rounded() / 1e6, longitude: (point.longitude * 1e6).rounded() / 1e6)
    }

    private func handleTap(_ rawPoint: Coordinate) {
        let point = roundedPoint(rawPoint)
        guard isNearCenter(point) else { return }
        if let move = pendingMove {
            switch move {
            case .vertex(let index) where area.indices.contains(index):
                area[index] = point
            case .entrance(let index) where entrances.indices.contains(index):
                entrances[index].latitude = point.latitude
                entrances[index].longitude = point.longitude
            default:
                break
            }
            pendingMove = nil
            return
        }

        if mode == .area {
            guard area.count < Area.maxPoints else {
                message = ToastMessage(text: "范围最多 \(Area.maxPoints) 个点")
                return
            }
            area.append(point)
            if Area.isSelfIntersecting(area) {
                message = ToastMessage(text: "边交叉了，可以撤销后沿边界按顺序点")
            }
            return
        }

        guard entrances.count < Entrances.maxCount else {
            message = ToastMessage(text: "最多 \(Entrances.maxCount) 个出入口")
            return
        }
        pendingEntrancePoint = point
    }

    private func undo() {
        if mode == .area {
            if !area.isEmpty { area.removeLast() }
        } else if !entrances.isEmpty {
            entrances.removeLast()
        }
    }

    private func finish() {
        if let error = Area.validate(center: center, area) {
            invalidMessage = error
            return
        }
        onDone(Area.normalize(area), Entrances.normalize(entrances))
        dismiss()
    }
}
