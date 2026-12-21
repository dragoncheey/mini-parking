import MapKit
import ParkingCore
import SwiftUI

/// 选地点（对应小程序的 wx.chooseLocation）：搜索地名，或拖动地图让中心点对准位置。
/// onPick(nil) 表示「用当前位置」。
struct DestinationPickerView: View {
    var title: String
    var initialCenter: Coordinate?
    var allowCurrentLocation: Bool
    var onPick: (PickedPlace?) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var search = PlaceSearch()
    @State private var position: MapCameraPosition = .automatic
    @State private var center: Coordinate?
    @State private var centerName = ""
    @State private var centerAddress = ""
    @State private var resolving = false
    @State private var geocodeTask: Task<Void, Never>?

    var body: some View {
        NavigationStack {
            Group {
                if search.query.trimmingCharacters(in: .whitespaces).isEmpty {
                    mapPicker
                } else {
                    suggestionList
                }
            }
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
            .searchable(text: $search.query, placement: .navigationBarDrawer(displayMode: .always), prompt: "搜索地点、小区、商场")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                }
            }
        }
        .onAppear {
            let start = initialCenter ?? Coordinate(latitude: AppConfig.fallbackCenter.latitude, longitude: AppConfig.fallbackCenter.longitude)
            search.setRegion(center: start)
            position = .region(MKCoordinateRegion(center: start.clCoordinate, latitudinalMeters: 800, longitudinalMeters: 800))
            if center == nil {
                center = start
                reverseGeocode(start)
            }
        }
    }

    private var suggestionList: some View {
        List(search.completions, id: \.self) { completion in
            Button {
                Task {
                    if let place = await search.resolve(completion) {
                        onPick(place)
                        dismiss()
                    }
                }
            } label: {
                VStack(alignment: .leading, spacing: 2) {
                    Text(completion.title).foregroundStyle(.primary)
                    if !completion.subtitle.isEmpty {
                        Text(completion.subtitle).font(.caption).foregroundStyle(.secondary)
                    }
                }
            }
        }
        .listStyle(.plain)
        .overlay {
            if search.isSearching { ProgressView() }
        }
    }

    private var mapPicker: some View {
        ZStack(alignment: .bottom) {
            Map(position: $position) {
                UserAnnotation()
            }
            .onMapCameraChange(frequency: .onEnd) { context in
                let coordinate = Coordinate(context.region.center)
                center = coordinate
                reverseGeocode(coordinate)
            }
            .overlay {
                Image(systemName: "mappin")
                    .font(.system(size: 34, weight: .bold))
                    .foregroundStyle(Theme.danger)
                    .offset(y: -17)
                    .allowsHitTesting(false)
            }

            VStack(alignment: .leading, spacing: 10) {
                Text("拖动地图，让大头针对准位置")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                VStack(alignment: .leading, spacing: 2) {
                    Text(resolving ? "正在获取地址…" : (centerName.isEmpty ? "地图中心" : centerName))
                        .font(.headline)
                    if !centerAddress.isEmpty {
                        Text(centerAddress).font(.subheadline).foregroundStyle(.secondary)
                    }
                }
                HStack {
                    if allowCurrentLocation {
                        Button {
                            onPick(nil)
                            dismiss()
                        } label: {
                            Label("用当前位置", systemImage: "location.fill")
                        }
                        .buttonStyle(.bordered)
                    }
                    Spacer()
                    Button("选这里") {
                        guard let center else { return }
                        onPick(PickedPlace(name: centerName, address: centerAddress, coordinate: center))
                        dismiss()
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(Theme.brand)
                    .disabled(center == nil)
                }
            }
            .padding()
            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 16))
            .padding()
        }
    }

    private func reverseGeocode(_ coordinate: Coordinate) {
        geocodeTask?.cancel()
        resolving = true
        geocodeTask = Task {
            try? await Task.sleep(for: .milliseconds(300))
            guard !Task.isCancelled else { return }
            let result = await PlaceSearch.reverseGeocode(coordinate)
            guard !Task.isCancelled else { return }
            centerName = result?.name ?? ""
            centerAddress = result?.address ?? ""
            resolving = false
        }
    }
}
