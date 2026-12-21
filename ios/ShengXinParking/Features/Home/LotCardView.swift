import ParkingCore
import SwiftUI

/// 推荐列表里的一张停车场卡片。
struct LotCardView: View {
    var item: Recommendation
    var durationText: String
    var isSelected: Bool
    var onTap: () -> Void
    var onDetail: () -> Void
    var onNavigate: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .top, spacing: 10) {
                Text(item.isBest ? "荐" : "\(item.rank)")
                    .font(.footnote.weight(.bold))
                    .frame(width: 26, height: 26)
                    .foregroundStyle(item.isBest ? Color.white : Color.secondary)
                    .background(item.isBest ? Theme.brand : Color(.tertiarySystemFill), in: Circle())

                VStack(alignment: .leading, spacing: 3) {
                    Text(item.lot.name).font(.headline).lineLimit(2)
                    Text("\(item.parkingTypeText) · 到目的地\(item.walkSummaryText)")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    if !item.routeHintText.isEmpty {
                        Text(item.routeHintText).font(.caption).foregroundStyle(Theme.brand)
                    }
                }
                Spacer(minLength: 4)
                VStack(alignment: .trailing, spacing: 2) {
                    Text(item.feeText)
                        .font(.title3.weight(.bold))
                        .foregroundStyle(!item.priceKnown ? Theme.warn : (item.fee == 0 ? Theme.brand : .primary))
                    if item.priceKnown {
                        Text("停 \(durationText)").font(.caption2).foregroundStyle(.secondary)
                    }
                }
            }

            HStack(alignment: .center) {
                FlowTags(tags: item.tags, trailing: "可信度 \(JS.string(item.lot.confidence))")
                Spacer(minLength: 6)
                Button("详情", action: onDetail)
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                Button("导航", action: onNavigate)
                    .buttonStyle(.borderedProminent)
                    .tint(Theme.brand)
                    .controlSize(.small)
            }
        }
        .card(selected: isSelected)
        .contentShape(Rectangle())
        .onTapGesture(perform: onTap)
        .accessibilityElement(children: .contain)
        .accessibilityHint(isSelected ? "再点一次查看详情" : "在地图上查看范围和出入口")
    }
}

/// 一行放不下时自动换行的标签。
struct FlowTags: View {
    var tags: [String]
    var trailing: String

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 4) { content }
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 4) { ForEach(tags, id: \.self) { TagView(text: $0) } }
                Text(trailing).font(.caption2).foregroundStyle(.secondary)
            }
        }
    }

    @ViewBuilder private var content: some View {
        ForEach(tags, id: \.self) { TagView(text: $0) }
        Text(trailing).font(.caption2).foregroundStyle(.secondary)
    }
}
