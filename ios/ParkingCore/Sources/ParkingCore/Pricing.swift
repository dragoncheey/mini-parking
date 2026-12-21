import Foundation

/// 阶梯计费的一段。untilMinutes 从入场算起，nil 表示「之后」。
public struct LadderStep: Codable, Hashable, Sendable {
    public var untilMinutes: Double?
    public var billingUnitMinutes: Double?
    public var unitPrice: Double?

    public init(untilMinutes: Double?, billingUnitMinutes: Double?, unitPrice: Double?) {
        self.untilMinutes = untilMinutes
        self.billingUnitMinutes = billingUnitMinutes
        self.unitPrice = unitPrice
    }

    enum CodingKeys: String, CodingKey { case untilMinutes, billingUnitMinutes, unitPrice }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        untilMinutes = container.lenientDouble(.untilMinutes)
        billingUnitMinutes = container.lenientDouble(.billingUnitMinutes)
        unitPrice = container.lenientDouble(.unitPrice)
    }

    // 与小程序一致：untilMinutes 没填时显式写 null。
    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(untilMinutes, forKey: .untilMinutes)
        try container.encodeIfPresent(billingUnitMinutes, forKey: .billingUnitMinutes)
        try container.encodeIfPresent(unitPrice, forKey: .unitPrice)
    }
}

/// 收费规则（parking_lots.pricing JSON）。字段缺失表示没填；明确填 0 才算免费。
public struct PricingRule: Codable, Hashable, Sendable {
    public var chargeType: String?
    public var freeMinutes: Double?
    public var billingUnitMinutes: Double?
    public var unitPrice: Double?
    public var maxDailyPrice: Double?
    public var minCharge: Double?
    public var flatDurationMinutes: Double?
    public var flatPrice: Double?
    public var flatRepeat: Bool?
    /// 旧数据里的按次字段。
    public var packageMinutes: Double?
    public var packagePrice: Double?
    public var ladder: [LadderStep]?
    public var notes: String?
    public var pricingByVehicle: [String: PricingRule]?

    public init(
        chargeType: String? = nil,
        freeMinutes: Double? = nil,
        billingUnitMinutes: Double? = nil,
        unitPrice: Double? = nil,
        maxDailyPrice: Double? = nil,
        minCharge: Double? = nil,
        flatDurationMinutes: Double? = nil,
        flatPrice: Double? = nil,
        flatRepeat: Bool? = nil,
        ladder: [LadderStep]? = nil,
        notes: String? = nil,
        pricingByVehicle: [String: PricingRule]? = nil
    ) {
        self.chargeType = chargeType
        self.freeMinutes = freeMinutes
        self.billingUnitMinutes = billingUnitMinutes
        self.unitPrice = unitPrice
        self.maxDailyPrice = maxDailyPrice
        self.minCharge = minCharge
        self.flatDurationMinutes = flatDurationMinutes
        self.flatPrice = flatPrice
        self.flatRepeat = flatRepeat
        self.ladder = ladder
        self.notes = notes
        self.pricingByVehicle = pricingByVehicle
    }

    enum CodingKeys: String, CodingKey {
        case chargeType, freeMinutes, billingUnitMinutes, unitPrice, maxDailyPrice, minCharge
        case flatDurationMinutes, flatPrice, flatRepeat, packageMinutes, packagePrice
        case ladder, notes, pricingByVehicle
    }

