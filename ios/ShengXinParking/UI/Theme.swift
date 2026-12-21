import SwiftUI

/// 沿用小程序的配色：主色深绿 #1a7f64，警示色赭红 #9b4e34。
enum Theme {
    static let brand = Color("BrandGreen")
    static let brandSoft = Color(red: 0.886, green: 0.949, blue: 0.925)
    static let warn = Color(red: 0.608, green: 0.306, blue: 0.204)
    static let warnSoft = Color(red: 0.984, green: 0.925, blue: 0.898)
    static let danger = Color(red: 0.831, green: 0.220, blue: 0.051)
    static let exitColor = Color(red: 0.608, green: 0.306, blue: 0.204)
    static let entranceColor = Color(red: 0.184, green: 0.435, blue: 0.698)
    static let background = Color(.systemGroupedBackground)
    static let card = Color(.secondarySystemGroupedBackground)

    static func color(hex: String) -> Color {
        let value = hex.trimmingCharacters(in: CharacterSet(charactersIn: "#"))
        guard value.count == 6, let number = UInt64(value, radix: 16) else { return brand }
        return Color(
            red: Double((number >> 16) & 0xff) / 255,
            green: Double((number >> 8) & 0xff) / 255,
            blue: Double(number & 0xff) / 255
        )
    }
}

struct CardBackground: ViewModifier {
    var selected = false

    func body(content: Content) -> some View {
        content
            .padding(14)
            .background(Theme.card, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .strokeBorder(selected ? Theme.brand : .clear, lineWidth: 2)
            }
    }
}

extension View {
    func card(selected: Bool = false) -> some View {
        modifier(CardBackground(selected: selected))
    }
}

/// 可选中的胶囊按钮（停车时长、排序、计费方式）。
struct ChipButton: View {
    var title: String
    var isOn: Bool
    var action: () -> Void

    var body: some View {
        Button(action: action) {
            Text(title)
                .font(.subheadline.weight(isOn ? .semibold : .regular))
                .padding(.horizontal, 12)
                .padding(.vertical, 6)
                .foregroundStyle(isOn ? Color.white : Color.primary)
                .background(isOn ? Theme.brand : Color(.tertiarySystemFill), in: Capsule())
        }
        .buttonStyle(.plain)
    }
}
