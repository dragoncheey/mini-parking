import Foundation

/// 与小程序 JS 行为保持一致的数值/文本小工具。
/// 计费、距离文案要和小程序、服务端算出来的一模一样，所以舍入和数字转文本都按 JS 规则来。
public enum JS {
    /// `Math.round`：.5 一律向 +∞ 舍入（-2.5 → -2）。
    public static func round(_ value: Double) -> Double {
        (value + 0.5).rounded(.down)
    }

    /// `Number.prototype.toFixed`：按精确的二进制值舍入，正好一半时取较大的数。
    /// 例如 `1.25.toFixed(1) == "1.3"`（printf 会给 "1.2"）。
    public static func toFixed(_ value: Double, _ digits: Int) -> String {
        guard value.isFinite else { return string(value) }
        let negative = value < 0
        let raw = String(format: "%.\(digits + 30)f", abs(value))
        guard let dot = raw.firstIndex(of: ".") else { return raw }
        let integerPart = String(raw[raw.startIndex..<dot])
        let fraction = Array(raw[raw.index(after: dot)...])
        var keptDigits = Array(integerPart + String(fraction.prefix(digits)))
        let roundUp = fraction.count > digits && fraction[digits] >= "5"
        if roundUp {
            var index = keptDigits.count - 1
            var carry = true
            while carry && index >= 0 {
                if keptDigits[index] == "9" {
                    keptDigits[index] = "0"
                    index -= 1
                } else {
                    keptDigits[index] = Character(String(keptDigits[index].wholeNumberValue! + 1))
                    carry = false
                }
            }
            if carry { keptDigits.insert("1", at: 0) }
        }
        let integerCount = keptDigits.count - digits
        var text = String(keptDigits.prefix(integerCount))
        if digits > 0 {
            text += "." + String(keptDigits.suffix(digits))
        }
        let isZero = keptDigits.allSatisfy { $0 == "0" }
        return negative && !isZero ? "-" + text : text
    }

    /// `String(number)`：整数不带小数点，其余用最短可还原表示（0.1 → "0.1"）。
    public static func string(_ value: Double) -> String {
        if value.isNaN { return "NaN" }
        if value.isInfinite { return value > 0 ? "Infinity" : "-Infinity" }
        if value == 0 { return "0" }
        if value == value.rounded(), abs(value) < 1e21 {
            return String(format: "%.0f", value)
        }
        return "\(value)"
    }

    /// `Number(text)`，用于表单输入：空白返回 nil（调用方给默认值）。
    public static func number(_ text: String?) -> Double? {
        guard let text else { return nil }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty { return nil }
        return Double(trimmed)
    }

    /// `a || b`：a 为 nil、0 或 NaN 时取 b。
    public static func or(_ value: Double?, _ fallback: Double?) -> Double? {
        if let value, value != 0, !value.isNaN { return value }
        return fallback
    }

    /// 小程序里排序比较器的 `x || y`：x 为 0 或 NaN 时继续比较下一项。
    static func compareChain(_ values: [Double]) -> Double {
        for value in values where value != 0 && !value.isNaN {
            return value
        }
        return 0
    }

