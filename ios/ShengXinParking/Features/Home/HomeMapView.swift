import MapKit
import ParkingCore
import SwiftUI

/// 首页地图：目的地、前 12 个停车场的价格气泡；选中停车场时画出范围、标出出入口。
struct HomeMapView: View {
    @Bindable var model: HomeModel
    var onLotTap: (String) -> Void
    var onEntranceTap: (ParkingLot, Int) -> Void

    var body: some View {
        Map(position: $model.cameraPosition) {
            UserAnnotation()

            if let destination = model.destination {
                Annotation("", coordinate: destination.coordinate.clCoordinate, anchor: .bottom) {
                    MapBubble(text: destination.isCurrentLocation ? "目的地" : destination.name, background: Color(red: 0.09, green: 0.125, blue: 0.118))
                }
            }

            if let selected = model.selectedLot {
                if !selected.lot.area.isEmpty {
                    MapPolygon(coordinates: selected.lot.area.map(\.clCoordinate))
                        .foregroundStyle(Theme.brand.opacity(0.15))
                        .stroke(Theme.brand, lineWidth: 2)
                }
                ForEach(Array(selected.lot.entrances.enumerated()), id: \.offset) { index, entrance in
                    Annotation("", coordinate: entrance.coordinate.clCoordinate, anchor: .bottom) {
                        EntranceMarker(entrance: entrance, recommended: index == selected.recommendedEntranceIndex)
                            .onTapGesture { onEntranceTap(selected.lot, index) }
                            .accessibilityLabel("导航到\(Entrances.label(entrance, index: index))")
                    }
                }
            }

            ForEach(model.mapLots) { item in
                if let location = item.lot.location {
                    let selected = item.id == model.selectedLotId
                    let highlight = selected || (model.selectedLotId == nil && item.isBest)
                    Annotation("", coordinate: location.clCoordinate, anchor: .bottom) {
                        MapBubble(
                            text: item.priceBubbleText,
                            foreground: highlight ? .white : .primary,
                            background: highlight ? Theme.brand : Color(.systemBackground),
                            border: highlight ? nil : Color(.separator),
                            emphasized: highlight
                        )
                        .onTapGesture { onLotTap(item.id) }
                        .accessibilityLabel("\(item.lot.name)，\(item.feeText)")
                    }
                }
            }
        }
        .mapControls {
            MapCompass()
            MapScaleView()
        }
    }
}
