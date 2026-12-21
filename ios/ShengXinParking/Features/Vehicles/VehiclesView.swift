import ParkingCore
import SwiftUI

/// 我的车辆（pages/vehicles/vehicles.js）：停车费按「当前车辆」的车型计算。
struct VehiclesView: View {
    @Environment(AppModel.self) private var app
    @State private var loading = false
    @State private var editor: PlateEditorTarget?
    @State private var deleting: Vehicle?

    var body: some View {
        Group {
            if !app.isLoggedIn {
                ScrollView {
                    LoginRequiredCard(
                        title: "登录后管理车辆",
                        message: "车辆跟随账号保存，用于区分燃油车和新能源车的停车价格。"
                    ) { app.open(.profile) }
                }
            } else {
                list
            }
        }
        .background(Theme.background)
        .navigationTitle("我的车辆")
        .navigationBarTitleDisplayMode(.inline)
        .task { await reload() }
        .sheet(item: $editor) { target in
            PlateKeyboardSheet(target: target) { await save(target: target, plate: $0) }
                .presentationDetents([.height(460)])
        }
        .alert("删除车辆", isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } })) {
            Button("删除", role: .destructive) {
                if let vehicle = deleting { Task { await remove(vehicle) } }
            }
            Button("取消", role: .cancel) {}
        } message: {
            Text("确定删除 \(deleting?.plateDisplay ?? "") 吗？")
        }
    }

    private var list: some View {
        List {
            Section {
                Text("停车费会按「当前车辆」的车型计算，新能源车常有专属优惠。")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
            if app.vehicles.isEmpty && !loading {
                Section {
                    VStack(spacing: 6) {
                        Text("还没有车辆").font(.headline)
                        Text("添加车牌后，会自动识别燃油车或新能源车并按对应价格计费。")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                            .multilineTextAlignment(.center)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 12)
                }
            }
            Section {
                ForEach(app.vehicles) { vehicle in
                    let isCurrent = vehicle.id == app.currentVehicle?.id
                    Button {
                        guard !isCurrent else { return }
                        app.selectVehicle(vehicle.id)
                        app.showToast("已切换到 \(vehicle.plateDisplay)")
                    } label: {
                        HStack(spacing: 12) {
                            Text(vehicle.plateDisplay)
                                .font(.headline.monospaced())
                                .padding(.horizontal, 10)
                                .padding(.vertical, 6)
                                .foregroundStyle(vehicle.vehicleType == .newEnergy ? Color.black : Color.white)
                                .background(
                                    vehicle.vehicleType == .newEnergy
                                        ? AnyShapeStyle(LinearGradient(colors: [.white, Color(red: 0.55, green: 0.85, blue: 0.6)], startPoint: .top, endPoint: .bottom))
                                        : AnyShapeStyle(Color(red: 0.1, green: 0.3, blue: 0.75)),
                                    in: RoundedRectangle(cornerRadius: 6)
                                )
                            VStack(alignment: .leading, spacing: 2) {
                                Text(vehicle.vehicleType.label).foregroundStyle(.primary)
                                Text(isCurrent ? "当前计费车辆" : "点按设为当前").font(.caption).foregroundStyle(.secondary)
                            }
                            Spacer()
                            Image(systemName: isCurrent ? "checkmark.circle.fill" : "circle")
                                .foregroundStyle(isCurrent ? Theme.brand : Color.secondary)
                        }
                    }
                    .swipeActions {
                        Button("删除", role: .destructive) { deleting = vehicle }
                        Button("编辑") { editor = PlateEditorTarget(vehicle: vehicle) }
                    }
                    .contextMenu {
                        Button("编辑车牌", systemImage: "pencil") { editor = PlateEditorTarget(vehicle: vehicle) }
                        Button("删除车辆", systemImage: "trash", role: .destructive) { deleting = vehicle }
                    }
                }
            }
            Section {
                Button {
                    editor = PlateEditorTarget(vehicle: nil)
                } label: {
                    Label("添加车辆", systemImage: "plus.circle.fill").frame(maxWidth: .infinity)
                }
            }
        }
        .refreshable { await reload() }
        .overlay { if loading && app.vehicles.isEmpty { ProgressView() } }
    }

    private func reload() async {
        loading = true
        if !(await app.refreshVehicles()) { app.showToast("加载车辆失败") }
        loading = false
    }

    /// 返回错误信息；nil 表示成功。
    private func save(target: PlateEditorTarget, plate: String) async -> String? {
        if let message = Plate.validate(plate) { return message }
        let type = Plate.detectType(plate)
        let normalized = Plate.normalize(plate)
        do {
            if let vehicle = target.vehicle {
                _ = try await app.api.updateVehicle(id: vehicle.id, plate: normalized, type: type)
                app.showToast("已保存")
            } else {
                let added = try await app.api.addVehicle(plate: normalized, type: type)
                if app.vehicles.isEmpty { app.selectVehicle(added.id) }
                app.showToast("已添加车辆")
            }
            await app.refreshVehicles()
            return nil
        } catch {
            if (error as? APIError)?.code == "PLATE_DUPLICATED" { return "车牌已存在" }
            return error.isSessionExpired ? "登录已过期，请重新登录" : "保存失败，请检查网络"
        }
    }

    private func remove(_ vehicle: Vehicle) async {
        do {
            try await app.api.deleteVehicle(id: vehicle.id)
            app.replaceVehicles(app.vehicles.filter { $0.id != vehicle.id })
            app.showToast("已删除")
        } catch {
            app.showToast("删除失败，请检查网络")
        }
    }
}

