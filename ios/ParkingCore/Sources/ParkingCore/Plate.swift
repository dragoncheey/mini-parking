import Foundation

/// 车牌输入（pages/vehicles/vehicles.js）。7 位是燃油车，8 位是新能源车。
public enum Plate {
    public static let maxLength = 8

    public static let provinceKeys: [[String]] = [
        ["京", "津", "沪", "渝", "冀", "豫", "云", "辽", "黑", "湘"],
        ["皖", "鲁", "新", "苏", "浙", "赣", "鄂", "桂", "甘", "晋"],
        ["蒙", "陕", "吉", "闽", "贵", "粤", "青", "藏", "川", "宁"],
        ["琼", "港", "澳", "台"]
    ]

    public static let letterKeys: [[String]] = [
        ["0", "1", "2", "3", "4", "5", "6", "7", "8", "9"],
        ["Q", "W", "E", "R", "T", "Y", "U", "P", "A", "S"],
        ["D", "F", "G", "H", "J", "K", "L", "Z", "X", "C"],
        ["V", "B", "N", "M", "学", "警", "港", "澳"]
    ]

    public static let firstLetterKeys: [[String]] = [
        ["Q", "W", "E", "R", "T", "Y", "U", "P", "A", "S"],
        ["D", "F", "G", "H", "J", "K", "L", "Z", "X", "C"],
        ["V", "B", "N", "M"]
    ]

    static let specialSuffixKeys: Set<String> = ["学", "警", "港", "澳"]

    public static func normalize(_ raw: String) -> String {
        let cleaned = raw.uppercased().filter { !["·", " ", "-", "\t", "\n"].contains($0) && !$0.isWhitespace }
        return String(cleaned.prefix(maxLength))
    }

    /// 「苏A·12345」。
    public static func format(_ plate: String) -> String {
        let normalized = normalize(plate)
        guard normalized.count > 2 else { return normalized }
        return "\(normalized.prefix(2))·\(normalized.dropFirst(2))"
    }

    public static func detectType(_ plate: String) -> VehicleType {
        normalize(plate).count == maxLength ? .newEnergy : .fuel
    }

    /// 校验；没问题返回 nil。
    public static func validate(_ plate: String) -> String? {
        let normalized = normalize(plate)
        if normalized.count != 7 && normalized.count != 8 { return "请输入完整车牌" }
        let pattern = #"^[\x{4e00}-\x{9fa5}][A-Z][A-Z0-9\x{4e00}-\x{9fa5}]{5,6}$"#
        if normalized.range(of: pattern, options: .regularExpression) == nil { return "车牌格式不正确" }
        return nil
    }

    static func canUseKey(_ key: String, at index: Int) -> Bool {
        if index == 0 { return false }
        let isLetter = key.count == 1 && key.range(of: "^[A-Z]$", options: .regularExpression) != nil
        if index == 1 { return isLetter }
        let isAlphanumeric = key.count == 1 && key.range(of: "^[A-Z0-9]$", options: .regularExpression) != nil
        return isAlphanumeric || specialSuffixKeys.contains(key)
    }
}

/// 车牌键盘的编辑状态：当前车牌和光标所在格。
public struct PlateEditor: Hashable, Sendable {
    public private(set) var plate: String = ""
    public private(set) var activeIndex: Int = 0

    public init(plate: String = "") {
        let normalized = Plate.normalize(plate)
        update(normalized, focus: max(0, normalized.count - 1))
    }

    public var vehicleType: VehicleType { Plate.detectType(plate) }
    public var isProvinceMode: Bool { activeIndex == 0 }
    public var characters: [String] {
        let chars = plate.map(String.init)
        return (0..<Plate.maxLength).map { $0 < chars.count ? chars[$0] : "" }
    }

    public mutating func focus(_ index: Int) {
        update(plate, focus: min(index, plate.count))
    }

    public mutating func tap(_ key: String) {
        var chars = plate.map(String.init)
        if activeIndex == 0 {
            if chars.isEmpty { chars.append(key) } else { chars[0] = key }
            update(chars.joined(), focus: 1)
            return
        }
        guard Plate.canUseKey(key, at: activeIndex) else { return }
        if activeIndex < chars.count {
            chars[activeIndex] = key
        } else {
            chars.append(key)
        }
        update(chars.joined(), focus: min(activeIndex + 1, Plate.maxLength - 1))
    }

    public mutating func deleteBackward() {
        var chars = plate.map(String.init)
        let hasCurrentValue = activeIndex < chars.count
        let deleteIndex = hasCurrentValue ? activeIndex : max(0, activeIndex - 1)
        if chars.indices.contains(deleteIndex) { chars.remove(at: deleteIndex) }
        update(chars.joined(), focus: max(0, deleteIndex))
    }

    private mutating func update(_ rawPlate: String, focus: Int) {
        plate = Plate.normalize(rawPlate)
        let maxFocusIndex = min(plate.count, Plate.maxLength - 1)
        activeIndex = min(maxFocusIndex, max(0, focus))
    }
}