    public init(from decoder: Decoder) throws {
        // 不是对象（null、字符串等）时当作空规则。
        let container = try? decoder.container(keyedBy: CodingKeys.self)
        chargeType = container?.lenientString(.chargeType)
        freeMinutes = container?.lenientDouble(.freeMinutes)
        billingUnitMinutes = container?.lenientDouble(.billingUnitMinutes)
        unitPrice = container?.lenientDouble(.unitPrice)
        maxDailyPrice = container?.lenientDouble(.maxDailyPrice)
        minCharge = container?.lenientDouble(.minCharge)
        flatDurationMinutes = container?.lenientDouble(.flatDurationMinutes)
        flatPrice = container?.lenientDouble(.flatPrice)
        flatRepeat = container?.lenientBool(.flatRepeat)
        packageMinutes = container?.lenientDouble(.packageMinutes)
        packagePrice = container?.lenientDouble(.packagePrice)
        ladder = container?.lenient(LossyArray<LadderStep>.self, .ladder)?.elements
        notes = container?.lenientString(.notes)
        pricingByVehicle = container?.lenient([String: PricingRule].self, .pricingByVehicle)
    }
}

/// 计费（utils/pricing.js）。
public enum Pricing {
    private static func number(_ value: Double?, _ fallback: Double) -> Double {
        guard let value, value.isFinite else { return fallback }
        return value
    }

    private static func roundMoney(_ value: Double) -> Double {
        JS.round(value * 100) / 100
    }

    private static func flatDuration(_ rule: PricingRule) -> Double? {
        JS.or(rule.flatDurationMinutes, rule.packageMinutes)
    }

    private static func flatPriceValue(_ rule: PricingRule) -> Double? {
        rule.flatPrice ?? rule.packagePrice
    }

    private static func applyMaxDailyCap(_ baseFee: Double, _ durationMinutes: Double, _ rule: PricingRule) -> Double {
        let maxDailyPrice = number(rule.maxDailyPrice, 0)
        if maxDailyPrice <= 0 { return baseFee }
        let capPeriodMinutes = rule.chargeType == "flat" ? max(1, number(flatDuration(rule), 1440)) : 1440
        let capPeriods = max(1, (max(1, durationMinutes) / capPeriodMinutes).rounded(.up))
        return min(baseFee, maxDailyPrice * capPeriods)
    }

    private static func simpleFee(_ durationMinutes: Double, _ pricing: PricingRule) -> Double {
        let freeMinutes = number(pricing.freeMinutes, 0)
        let billingUnitMinutes = max(1, number(pricing.billingUnitMinutes, 60))
        let unitPrice = max(0, number(pricing.unitPrice, 0))
        let billableMinutes = max(0, durationMinutes - freeMinutes)
        if billableMinutes <= 0 { return 0 }
        let units = (billableMinutes / billingUnitMinutes).rounded(.up)
        return max(units * unitPrice, number(pricing.minCharge, 0))
    }

    private static func flatFee(_ durationMinutes: Double, _ pricing: PricingRule) -> Double {
        let freeMinutes = number(pricing.freeMinutes, 0)
        let flatDurationMinutes = max(1, number(flatDuration(pricing), 1440))
        let flatPrice = max(0, number(flatPriceValue(pricing), 0))
        let billableMinutes = max(0, durationMinutes - freeMinutes)
        let repeats = pricing.flatRepeat == false ? 1 : max(1, (billableMinutes / flatDurationMinutes).rounded(.up))
        if billableMinutes <= 0 { return 0 }
        return max(repeats * flatPrice, number(pricing.minCharge, 0))
    }

    /// 阶梯计费。每段的 untilMinutes 从入场开始算；免费时长从计费时间里扣掉，不会把后面的段整体往后推。
    private static func ladderFee(_ durationMinutes: Double, _ pricing: PricingRule) -> Double {
        let freeMinutes = max(0, number(pricing.freeMinutes, 0))
        if durationMinutes - freeMinutes <= 0 { return 0 }
        let ladder = pricing.ladder ?? []
        var fee = 0.0
        var stepStart = 0.0
        var index = 0
        while index < ladder.count && stepStart < durationMinutes {
            let step = ladder[index]
            index += 1
            let stepEnd = step.untilMinutes.map { number($0, .infinity) } ?? .infinity
            if stepEnd <= stepStart { continue }
            let minutesInStep = max(0, min(stepEnd, durationMinutes) - max(stepStart, freeMinutes))
            if minutesInStep > 0 {
                let unit = max(1, number(step.billingUnitMinutes, 60))
                let price = max(0, number(step.unitPrice, 0))
                fee += (minutesInStep / unit).rounded(.up) * price
            }
            stepStart = stepEnd
        }
        // 最后一段也写了截止分钟、但停得更久：超出部分按最后一段的单价继续算。
        let remainingMinutes = durationMinutes - max(stepStart, freeMinutes)
        if remainingMinutes > 0 {
            let fallbackStep = ladder.last
            let unit = max(1, number(fallbackStep?.billingUnitMinutes, 60))
            let price = max(0, number(fallbackStep?.unitPrice, 0))
            fee += (remainingMinutes / unit).rounded(.up) * price
        }
        return max(fee, number(pricing.minCharge, 0))
    }

