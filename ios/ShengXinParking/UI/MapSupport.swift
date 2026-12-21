import MapKit
import ParkingCore
import SwiftUI

enum MapFraming {
    /// 把一组点放进视野，四周留边。点太少（只有一个）时给一个最小范围。
    static func position(for points: [Coordinate], padding: Double = 0.25, minimumMeters: Double = 400) -> MapCameraPosition? {
        let valid = points.filter(\.isValid)
        guard !valid.isEmpty else { return nil }
        let mapPoints = valid.map { MKMapPoint($0.clCoordinate) }
        var rect = MKMapRect.null
        for point in mapPoints {
            rect = rect.union(MKMapRect(origin: point, size: MKMapSize(width: 0, height: 0)))
        }
        let metersPerPoint = MKMetersPerMapPointAtLatitude(valid[0].latitude)
        let minimumSide = minimumMeters / metersPerPoint
        if rect.size.width < minimumSide || rect.size.height < minimumSide {
            let center = MKMapPoint(x: rect.midX, y: rect.midY)
            let width = max(rect.size.width, minimumSide)
            let height = max(rect.size.height, minimumSide)
            rect = MKMapRect(x: center.x - width / 2, y: center.y - height / 2, width: width, height: height)
        }
        let insetX = -rect.size.width * padding
        let insetY = -rect.size.height * padding
        return .rect(rect.insetBy(dx: insetX, dy: insetY))
    }
}

/// 地图上的气泡标记（价格、目的地、出入口）。
struct MapBubble: View {
    var text: String
    var foreground: Color = .white
    var background: Color = Theme.brand
    var border: Color? = nil
    var emphasized = false

    var body: some View {
        VStack(spacing: 0) {
            Text(text)
                .font(emphasized ? .subheadline.weight(.bold) : .caption.weight(.semibold))
                .lineLimit(1)
                .padding(.horizontal, 8)
                .padding(.vertical, 4)
                .foregroundStyle(foreground)
                .background(background, in: Capsule())
                .overlay {
                    if let border { Capsule().strokeBorder(border, lineWidth: 1) }
                }
            Triangle()
                .fill(border ?? background)
                .frame(width: 10, height: 6)
        }
        .shadow(color: .black.opacity(0.15), radius: 2, y: 1)
    }
}

struct Triangle: Shape {
    func path(in rect: CGRect) -> Path {
        var path = Path()
        path.move(to: CGPoint(x: rect.minX, y: rect.minY))
        path.addLine(to: CGPoint(x: rect.maxX, y: rect.minY))
        path.addLine(to: CGPoint(x: rect.midX, y: rect.maxY))
        path.closeSubpath()
        return path
    }
}

extension EntranceKind {
    var color: Color {
        switch self {
        case .exit: return Theme.exitColor
        case .entrance, .both: return Theme.entranceColor
        }
    }
}

/// 出入口标记：推荐的口用主色并加「荐·」。
struct EntranceMarker: View {
    var entrance: Entrance
    var recommended: Bool

    var body: some View {
        MapBubble(
            text: Entrances.markerText(entrance, recommended: recommended),
            background: recommended ? Theme.brand : entrance.kind.color
        )
    }
}