    /// `Date.parse`：支持 "2026-06-01"（按 UTC）和带时区/小数秒的 ISO 时间（Supabase 会返回微秒）。
    public static func parseDate(_ text: String) -> Date? {
        let pattern = #"^(\d{4})-(\d{2})-(\d{2})(?:[T ](\d{2}):(\d{2})(?::(\d{2})(?:\.(\d+))?)?)?\s*(Z|[+-]\d{2}(?::?\d{2})?)?$"#
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return nil }
        let trimmed = text.trimmingCharacters(in: .whitespaces)
        let range = NSRange(trimmed.startIndex..., in: trimmed)
        guard let match = regex.firstMatch(in: trimmed, range: range) else { return nil }
        func group(_ index: Int) -> String? {
            let groupRange = match.range(at: index)
            guard groupRange.location != NSNotFound, let swiftRange = Range(groupRange, in: trimmed) else { return nil }
            return String(trimmed[swiftRange])
        }
        var components = DateComponents()
        components.year = Int(group(1)!)
        components.month = Int(group(2)!)
        components.day = Int(group(3)!)
        let hasTime = group(4) != nil
        components.hour = Int(group(4) ?? "0")
        components.minute = Int(group(5) ?? "0")
        components.second = Int(group(6) ?? "0")
        var calendar = Calendar(identifier: .gregorian)
        if let zone = group(8) {
            calendar.timeZone = zone == "Z" ? TimeZone(identifier: "UTC")! : (timeZone(fromOffset: zone) ?? TimeZone(identifier: "UTC")!)
        } else {
            // JS：只有日期按 UTC，带时间但没时区按本地时间。
            calendar.timeZone = hasTime ? .current : TimeZone(identifier: "UTC")!
        }
        guard let base = calendar.date(from: components) else { return nil }
        if let fraction = group(7), let value = Double("0." + fraction) {
            return base.addingTimeInterval((value * 1000).rounded(.down) / 1000)
        }
        return base
    }

    private static func timeZone(fromOffset text: String) -> TimeZone? {
        let sign: Int = text.hasPrefix("-") ? -1 : 1
        let digits = text.dropFirst().replacingOccurrences(of: ":", with: "")
        guard digits.count >= 2, let hours = Int(digits.prefix(2)) else { return nil }
        let minutes = digits.count >= 4 ? Int(digits.dropFirst(2).prefix(2)) ?? 0 : 0
        return TimeZone(secondsFromGMT: sign * (hours * 3600 + minutes * 60))
    }
}

/// 稳定排序（JS 的 Array.prototype.sort 是稳定的）；比较结果 < 0 表示 a 在前。
extension Array {
    func jsSorted(by compare: (Element, Element) -> Double) -> [Element] {
        enumerated()
            .sorted { lhs, rhs in
                let result = compare(lhs.element, rhs.element)
                if result < 0 { return true }
                if result > 0 { return false }
                return lhs.offset < rhs.offset
            }
            .map(\.element)
    }
}

// MARK: - 宽松解码

/// 服务端/历史数据里数字有时是字符串、字段有时缺失；解码时尽量取值，取不到就当没有，不让整条数据解码失败。
extension KeyedDecodingContainer {
    func lenientDouble(_ key: Key) -> Double? {
        if let value = try? decodeIfPresent(Double.self, forKey: key) { return value.isFinite ? value : nil }
        if let text = try? decodeIfPresent(String.self, forKey: key) {
            guard let value = JS.number(text), value.isFinite else { return nil }
            return value
        }
        return nil
    }

    func lenientString(_ key: Key) -> String? {
        if let value = try? decodeIfPresent(String.self, forKey: key) { return value }
        if let value = try? decodeIfPresent(Double.self, forKey: key) { return JS.string(value) }
        return nil
    }

    func lenientBool(_ key: Key) -> Bool? {
        try? decodeIfPresent(Bool.self, forKey: key)
    }

    func lenient<T: Decodable>(_ type: T.Type, _ key: Key) -> T? {
        (try? decodeIfPresent(type, forKey: key)) ?? nil
    }
}

/// 解码数组时跳过解码失败的元素。
struct LossyArray<Element: Decodable>: Decodable {
    var elements: [Element]

    init(from decoder: Decoder) throws {
        var container = try decoder.unkeyedContainer()
        var result: [Element] = []
        while !container.isAtEnd {
            if let element = try? container.decode(Element.self) {
                result.append(element)
            } else {
                _ = try? container.decode(AnyDecodable.self)
            }
        }
        elements = result
    }
}

/// 用来跳过任意 JSON 值。
struct AnyDecodable: Decodable {
    init(from decoder: Decoder) throws {
        if var array = try? decoder.unkeyedContainer() {
            while !array.isAtEnd { _ = try? array.decode(AnyDecodable.self) }
            return
        }
        if let object = try? decoder.container(keyedBy: AnyCodingKey.self) {
            for key in object.allKeys { _ = try? object.decode(AnyDecodable.self, forKey: key) }
            return
        }
        _ = try? decoder.singleValueContainer()
    }
}

struct AnyCodingKey: CodingKey {
    var stringValue: String
    var intValue: Int?
    init(stringValue: String) { self.stringValue = stringValue }
    init?(intValue: Int) {
        self.stringValue = "\(intValue)"
        self.intValue = intValue
    }
}

extension String {
    /// JS `trim()`。
    var jsTrimmed: String { trimmingCharacters(in: .whitespacesAndNewlines) }

    /// JS `slice(0, n)`（按字符计数）。
    func prefixString(_ count: Int) -> String { String(prefix(count)) }
}