    private static func hasPriceValue(_ value: Double?) -> Bool {
        guard let value else { return false }
        return value.isFinite
    }

    /// 收费规则里是否填了价格。字段缺失视为「价格待补充」，明确填 0 才算免费。
    public static func isPricingKnown(_ pricing: PricingRule?, vehicleType: String? = nil) -> Bool {
        guard let pricing else { return false }
        let rule = resolve(pricing, vehicleType: vehicleType)
        if rule.chargeType == "flat" {
            return hasPriceValue(flatPriceValue(rule))
        }
        if let ladder = rule.ladder, !ladder.isEmpty {
            return ladder.contains { hasPriceValue($0.unitPrice) }
        }
        return hasPriceValue(rule.unitPrice)
    }

    public static func fee(durationMinutes: Double, pricing: PricingRule) -> Double {
        let safeDuration = max(0, durationMinutes.isFinite ? durationMinutes : 0)
        let rule = resolve(pricing, vehicleType: nil)
        let baseFee: Double
        if rule.chargeType == "flat" {
            baseFee = flatFee(safeDuration, rule)
        } else if let ladder = rule.ladder, !ladder.isEmpty {
            baseFee = ladderFee(safeDuration, rule)
        } else {
            baseFee = simpleFee(safeDuration, rule)
        }
        return roundMoney(applyMaxDailyCap(baseFee, safeDuration, rule))
    }

    public static func fee(durationMinutes: Double, pricing: PricingRule, vehicleType: String?) -> Double {
        fee(durationMinutes: durationMinutes, pricing: resolve(pricing, vehicleType: vehicleType))
    }

    static func merge(_ base: PricingRule, _ override: PricingRule) -> PricingRule {
        var merged = base
        if let value = override.chargeType { merged.chargeType = value }
        if let value = override.freeMinutes { merged.freeMinutes = value }
        if let value = override.billingUnitMinutes { merged.billingUnitMinutes = value }
        if let value = override.unitPrice { merged.unitPrice = value }
        if let value = override.maxDailyPrice { merged.maxDailyPrice = value }
        if let value = override.minCharge { merged.minCharge = value }
        if let value = override.flatDurationMinutes { merged.flatDurationMinutes = value }
        if let value = override.flatPrice { merged.flatPrice = value }
        if let value = override.packageMinutes { merged.packageMinutes = value }
        if let value = override.packagePrice { merged.packagePrice = value }
        if let value = override.notes { merged.notes = value }
        merged.ladder = override.ladder ?? base.ladder
        merged.pricingByVehicle = base.pricingByVehicle
        merged.flatRepeat = override.flatRepeat ?? base.flatRepeat
        return merged
    }

    /// 车型规则（例如新能源免费时长）覆盖默认规则；没填的字段继承默认规则。
    public static func resolve(_ pricing: PricingRule, vehicleType: String?) -> PricingRule {
        guard let vehicleType, !vehicleType.isEmpty, let vehicleRule = pricing.pricingByVehicle?[vehicleType] else {
            return pricing
        }
        return merge(pricing, vehicleRule)
    }