struct PlateEditorTarget: Identifiable {
    let id = UUID()
    var vehicle: Vehicle?
}

/// 车牌键盘：第一格选省份，第二格只能是字母，之后字母数字；8 位自动识别为新能源。
struct PlateKeyboardSheet: View {
    var target: PlateEditorTarget
    var onSave: (String) async -> String?
    @Environment(\.dismiss) private var dismiss
    @State private var editor: PlateEditor
    @State private var saving = false
    @State private var error: String?

    init(target: PlateEditorTarget, onSave: @escaping (String) async -> String?) {
        self.target = target
        self.onSave = onSave
        _editor = State(initialValue: PlateEditor(plate: target.vehicle?.plateNumber ?? ""))
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 14) {
                HStack(spacing: 5) {
                    ForEach(Array(editor.characters.enumerated()), id: \.offset) { index, character in
                        Button { editor.focus(index) } label: {
                            Text(character)
                                .font(.title3.weight(.semibold))
                                .frame(maxWidth: .infinity, minHeight: 44)
                                .background(
                                    RoundedRectangle(cornerRadius: 6)
                                        .strokeBorder(index == editor.activeIndex ? Theme.brand : Color(.separator), lineWidth: index == editor.activeIndex ? 2 : 1)
                                        .background(index == 7 ? Theme.brandSoft : Color(.systemBackground), in: RoundedRectangle(cornerRadius: 6))
                                )
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(index == 7 ? "新能源位" : "第 \(index + 1) 位")
                    }
                }
                HStack {
                    Label("自动识别车型优惠", systemImage: "checkmark").font(.caption).foregroundStyle(Theme.brand)
                    Spacer()
                    Text("已识别 \(editor.vehicleType.label)").font(.caption).foregroundStyle(.secondary)
                }
                if let error {
                    Text(error).font(.footnote).foregroundStyle(Theme.danger)
                }
                keyboard
                Button {
                    Task {
                        saving = true
                        error = await onSave(editor.plate)
                        saving = false
                        if error == nil { dismiss() }
                    }
                } label: {
                    HStack {
                        if saving { ProgressView() }
                        Text(target.vehicle == nil ? "确定" : "保存")
                    }
                    .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .tint(Theme.brand)
                .controlSize(.large)
                .disabled(saving)
            }
            .padding()
            .navigationTitle(target.vehicle == nil ? "添加车辆" : "编辑车牌号")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                }
            }
        }
    }

    private var keyboard: some View {
        let rows: [[String]]
        if editor.isProvinceMode {
            rows = Plate.provinceKeys
        } else if editor.activeIndex == 1 {
            rows = Plate.firstLetterKeys
        } else {
            rows = Plate.letterKeys
        }
        return VStack(spacing: 6) {
            ForEach(Array(rows.enumerated()), id: \.offset) { _, row in
                HStack(spacing: 5) {
                    ForEach(row, id: \.self) { key in
                        keyButton(key) { editor.tap(key) }
                    }
                }
            }
            HStack {
                Spacer()
                keyButton("删除", wide: true) { editor.deleteBackward() }
            }
        }
    }

    private func keyButton(_ title: String, wide: Bool = false, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.body.weight(.medium))
                .frame(maxWidth: wide ? 80 : .infinity, minHeight: 38)
                .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 6))
        }
        .buttonStyle(.plain)
    }
}
