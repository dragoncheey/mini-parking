import Foundation

public enum ChargeType: String, CaseIterable, Codable, Hashable, Sendable {
    case hourly
    case flat
    case ladder

    public var label: String {
        switch self {
        case .hourly: return "按时计费"
        case .flat: return "按次收费"
        case .ladder: return "阶梯计费"
        }
    }

    public var hint: String {
        switch self {
        case .hourly: return "例如：免费 15 分钟，之后每小时 5 元"
        case .flat: return "例如：一次 10 元，或每 24 小时 20 元"
        case .ladder: return "例如：前 2 小时每小时 5 元，之后每小时 8 元"
        }
    }
}

public enum Availability: String, CaseIterable, Codable, Hashable, Sendable {
    case high, medium, low, unknown

    public var label: String {
        switch self {
        case .high: return "车位较稳"
        case .medium: return "车位一般"
        case .low: return "可能满位"
        case .unknown: return "待确认"
        }
    }
}

public struct LadderRowInput: Identifiable, Codable, Hashable, Sendable {
    public var id: String
    public var untilMinutes: String
    public var billingUnitMinutes: String
    public var unitPrice: String

    public init(id: String, untilMinutes: String, billingUnitMinutes: String, unitPrice: String) {
        self.id = id
        self.untilMinutes = untilMinutes
        self.billingUnitMinutes = billingUnitMinutes
        self.unitPrice = unitPrice
    }
}

/// 分享/编辑停车场的表单（pages/add/add.js）。输入框里都是文字，保存时再转成数字。
public struct LotFormState: Codable, Hashable, Sendable {
    public var name = ""
    public var address = ""
    public var entrance = ""
    public var latitude = ""
    public var longitude = ""
    public var entrances: [Entrance] = []
    public var area: [Coordinate] = []
    public var chargeType: ChargeType = .hourly
    /// "" 表示还没选；offstreet / street。
    public var parkingType = ""
    public var freeMinutes = ""
    public var billingUnitMinutes = "60"
    public var unitPrice = ""
    public var maxDailyPrice = ""
    public var minCharge = ""
    public var notes = ""
    public var flatDurationMinutes = "1440"
    public var flatPrice = ""
    public var flatRepeat = true
    public var ladderRows: [LadderRowInput] = LotFormState.defaultLadderRows()
    public var newEnergyEnabled = false
    public var newEnergyFreeMinutes = "120"
    public var newEnergyBillingUnitMinutes = ""
    public var newEnergyUnitPrice = ""
    public var newEnergyMaxDailyPrice = ""
    public var newEnergyFlatDurationMinutes = ""
    public var newEnergyFlatPrice = ""
    public var newEnergyNotes = ""
    public var walkingPenaltyMinutes = "0"
    public var availability: Availability = .unknown

    public init() {}

    public static func defaultLadderRows() -> [LadderRowInput] {
        [
            LadderRowInput(id: "tier-1", untilMinutes: "120", billingUnitMinutes: "30", unitPrice: ""),
            LadderRowInput(id: "tier-final", untilMinutes: "", billingUnitMinutes: "60", unitPrice: "")
        ]
    }

    static func ladderRows(from ladder: [LadderStep]?) -> [LadderRowInput] {
        guard let ladder, !ladder.isEmpty else { return defaultLadderRows() }
        return ladder.enumerated().map { index, step in
            LadderRowInput(
                id: "tier-\(index + 1)",
                untilMinutes: step.untilMinutes.map(JS.string) ?? "",
                billingUnitMinutes: JS.string(JS.or(step.billingUnitMinutes, 60)!),
                unitPrice: step.unitPrice.map(JS.string) ?? ""
            )
        }
    }

    private static func text(_ value: Double?) -> String { value.map(JS.string) ?? "" }