    public static func formatMoney(_ value: Double?) -> String {
        let fee = roundMoney(number(value, 0))
        if fee == 0 { return "免费" }
        if fee == fee.rounded() { return "\(JS.string(fee)) 元" }
        return "\(JS.toFixed(fee, 2)) 元"
    }

    public static func formatDuration(_ minutes: Double) -> String {
        let safeMinutes = max(0, minutes.isFinite ? minutes : 0)
        let days = (safeMinutes / 1440).rounded(.down)
        let restAfterDays = safeMinutes.truncatingRemainder(dividingBy: 1440)
        let hours = (restAfterDays / 60).rounded(.down)
        let restMinutes = restAfterDays.truncatingRemainder(dividingBy: 60)
        var parts: [String] = []
        if days > 0 { parts.append("\(JS.string(days))天") }
        if hours > 0 { parts.append("\(JS.string(hours))小时") }
        if restMinutes > 0 || parts.isEmpty { parts.append("\(JS.string(restMinutes))分钟") }
        return parts.joined()
    }

    private static func describeUnit(_ minutes: Double) -> String {
        minutes == 60 ? "小时" : formatDuration(minutes)
    }

    /// 把阶梯规则按实际计费方式写出来，例如「首1小时免费；前6小时共5元；6小时到1天每小时2元」。
    private static func describeLadder(_ rule: PricingRule) -> String {
        let freeMinutes = max(0, number(rule.freeMinutes, 0))
        var parts = freeMinutes > 0 ? ["首\(formatDuration(freeMinutes))免费"] : []
        var stepStart = 0.0
        for step in rule.ladder ?? [] {
            let stepEnd = step.untilMinutes.map { number($0, .infinity) } ?? .infinity
            if stepEnd <= stepStart { continue }
            let unit = max(1, number(step.billingUnitMinutes, 60))
            let price = max(0, number(step.unitPrice, 0))
            let range: String
            if stepEnd == .infinity {
                range = stepStart > 0 ? "\(formatDuration(stepStart))后" : ""
            } else {
                range = stepStart > 0 ? "\(formatDuration(stepStart))到\(formatDuration(stepEnd))" : "前\(formatDuration(stepEnd))"
            }
            let priceText = stepEnd != .infinity && unit >= stepEnd - stepStart
                ? "共\(JS.string(price))元"
                : "每\(describeUnit(unit))\(JS.string(price))元"
            parts.append(range + priceText)
            stepStart = stepEnd
        }
        return parts.joined(separator: "；")
    }

    /// 「收费规则」展示的是实际参与计费的规则，不是收费牌原文（notes）。
    public static func describe(_ rule: PricingRule) -> String {
        if !isPricingKnown(rule) {
            return rule.notes.flatMap { $0.isEmpty ? nil : $0 } ?? "收费规则待补充，欢迎去过的车主补充收费牌信息。"
        }
        if rule.chargeType == "flat" {
            let freeMinutes = number(rule.freeMinutes, 0)
            let flatDurationMinutes = number(flatDuration(rule), 1440)
            let flatPrice = number(flatPriceValue(rule), 0)
            let freeText = freeMinutes > 0 ? "\(formatDuration(freeMinutes))免费，" : ""
            let repeatText = rule.flatRepeat == false ? "按次" : "每\(formatDuration(flatDurationMinutes))"
            return "\(freeText)\(repeatText)\(JS.string(flatPrice))元"
        }
        if let ladder = rule.ladder, !ladder.isEmpty {
            return describeLadder(rule)
        }
        let freeMinutes = number(rule.freeMinutes, 0)
        let unitMinutes = number(rule.billingUnitMinutes, 60)
        let unitPrice = number(rule.unitPrice, 0)
        let freeText = freeMinutes > 0 ? "\(formatDuration(freeMinutes))免费，之后" : ""
        return "\(freeText)每\(describeUnit(unitMinutes))\(JS.string(unitPrice))元"
    }

    public static func describe(_ pricing: PricingRule, vehicleType: String?) -> String {
        describe(resolve(pricing, vehicleType: vehicleType))
    }
}
