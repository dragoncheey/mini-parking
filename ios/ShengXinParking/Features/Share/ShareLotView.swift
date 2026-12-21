import ParkingCore
import PhotosUI
import SwiftUI

struct ShareLotView: View {
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    @State private var model: ShareLotModel
    @State private var showPhotoSource = false
    @State private var showCamera = false
    @State private var showLibrary = false
    @State private var libraryItems: [PhotosPickerItem] = []
    @State private var showLocationPicker = false
    @State private var showCoordinates = false
    @State private var showAreaEditor = false
    @State private var showMore = false
    @State private var viewerIndex: Int?

    init(editLotId: String?, app: AppModel) {
        _model = State(initialValue: ShareLotModel(editLotId: editLotId, app: app))
    }

    var body: some View {
        Group {
            if !app.isLoggedIn {
                ScrollView {
                    LoginRequiredCard(
                        title: "登录后才能分享",
                        message: "分享的停车场会显示你的头像作为来源，之后也只有你能修改。"
                    ) { app.open(.profile) }
                }
            } else if let reason = model.blockedReason {
                ContentUnavailableView(reason, systemImage: "lock")
            } else if model.loading {
                ProgressView("加载中…")
            } else {
                form
            }
        }
        .background(Theme.background)
        .navigationTitle(model.title)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if app.isLoggedIn && model.blockedReason == nil {
                ToolbarItem(placement: .confirmationAction) {
                    if model.saving {
                        ProgressView()
                    } else {
                        Button(model.saveTitle) {
                            Task { if await model.save() { dismiss() } }
                        }
                        .fontWeight(.semibold)
                    }
                }
            }
        }
        .task { await model.load() }
        .confirmationDialog("添加现场照片", isPresented: $showPhotoSource) {
            if CameraPicker.isAvailable {
                Button("拍照") { showCamera = true }
            }
            Button("从相册选择") { showLibrary = true }
            Button("取消", role: .cancel) {}
        }
        .fullScreenCover(isPresented: $showCamera) {
            CameraPicker { image in Task { await model.addImages([image]) } }
                .ignoresSafeArea()
        }
        .photosPicker(
            isPresented: $showLibrary,
            selection: $libraryItems,
            maxSelectionCount: max(1, AppConfig.maxEvidencePhotos - model.photos.count),
            matching: .images
        )
        .onChange(of: libraryItems) { _, items in
            guard !items.isEmpty else { return }
            libraryItems = []
            Task {
                var images: [UIImage] = []
                for item in items {
                    if let data = try? await item.loadTransferable(type: Data.self), let image = UIImage(data: data) {
                        images.append(image)
                    }
                }
                await model.addImages(images)
            }
        }
        .sheet(isPresented: $showLocationPicker) {
            DestinationPickerView(
                title: "停车场在哪",
                initialCenter: model.form.center ?? app.userLocation ?? app.destination?.coordinate,
                allowCurrentLocation: true
            ) { picked in
                if let picked {
                    model.applyPicked(picked)
                } else {
                    Task { await model.useCurrentLocation() }
                }
            }
        }
        .fullScreenCover(isPresented: $showAreaEditor) {
            if let center = model.form.center {
                AreaEditorView(center: center, area: model.form.area, entrances: model.form.entrances) { area, entrances in
                    model.form.area = area
                    // 名称、备注在表单里填；编辑器只改位置和类型。
                    model.form.entrances = entrances
                }
            }
        }
        .fullScreenCover(item: Binding(get: { viewerIndex.map(IndexBox.init) }, set: { viewerIndex = $0?.value })) { box in
            PhotoViewer(urls: model.photos.compactMap { $0.photo?.displayURL }, index: box.value)
        }
    }

    private struct IndexBox: Identifiable {
        var value: Int
        var id: Int { value }
    }

    // MARK: - 表单

    private var form: some View {
        Form {
            Section {
                Text(model.intro).font(.footnote).foregroundStyle(.secondary)
            }
            photoSection
            locationSection
            pricingSection
            moreSection
        }
        .scrollDismissesKeyboard(.interactively)
    }

    private func stepHeader(_ number: Int, _ title: String, optional: Bool = false) -> some View {
        HStack {
            Text("\(number)").font(.caption.weight(.bold)).foregroundStyle(.white)
                .frame(width: 20, height: 20).background(Theme.brand, in: Circle())
            Text(title).font(.subheadline.weight(.semibold)).foregroundStyle(.primary)
            if optional { Text("可跳过").font(.caption).foregroundStyle(.secondary) }
        }
        .textCase(nil)
    }

    private var photoSection: some View {
        Section {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 10) {
                    ForEach(Array(model.photos.enumerated()), id: \.element.id) { offset, item in
                        photoThumb(item, offset: offset)
                    }
                    if model.canAddPhotos {
                        Button { showPhotoSource = true } label: {
                            VStack(spacing: 4) {
                                Image(systemName: "camera").font(.title3)
                                Text(model.photos.isEmpty ? "拍照/相册" : "再拍一张").font(.caption)
                            }
                            .frame(width: 84, height: 84)
                            .foregroundStyle(Theme.brand)
                            .background(Theme.brandSoft, in: RoundedRectangle(cornerRadius: 10))
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.vertical, 4)
            }
            if !model.photos.isEmpty {
                Button {
                    Task { await model.recognize() }
                } label: {
                    HStack {
                        if model.isRecognizing { ProgressView() }
                        Label("识别照片并自动填写", systemImage: "sparkles")
                    }
                    .frame(maxWidth: .infinity)
                }
                .disabled(model.isRecognizing)
            }
            Text(model.photos.isEmpty ? model.recognitionHint : "\(model.recognitionStatus) · \(model.recognitionHint)")
                .font(.caption)
                .foregroundStyle(.secondary)
            if !model.recognitionWarnings.isEmpty {
                Text("⚠️ \(model.recognitionWarnings.joined(separator: "；"))")
                    .font(.caption)
                    .foregroundStyle(Theme.warn)
            }
        } header: {
            stepHeader(1, "拍收费牌，自动填写", optional: true)
        }
    }

    private func photoThumb(_ item: EvidenceItem, offset: Int) -> some View {
        ZStack(alignment: .topTrailing) {
            Group {
                if let preview = item.preview {
                    Image(uiImage: preview).resizable().scaledToFill()
                } else {
                    AsyncImage(url: item.photo?.displayURL) { image in
                        image.resizable().scaledToFill()
                    } placeholder: {
                        Color(.tertiarySystemFill)
                    }
                }
            }
            .frame(width: 84, height: 84)
            .clipShape(RoundedRectangle(cornerRadius: 10))
            .overlay {
                if item.uploading {
                    ProgressView().tint(.white).frame(maxWidth: .infinity, maxHeight: .infinity).background(.black.opacity(0.3))
                        .clipShape(RoundedRectangle(cornerRadius: 10))
                } else if item.failed {
                    Text("未上传").font(.caption2.weight(.semibold)).foregroundStyle(.white)
                        .padding(4).background(Theme.danger, in: Capsule())
                }
            }
            .onTapGesture { if item.isUploaded { viewerIndex = model.photos.filter(\.isUploaded).firstIndex { $0.id == item.id } } }

            Button { model.removePhoto(item.id) } label: {
                Image(systemName: "xmark.circle.fill").font(.title3).symbolRenderingMode(.palette)
                    .foregroundStyle(.white, .black.opacity(0.6))
            }
            .buttonStyle(.plain)
            .offset(x: 6, y: -6)
            .accessibilityLabel("删除第 \(offset + 1) 张照片")
        }
    }

    private var locationSection: some View {
        Section {
            Button { showLocationPicker = true } label: {
                HStack {
                    Image(systemName: "mappin.and.ellipse").foregroundStyle(Theme.brand)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(model.form.hasLocation ? "已选位置" : "在地图上选择位置").foregroundStyle(.primary)
                        Text(model.form.hasLocation
                             ? (model.form.address.isEmpty ? "\(model.form.latitude), \(model.form.longitude)" : model.form.address)
                             : "会自动填好名称和地址")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    Text(model.form.hasLocation ? "修改" : "选择").font(.footnote).foregroundStyle(Theme.brand)
                }
            }
            Button("我就在停车场，用当前位置") { Task { await model.useCurrentLocation() } }
                .font(.footnote)
            DisclosureGroup("手动填坐标", isExpanded: $showCoordinates) {
                TextField("纬度，例如 31.23041", text: $model.form.latitude).keyboardType(.numbersAndPunctuation)
                TextField("经度，例如 121.47370", text: $model.form.longitude).keyboardType(.numbersAndPunctuation)
            }
            .font(.footnote)

            Picker("类型", selection: $model.form.parkingType) {
                Text("停车场/车库").tag("offstreet")
                Text("路边停车位").tag("street")
            }
            .pickerStyle(.segmented)

            LabeledContent("名称") {
                TextField("例如：星河广场地下停车场", text: $model.form.name).multilineTextAlignment(.trailing)
            }
            LabeledContent("地址") {
                TextField("停车场入口或详细地址", text: $model.form.address).multilineTextAlignment(.trailing)
            }
            LabeledContent("怎么进（选填）") {
                TextField("例如：商场东门旁下坡入口", text: $model.form.entrance).multilineTextAlignment(.trailing)
            }

            areaAndEntrances
        } header: {
            stepHeader(2, "停车场在哪")
        }
    }

    @ViewBuilder private var areaAndEntrances: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("范围和出入口（选填）").font(.subheadline)
            Text("在地图上圈出整个停车场（比如整个小区），再标出车辆进出的口。别人点开停车场就能看到范围，导航能直接开到口上。")
                .font(.caption)
                .foregroundStyle(.secondary)
            if !model.form.areaSummaryText.isEmpty {
                Text(model.form.areaSummaryText).font(.caption.weight(.semibold)).foregroundStyle(Theme.brand)
            }
        }
        ForEach(model.form.entrances.indices, id: \.self) { index in
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Picker("类型", selection: $model.form.entrances[index].kind) {
                        ForEach(EntranceKind.allCases, id: \.self) { Text($0.label).tag($0) }
                    }
                    .labelsHidden()
                    .pickerStyle(.menu)
                    Spacer()
                    Button("删除", role: .destructive) { model.form.entrances.remove(at: index) }
                        .font(.footnote)
                        .buttonStyle(.borderless)
                }
                TextField("名称，例如：北门入口、地库B2入口", text: $model.form.entrances[index].name)
                TextField("补充说明（选填），例如：限高2.1米", text: $model.form.entrances[index].note)
                    .font(.footnote)
            }
        }
        Button(model.form.areaSummaryText.isEmpty && model.form.entrances.isEmpty ? "＋ 在地图上圈范围、标出入口" : "在地图上修改范围和出入口") {
            if model.form.center == nil {
                app.showToast("请先选好停车场位置")
            } else {
                showAreaEditor = true
            }
        }
    }

    private var pricingSection: some View {
        Section {
            Picker("计费方式", selection: Binding(get: { model.form.chargeType }, set: { model.form.selectChargeType($0) })) {
                ForEach(ChargeType.allCases, id: \.self) { Text($0.label).tag($0) }
            }
            .pickerStyle(.segmented)
            Text(model.form.chargeType.hint).font(.caption).foregroundStyle(.secondary)

            numberField("免费时长（分钟）", "没有填 0", $model.form.freeMinutes, decimal: false)
            numberField("每天封顶（元，选填）", "不封顶", $model.form.maxDailyPrice)

            switch model.form.chargeType {
            case .flat:
                numberField("每次时长（分钟）", "1440", $model.form.flatDurationMinutes, decimal: false)
                numberField("每次价格（元）", "例如 20", $model.form.flatPrice)
                Toggle(isOn: $model.form.flatRepeat) {
                    VStack(alignment: .leading) {
                        Text("超时后再收一次")
                        Text("关闭表示不管停多久只收一次").font(.caption).foregroundStyle(.secondary)
                    }
                }
                .tint(Theme.brand)
            case .ladder:
                ladderRows
            case .hourly:
                numberField("每（分钟）", "60", $model.form.billingUnitMinutes, decimal: false)
                numberField("收（元）", "例如 5", $model.form.unitPrice)
            }

            pricePreview

            Toggle(isOn: $model.form.newEnergyEnabled) {
                VStack(alignment: .leading) {
                    Text("新能源车有优惠")
                    Text("只填和上面不一样的，空着就按上面的规则").font(.caption).foregroundStyle(.secondary)
                }
            }
            .tint(Theme.brand)
            if model.form.newEnergyEnabled {
                numberField("新能源免费时长（分钟）", "120", $model.form.newEnergyFreeMinutes, decimal: false)
                numberField("新能源每天封顶（元）", "同上", $model.form.newEnergyMaxDailyPrice)
                if model.form.chargeType == .hourly {
                    numberField("新能源每（分钟）", "同上", $model.form.newEnergyBillingUnitMinutes, decimal: false)
                    numberField("新能源收（元）", "同上", $model.form.newEnergyUnitPrice)
                }
                if model.form.chargeType == .flat {
                    numberField("新能源每次时长（分钟）", "同上", $model.form.newEnergyFlatDurationMinutes, decimal: false)
                    numberField("新能源每次价格（元）", "同上", $model.form.newEnergyFlatPrice)
                }
                LabeledContent("新能源说明（选填）") {
                    TextField("例如：新能源 2 小时免费", text: $model.form.newEnergyNotes).multilineTextAlignment(.trailing)
                }
            }
        } header: {
            stepHeader(3, "怎么收费")
        }
    }

    @ViewBuilder private var ladderRows: some View {
        Text("「停到第几分钟」从入场算起。「前6小时5元」这种一口价，填：停到第 360 分钟、每 360 分钟、收 5 元；不是每 60 分钟收 5 元。")
            .font(.caption)
            .foregroundStyle(.secondary)
        ForEach(model.form.ladderRows.indices, id: \.self) { index in
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Text("第 \(index + 1) 段").font(.subheadline.weight(.semibold))
                    Spacer()
                    Button("删除", role: .destructive) { model.form.removeLadderRow(at: index) }
                        .font(.footnote)
                        .buttonStyle(.borderless)
                }
                HStack {
                    ladderField("停到第几分钟", "空=之后", $model.form.ladderRows[index].untilMinutes, decimal: false)
                    ladderField("每(分钟)", "60", $model.form.ladderRows[index].billingUnitMinutes, decimal: false)
                    ladderField("收(元)", "5", $model.form.ladderRows[index].unitPrice, decimal: true)
                }
            }
        }
        Button("＋ 再加一段") { model.form.addLadderRow() }
    }

    private func ladderField(_ label: String, _ placeholder: String, _ text: Binding<String>, decimal: Bool) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(label).font(.caption2).foregroundStyle(.secondary)
            TextField(placeholder, text: text)
                .keyboardType(decimal ? .decimalPad : .numberPad)
                .textFieldStyle(.roundedBorder)
        }
    }

    private func numberField(_ label: String, _ placeholder: String, _ text: Binding<String>, decimal: Bool = true) -> some View {
        LabeledContent(label) {
            TextField(placeholder, text: text)
                .keyboardType(decimal ? .decimalPad : .numberPad)
                .multilineTextAlignment(.trailing)
        }
    }

    private var pricePreview: some View {
        let preview = model.form.pricePreview
        return VStack(alignment: .leading, spacing: 8) {
            Text(preview.isEmpty ? "填写价格后，这里会算出停 1/2/4/8 小时各要多少钱（免费请填 0）" : "按这个规则，大概要付")
                .font(.caption)
                .foregroundStyle(.secondary)
            if !preview.isEmpty {
                HStack {
                    ForEach(preview, id: \.label) { item in
                        VStack(spacing: 2) {
                            Text(item.feeText).font(.subheadline.weight(.bold)).foregroundStyle(Theme.brand)
                            Text("停\(item.label)").font(.caption2).foregroundStyle(.secondary)
                        }
                        .frame(maxWidth: .infinity)
                    }
                }
            }
        }
        .padding(.vertical, 4)
    }

    private var moreSection: some View {
        Section {
            DisclosureGroup("最低收费、步行距离、备注", isExpanded: $showMore) {
                numberField("最低收费（元）", "无", $model.form.minCharge)
                numberField("出来还要走（分钟）", "0", $model.form.walkingPenaltyMinutes, decimal: false)
                TextField("收费备注，例如：夜间 20:00 后每次 10 元", text: $model.form.notes, axis: .vertical)
                    .lineLimit(2...5)
            }
        } header: {
            Text("更多信息").textCase(nil)
        }
    }
}