    /// 编辑自己分享的停车场：把已保存的数据填回表单。
    public init(lot: ParkingLot) {
        let pricing = lot.pricing
        let newEnergyRule = pricing.pricingByVehicle?[VehicleType.newEnergy.rawValue]
        name = lot.name
        address = lot.address
        entrance = lot.access.hasEntranceTip ? lot.access.entrance : ""
        entrances = Entrances.normalize(lot.entrances)
        area = Area.normalize(lot.area)
        latitude = Self.text(lot.location?.latitude)
        longitude = Self.text(lot.location?.longitude)
        parkingType = lot.parkingType == "offstreet" || lot.parkingType == "street" ? lot.parkingType : ""
        chargeType = ChargeType(rawValue: pricing.chargeType ?? "") ?? .hourly
        freeMinutes = JS.string(JS.or(pricing.freeMinutes, 0)!)
        billingUnitMinutes = JS.string(JS.or(pricing.billingUnitMinutes, 60)!)
        unitPrice = Self.text(pricing.unitPrice)
        maxDailyPrice = Self.text(JS.or(pricing.maxDailyPrice, nil))
        minCharge = Self.text(JS.or(pricing.minCharge, nil))
        flatDurationMinutes = JS.string(JS.or(pricing.flatDurationMinutes, 1440)!)
        flatPrice = Self.text(pricing.flatPrice)
        flatRepeat = pricing.flatRepeat != false
        ladderRows = Self.ladderRows(from: pricing.ladder)
        notes = pricing.notes ?? ""
        newEnergyEnabled = newEnergyRule != nil
        newEnergyFreeMinutes = newEnergyRule.map { JS.string(JS.or($0.freeMinutes, 0)!) } ?? "120"
        newEnergyBillingUnitMinutes = Self.text(newEnergyRule?.billingUnitMinutes)
        newEnergyUnitPrice = Self.text(newEnergyRule?.unitPrice)
        newEnergyMaxDailyPrice = Self.text(newEnergyRule?.maxDailyPrice)
        newEnergyFlatDurationMinutes = Self.text(newEnergyRule?.flatDurationMinutes)
        newEnergyFlatPrice = Self.text(newEnergyRule?.flatPrice)
        newEnergyNotes = newEnergyRule?.notes ?? ""
        walkingPenaltyMinutes = JS.string(JS.or(lot.access.walkingPenaltyMinutes, 0)!)
        availability = Availability(rawValue: lot.availability) ?? .high
    }

    // MARK: - 位置

    public var center: Coordinate? {
        guard let latitude = JS.number(latitude), let longitude = JS.number(longitude),
              latitude.isFinite, longitude.isFinite else { return nil }
        return Coordinate(latitude: latitude, longitude: longitude)
    }

    public var hasLocation: Bool { !latitude.jsTrimmed.isEmpty && !longitude.jsTrimmed.isEmpty }

    public mutating func setLocation(_ coordinate: Coordinate) {
        latitude = JS.string(coordinate.latitude)
        longitude = JS.string(coordinate.longitude)
    }

    public var areaSummaryText: String {
        let points = Area.normalize(area)
        return points.isEmpty ? "" : "已圈 \(points.count) 个点，\(Area.formatSize(Area.squareMeters(points)))"
    }

    // MARK: - 收费

    /// 空字符串按「没填」处理，返回 fallback；否则会把没填的价格存成免费。
    static func number(_ value: String, _ fallback: Double) -> Double {
        guard let number = JS.number(value), number.isFinite else { return fallback }
        return number
    }

    static func isBlank(_ value: String) -> Bool { value.jsTrimmed.isEmpty }

    public var isPriceFilled: Bool {
        switch chargeType {
        case .flat: return !Self.isBlank(flatPrice)
        case .ladder: return !ladderRows.isEmpty && ladderRows.allSatisfy { !Self.isBlank($0.unitPrice) }
        case .hourly: return !Self.isBlank(unitPrice)
        }
    }

    public mutating func addLadderRow(id: String = "tier-\(UUID().uuidString)") {
        ladderRows.append(LadderRowInput(id: id, untilMinutes: "", billingUnitMinutes: "60", unitPrice: ""))
    }

    public mutating func removeLadderRow(at index: Int) {
        guard ladderRows.indices.contains(index) else { return }
        ladderRows.remove(at: index)
        if ladderRows.isEmpty { ladderRows = Self.defaultLadderRows() }
    }

