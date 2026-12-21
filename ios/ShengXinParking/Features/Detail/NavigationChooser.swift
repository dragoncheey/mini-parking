import ParkingCore
import SwiftUI
import UIKit

/// 一次导航请求：去停车场（选能进车的口）或直接去某个出入口。
struct NavigationRequest: Identifiable {
    let id = UUID()
    var lot: ParkingLot
    var destination: Coordinate?
    var entranceIndex: Int?
}

/// 先选去哪个口（有推荐口时排第一），再选用哪个地图 App。只装了 Apple 地图时直接打开。
private struct NavigationChooser: ViewModifier {
    @Binding var request: NavigationRequest?
    @Environment(AppModel.self) private var app
    @State private var targets: [NavigationTarget] = []
    @State private var lot: ParkingLot?
    @State private var showTargets = false
    @State private var chosen: NavigationTarget?
    @State private var showApps = false

    func body(content: Content) -> some View {
        content
            .onChange(of: request?.id) { _, _ in start() }
            .confirmationDialog("导航去哪个口", isPresented: $showTargets, titleVisibility: .visible) {
                ForEach(targets, id: \.self) { target in
                    Button(target.title) { choose(target, afterDialog: true) }
                }
                if let lot {
                    Button("复制坐标") {
                        UIPasteboard.general.string = Navigation.copiedText(for: lot)
                        app.showToast("已复制坐标")
                    }
                }
                Button("取消", role: .cancel) {}
            }
            .confirmationDialog("用哪个地图导航", isPresented: $showApps, titleVisibility: .visible) {
                ForEach(MapApp.installed) { mapApp in
                    Button(mapApp.name) {
                        if let chosen { mapApp.open(chosen) }
                    }
                }
                Button("取消", role: .cancel) {}
            }
    }

    private func start() {
        guard let request else { return }
        defer { self.request = nil }
        guard request.lot.hasLocation else {
            app.showToast("缺少坐标")
            return
        }
        lot = request.lot
        if let index = request.entranceIndex, let target = Navigation.target(for: request.lot, entranceIndex: index) {
            choose(target, afterDialog: false)
            return
        }
        targets = Navigation.targets(for: request.lot, destination: request.destination)
        if targets.count == 1 {
            // 只有一个去处（没有标出入口，或只有一个能进车的口）：不用再选。
            choose(targets[0], afterDialog: false)
        } else {
            showTargets = true
        }
    }

    private func choose(_ target: NavigationTarget, afterDialog: Bool) {
        chosen = target
        let apps = MapApp.installed
        if apps.count == 1 {
            apps[0].open(target)
            return
        }
        guard afterDialog else {
            showApps = true
            return
        }
        // 等上一个选择框收起再弹下一个。
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(350))
            showApps = true
        }
    }
}

extension View {
    func navigationChooser(_ request: Binding<NavigationRequest?>) -> some View {
        modifier(NavigationChooser(request: request))
    }
}
