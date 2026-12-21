import SwiftUI

/// 自定义停车时长：天 / 时 / 分（最长 7 天 23 时 59 分）。
struct DurationPickerSheet: View {
    var onDone: (Double) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var days: Int
    @State private var hours: Int
    @State private var minutes: Int

    init(minutes total: Double, onDone: @escaping (Double) -> Void) {
        self.onDone = onDone
        let value = Int(total)
        _days = State(initialValue: value / 1440)
        _hours = State(initialValue: (value % 1440) / 60)
        _minutes = State(initialValue: value % 60)
    }

    var body: some View {
        NavigationStack {
            HStack(spacing: 0) {
                wheel($days, range: 0...7, unit: "天")
                wheel($hours, range: 0...23, unit: "时")
                wheel($minutes, range: 0...59, unit: "分")
            }
            .padding(.horizontal)
            .navigationTitle("停多久")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("确定") {
                        onDone(Double(max(1, days * 1440 + hours * 60 + minutes)))
                        dismiss()
                    }
                }
            }
        }
    }

    private func wheel(_ value: Binding<Int>, range: ClosedRange<Int>, unit: String) -> some View {
        Picker(unit, selection: value) {
            ForEach(Array(range), id: \.self) { number in
                Text(unit == "天" ? "\(number) \(unit)" : String(format: "%02d \(unit)", number)).tag(number)
            }
        }
        .pickerStyle(.wheel)
        .frame(maxWidth: .infinity)
    }
}