    public mutating func selectChargeType(_ type: ChargeType) {
        chargeType = type
        if type == .ladder && ladderRows.isEmpty { ladderRows = Self.defaultLadderRows() }
    }

    /// 保存用的收费规则。只保存和计费方式对应的字段。
    public var pricing: PricingRule {
        var rule = PricingRule(
            chargeType: chargeType.rawValue,
            freeMinutes: Self.number(freeMinutes, 0),
            maxDailyPrice: Self.number(maxDailyPrice, 0),
            minCharge: Self.number(minCharge, 0),
            notes: notes.jsTrimmed
        )
        switch chargeType {
        case .flat:
            rule.flatDurationMinutes = Self.number(flatDurationMinutes, 1440)
            rule.flatPrice = Self.number(flatPrice, 0)
            rule.flatRepeat = flatRepeat
        case .ladder:
            rule.ladder = ladderRows.map { row in
                LadderStep(
                    untilMinutes: Self.isBlank(row.untilMinutes) ? nil : Self.number(row.untilMinutes, 0),
                    billingUnitMinutes: Self.number(row.billingUnitMinutes, 60),
                    unitPrice: Self.number(row.unitPrice, 0)
                )
            }
        case .hourly:
            rule.billingUnitMinutes = Self.number(billingUnitMinutes, 60)
            rule.unitPrice = Self.number(unitPrice, 0)
        }

        if newEnergyEnabled {
            let freeMinutes = Self.number(newEnergyFreeMinutes, 120)
            let trimmedNotes = newEnergyNotes.jsTrimmed
            var newEnergy = PricingRule(
                freeMinutes: freeMinutes,
                notes: trimmedNotes.isEmpty ? "新能源\(JS.string(freeMinutes))分钟免费，之后按默认规则计费" : trimmedNotes
            )
            // 按次收费时的「每小时单价」、阶梯计费时的单价等不参与计算，存进去只会让人误以为生效了。
            if chargeType == .hourly && !Self.isBlank(newEnergyBillingUnitMinutes) {
                newEnergy.billingUnitMinutes = Self.number(newEnergyBillingUnitMinutes, rule.billingUnitMinutes ?? 60)
            }
            if chargeType == .hourly && !Self.isBlank(newEnergyUnitPrice) {
                newEnergy.unitPrice = Self.number(newEnergyUnitPrice, rule.unitPrice ?? 0)
            }
            if !Self.isBlank(newEnergyMaxDailyPrice) {
                newEnergy.maxDailyPrice = Self.number(newEnergyMaxDailyPrice, rule.maxDailyPrice ?? 0)
            }
            if chargeType == .flat && !Self.isBlank(newEnergyFlatDurationMinutes) {
                newEnergy.flatDurationMinutes = Self.number(newEnergyFlatDurationMinutes, JS.or(rule.flatDurationMinutes, 1440)!)
            }
            if chargeType == .flat && !Self.isBlank(newEnergyFlatPrice) {
                newEnergy.flatPrice = Self.number(newEnergyFlatPrice, JS.or(rule.flatPrice, 0)!)
            }
            rule.pricingByVehicle = [VehicleType.newEnergy.rawValue: newEnergy]
        }
        return rule
    }

    public static let previewDurations: [(minutes: Double, label: String)] = [
        (60, "1小时"), (120, "2小时"), (240, "4小时"), (480, "8小时")
    ]

    /// 「按这个规则，大概要付」：停 1/2/4/8 小时的费用。价格没填完时为空。
    public var pricePreview: [(label: String, feeText: String)] {
        guard isPriceFilled else { return [] }
        let rule = pricing
        return Self.previewDurations.map { ($0.label, Pricing.formatMoney(Pricing.fee(durationMinutes: $0.minutes, pricing: rule))) }
    }

    // MARK: - 校验和提交

    /// 校验；没问题返回 nil。
    public func validate() -> String? {
        if name.jsTrimmed.isEmpty { return "请填写停车场名称" }
        if address.jsTrimmed.isEmpty { return "请填写地址" }
        if parkingType.isEmpty { return "请选择停车场类型" }
        guard let center else { return "请填写有效坐标" }
        if let far = Entrances.far(from: center, entrances).first {
            return "\(far.label)离停车场 \(Geo.formatDistance(far.distanceMeters))，请检查位置"
        }
        if let areaError = Area.validate(center: center, area) { return areaError }
        switch chargeType {
        case .flat:
            if Self.number(flatDurationMinutes, 0) <= 0 { return "按次/包段时长必须大于 0" }
            if Self.isBlank(flatPrice) { return "请填写每次价格（免费填 0）" }
            if Self.number(flatPrice, -1) < 0 { return "按次/包段价格不能为负数" }
        case .ladder:
            if ladderRows.isEmpty { return "请至少填写一条阶梯规则" }
            for (index, row) in ladderRows.enumerated() {
                let position = index + 1
                if Self.number(row.billingUnitMinutes, 0) <= 0 { return "第 \(position) 条阶梯计费单位必须大于 0" }
                if Self.isBlank(row.unitPrice) { return "请填写第 \(position) 段的价格（免费填 0）" }
                if Self.number(row.unitPrice, -1) < 0 { return "第 \(position) 条阶梯价格不能为负数" }
                if !Self.isBlank(row.untilMinutes) && Self.number(row.untilMinutes, 0) <= 0 {
                    return "第 \(position) 条截止分钟必须大于 0"
                }
            }
        case .hourly:
            if Self.number(billingUnitMinutes, 0) <= 0 { return "计费单位必须大于 0" }
            if Self.isBlank(unitPrice) { return "请填写价格（免费填 0）" }
            if Self.number(unitPrice, -1) < 0 { return "价格不能为负数" }
        }
        return nil
    }

    public func payload(evidencePhotos: [EvidencePhoto]) -> LotPayload {
        LotPayload(
            name: name.jsTrimmed,
            address: address.jsTrimmed,
            latitude: Self.number(latitude, 0),
            longitude: Self.number(longitude, 0),
            entranceTip: entrance.jsTrimmed,
            entrances: Entrances.normalize(entrances),
            area: Area.normalize(area),
            availability: availability.rawValue,
            parkingType: parkingType.isEmpty ? "unknown" : parkingType,
            walkExtraMinutes: Self.number(walkingPenaltyMinutes, 0),
            pricing: pricing,
            evidencePhotos: evidencePhotos
        )
    }

    // MARK: - 识别

    /// 发给识别模型的表单：没开「新能源车有优惠」时去掉新能源字段，
    /// 否则模型会把默认的 120 分钟当成识别结果，凭空生成「新能源 2 小时免费」。
    public var recognitionForm: [String: RecognitionFormValue] {
        var form: [String: RecognitionFormValue] = [
            "name": .text(name), "address": .text(address), "entrance": .text(entrance),
            "latitude": .text(latitude), "longitude": .text(longitude),
            "chargeType": .text(chargeType.rawValue), "parkingType": .text(parkingType),
            "freeMinutes": .text(freeMinutes), "billingUnitMinutes": .text(billingUnitMinutes),
            "unitPrice": .text(unitPrice), "maxDailyPrice": .text(maxDailyPrice), "minCharge": .text(minCharge),
            "notes": .text(notes), "flatDurationMinutes": .text(flatDurationMinutes), "flatPrice": .text(flatPrice),
            "flatRepeat": .bool(flatRepeat), "walkingPenaltyMinutes": .text(walkingPenaltyMinutes),
            "ladderRows": .ladder(ladderRows)
        ]
        if newEnergyEnabled {
            form["newEnergyEnabled"] = .bool(true)
            form["newEnergyFreeMinutes"] = .text(newEnergyFreeMinutes)
            form["newEnergyBillingUnitMinutes"] = .text(newEnergyBillingUnitMinutes)
            form["newEnergyUnitPrice"] = .text(newEnergyUnitPrice)
            form["newEnergyMaxDailyPrice"] = .text(newEnergyMaxDailyPrice)
            form["newEnergyFlatDurationMinutes"] = .text(newEnergyFlatDurationMinutes)
            form["newEnergyFlatPrice"] = .text(newEnergyFlatPrice)
            form["newEnergyNotes"] = .text(newEnergyNotes)
        }
        return form
    }

    /// 用识别结果回填表单：识别到的才覆盖，没识别到的保留原值。
    public mutating func apply(_ result: RecognitionResult) {
        let rule = result.pricing
        if !result.name.isEmpty { name = result.name }
        if !result.address.isEmpty { address = result.address }
        if !result.entrance.isEmpty { entrance = result.entrance }
        if let type = rule.chargeType.flatMap(ChargeType.init(rawValue:)) { chargeType = type }
        if let value = rule.freeMinutes { freeMinutes = JS.string(value) }
        if let value = rule.billingUnitMinutes { billingUnitMinutes = JS.string(value) }
        if let value = rule.unitPrice { unitPrice = JS.string(value) }
        if let value = JS.or(rule.maxDailyPrice, nil) { maxDailyPrice = JS.string(value) }
        if let value = JS.or(rule.minCharge, nil) { minCharge = JS.string(value) }
        if let value = rule.flatDurationMinutes { flatDurationMinutes = JS.string(value) }
        if let value = JS.or(rule.flatPrice, nil) { flatPrice = JS.string(value) }
        if let value = rule.flatRepeat { flatRepeat = value }
        if let ladder = rule.ladder, !ladder.isEmpty { ladderRows = Self.ladderRows(from: ladder) }
        if let value = rule.notes, !value.isEmpty { notes = value }
        if let value = result.walkingPenaltyMinutes { walkingPenaltyMinutes = JS.string(value) }
        if let value = result.latitude { latitude = JS.string(value) }
        if let value = result.longitude { longitude = JS.string(value) }

        if let newEnergy = rule.pricingByVehicle?[VehicleType.newEnergy.rawValue] {
            newEnergyEnabled = true
            if let value = newEnergy.freeMinutes { newEnergyFreeMinutes = JS.string(value) }
            if let value = newEnergy.billingUnitMinutes { newEnergyBillingUnitMinutes = JS.string(value) }
            if let value = newEnergy.unitPrice { newEnergyUnitPrice = JS.string(value) }
            if let value = newEnergy.maxDailyPrice { newEnergyMaxDailyPrice = JS.string(value) }
            if let value = newEnergy.flatDurationMinutes { newEnergyFlatDurationMinutes = JS.string(value) }
            if let value = newEnergy.flatPrice { newEnergyFlatPrice = JS.string(value) }
            if let value = newEnergy.notes, !value.isEmpty { newEnergyNotes = value }
        }
        if let value = Availability(rawValue: result.availability) { availability = value }
    }
}

/// 识别请求里的表单字段值。
public enum RecognitionFormValue: Encodable, Hashable, Sendable {
    case text(String)
    case bool(Bool)
    case ladder([LadderRowInput])

    public func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        switch self {
        case .text(let value): try container.encode(value)
        case .bool(let value): try container.encode(value)
        case .ladder(let rows): try container.encode(rows)
        }
    }
}

/// POST/PUT /api/parking-lots 的请求体（字段名与服务端一致）。
public struct LotPayload: Encodable, Hashable, Sendable {
    public var name: String
    public var address: String
    public var latitude: Double
    public var longitude: Double
    public var entranceTip: String
    public var entrances: [Entrance]
    public var area: [Coordinate]
    public var availability: String
    public var parkingType: String
    public var walkExtraMinutes: Double
    public var pricing: PricingRule
    public var evidencePhotos: [EvidencePhoto]

    enum CodingKeys: String, CodingKey {
        case name, address, latitude, longitude, entrances, area, availability, pricing
        case entranceTip = "entrance_tip"
        case parkingType = "parking_type"
        case walkExtraMinutes = "walk_extra_minutes"
        case evidencePhotos = "evidence_photos"
    }
}
