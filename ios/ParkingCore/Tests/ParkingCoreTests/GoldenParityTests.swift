import Foundation
import Testing
@testable import ParkingCore

/// 逐项比对 JS 版（小程序 utils）算出的参考结果：Fixtures/golden.json 由
/// `node ios/scripts/generate-core-fixtures.js` 生成。
struct GoldenParityTests {
    static let golden: [String: Any] = {
        let url = Bundle.module.url(forResource: "golden", withExtension: "json", subdirectory: "Fixtures")!
        let data = try! Data(contentsOf: url)
        return try! JSONSerialization.jsonObject(with: data) as! [String: Any]
    }()

    static var now: Date { JS.parseDate(golden["now"] as! String)! }

    static func json(_ value: Any) -> Data {
        try! JSONSerialization.data(withJSONObject: value, options: [.fragmentsAllowed, .sortedKeys])
    }

    static func decode<T: Decodable>(_ type: T.Type, _ value: Any) throws -> T {
        try JSONDecoder().decode(type, from: json(value))
    }

    /// 把 Encodable 转成 JSONSerialization 的对象，方便和 JS 输出整体比较。
    static func object<T: Encodable>(_ value: T) -> NSObject {
        let data = try! JSONEncoder().encode(value)
        return try! JSONSerialization.jsonObject(with: data, options: .fragmentsAllowed) as! NSObject
    }

    static func double(_ value: Any?) -> Double? {
        guard let number = value as? NSNumber, !(value is NSNull) else { return nil }
        return number.doubleValue
    }

    static var lots: [ParkingLot] {
        (golden["lots"] as! [Any]).map { try! decode(ParkingLot.self, $0) }
    }

    // MARK: - 计费

    @Test func pricingMatchesJavaScript() throws {
        let durations = (Self.golden["durations"] as! [NSNumber]).map(\.doubleValue)
        for rawCase in Self.golden["pricingCases"] as! [[String: Any]] {
            let rule = try Self.decode(PricingRule.self, rawCase["pricing"]!)
            for result in rawCase["results"] as! [[String: Any]] {
                let vehicleType = result["vehicleType"] as? String
                let context = "\(rawCase["pricing"]!) vehicle=\(vehicleType ?? "-")"
                #expect(Pricing.isPricingKnown(rule, vehicleType: vehicleType) == (result["known"] as! Bool), "\(context)")
                #expect(Pricing.describe(rule, vehicleType: vehicleType) == (result["description"] as! String), "\(context)")
                let fees = (result["fees"] as! [NSNumber]).map(\.doubleValue)
                for (minutes, expected) in zip(durations, fees) {
                    #expect(Pricing.fee(durationMinutes: minutes, pricing: rule, vehicleType: vehicleType) == expected, "\(context) minutes=\(minutes)")
                }
            }
        }
    }

    @Test func formattingMatchesJavaScript() {
        for item in Self.golden["money"] as! [[String: Any]] {
            #expect(Pricing.formatMoney(Self.double(item["value"])) == (item["text"] as! String))
        }
        for item in Self.golden["durationTexts"] as! [[String: Any]] {
            #expect(Pricing.formatDuration(Self.double(item["value"])!) == (item["text"] as! String))
        }
        for item in Self.golden["distanceTexts"] as! [[String: Any]] {
            #expect(Geo.formatDistance(Self.double(item["value"])) == (item["text"] as! String), "\(String(describing: item["value"]))")
        }
        for item in Self.golden["areaSizes"] as! [[String: Any]] {
            #expect(Area.formatSize(Self.double(item["value"])!) == (item["text"] as! String))
        }
    }

    // MARK: - 地理、范围

    @Test func distancesMatchJavaScript() throws {
        for pair in Self.golden["geoPairs"] as! [[String: Any]] {
            let a = try Self.decode(Coordinate.self, pair["a"]!)
            let b = try Self.decode(Coordinate.self, pair["b"]!)
            #expect(Geo.distanceMeters(a, b) == Self.double(pair["meters"]))
        }
    }

    @Test func areaMatchesJavaScript() throws {
        let center = try Self.decode(Coordinate.self, Self.golden["areaCenter"]!)
        for item in Self.golden["areaCases"] as! [[String: Any]] {
            let input = try Self.decode([Coordinate].self, item["input"]!)
            let expectedNormalized = try Self.decode([Coordinate].self, item["normalized"]!)
            #expect(Area.normalize(input) == expectedNormalized)
            let squareMeters = Self.double(item["squareMeters"])!
            #expect(abs(Area.squareMeters(input) - squareMeters) <= max(1e-6, squareMeters * 1e-9))
            #expect(Area.isSelfIntersecting(input) == (item["selfIntersecting"] as! Bool))
            let validation = item["validation"] as! String
            #expect(Area.validate(center: center, input) == (validation.isEmpty ? nil : validation))
            #expect(Area.formatSize(Area.squareMeters(input)) == (item["sizeText"] as! String))
            let focus = try Self.decode([Coordinate].self, item["focusPoints"]!)
            let actualFocus = Area.focusPoints(location: center, area: input, entrances: [])
            #expect(actualFocus.count == focus.count)
            for (actual, expected) in zip(actualFocus, focus) {
                #expect(abs(actual.latitude - expected.latitude) < 1e-9 && abs(actual.longitude - expected.longitude) < 1e-9)
            }
        }
    }

    // MARK: - 路线、导航

    @Test func routesMatchJavaScript() throws {
        let destination = try Self.decode(Coordinate.self, Self.golden["destination"]!)
        let lotsById = Dictionary(uniqueKeysWithValues: Self.lots.map { ($0.id, $0) })

        func legObject(_ leg: WalkingLeg?) -> [String: Any]? {
            leg.map { ["entranceIndex": $0.entranceIndex, "meters": $0.meters, "seconds": $0.seconds, "source": $0.source.rawValue] }
        }
        func expectLeg(_ actual: [String: Any]?, _ expected: Any?, _ context: String) {
            guard let expected = expected as? [String: Any] else {
                #expect(actual == nil, "\(context)")
                return
            }
            guard let actual else {
                Issue.record("missing leg \(context)")
                return
            }
            #expect((actual["entranceIndex"] as! Int) == (expected["entranceIndex"] as! Int), "\(context)")
            #expect(Self.double(actual["meters"]) == Self.double(expected["meters"]), "\(context)")
            #expect(Self.double(actual["seconds"]) == Self.double(expected["seconds"]), "\(context)")
        }

        for item in Self.golden["routeCases"] as! [[String: Any]] {
            let id = item["id"] as! String
            let lot = lotsById[id]!
            let summary = Routes.summarize(lot, destination: destination)
            expectLeg(legObject(summary.walking), item["walking"], "\(id) walking")
            let expectedLegs = item["walkingLegs"] as! [Any]
            #expect(summary.walkingLegs.count == expectedLegs.count, "\(id)")
            for (leg, expected) in zip(summary.walkingLegs, expectedLegs) {
                expectLeg(legObject(leg), expected, "\(id) leg")
                #expect(leg.source.rawValue == ((expected as! [String: Any])["source"] as! String))
            }
            expectLeg(summary.driving.map { ["entranceIndex": $0.entranceIndex, "meters": $0.meters, "seconds": $0.seconds as Any] }, item["driving"], "\(id) driving")

            let ranked = item["rankedEntrances"] as! [[String: Any]]
            #expect(summary.rankedEntrances.map(\.index) == ranked.map { $0["index"] as! Int }, "\(id)")
            #expect(summary.rankedEntrances.map(\.label) == ranked.map { $0["label"] as! String }, "\(id)")
            #expect(summary.rankedEntrances.map(\.cost) == ranked.map { Self.double($0["cost"]) }, "\(id)")
            #expect(summary.recommendedEntrance?.index == (item["recommendedEntrance"] as? Int), "\(id)")

            // 小程序的「微信位置页」在 iOS 里叫「导航到停车场」；「复制坐标」是单独的按钮。
            // 没有坐标的停车场在 iOS 上不给导航选项（小程序会在点击后提示「缺少坐标」）。
            let expectedLabels = lot.hasLocation
                ? (item["navigationLabels"] as! [String])
                    .filter { $0 != "复制坐标" }
                    .map { $0 == "微信位置页" ? "导航到停车场" : $0 }
                : []
            #expect(Navigation.targets(for: lot, destination: destination).map(\.title) == expectedLabels, "\(id)")
            if let copied = item["copiedText"] as? String {
                #expect(Navigation.copiedText(for: lot) == copied, "\(id)")
            }
            #expect(Routes.drivingText(summary.driving) == (item["drivingText"] as! String), "\(id)")
            #expect(summary.walkingLegs.map(Routes.walkingLegText) == (item["walkingTexts"] as! [String]), "\(id)")
        }
    }

    // MARK: - 推荐

    @Test func recommendationsMatchJavaScript() throws {
        let lots = Self.lots
        for scenarioCase in Self.golden["recommendationCases"] as! [[String: Any]] {
            let scenario = scenarioCase["scenario"] as! [String: Any]
            let destination = scenario["destination"] is NSNull ? nil : try Self.decode(Coordinate.self, scenario["destination"]!)
            let list = Recommendations.recommend(
                lots: lots,
                durationMinutes: Self.double(scenario["durationMinutes"])!,
                destination: destination,
                searchRadiusMeters: Self.double(scenario["searchRadiusMeters"])!,
                vehicleType: scenario["vehicleType"] as? String,
                now: Self.now
            )
            let expected = scenarioCase["results"] as! [[String: Any]]
            let context = "\(scenario)"
            #expect(list.map(\.id) == expected.map { $0["id"] as! String }, "\(context)")
            for (item, exp) in zip(list, expected) {
                let c = "\(context) \(item.id)"
                #expect(item.fee == Self.double(exp["fee"]), "\(c) fee")
                #expect(item.priceKnown == (exp["priceKnown"] as! Bool), "\(c)")
                #expect(item.feeText == (exp["feeText"] as! String), "\(c)")
                #expect(item.durationText == (exp["durationText"] as! String), "\(c)")
                #expect(item.distanceMeters == Self.double(exp["distanceMeters"]), "\(c) distance")
                #expect(item.distanceText == (exp["distanceText"] as! String), "\(c)")
                #expect(item.distanceSource.rawValue == (exp["distanceSource"] as! String), "\(c)")
                #expect(item.walkingMinutes == Self.double(exp["walkingMinutes"]), "\(c)")
                #expect(item.walkSummaryText == (exp["walkSummaryText"] as! String), "\(c)")
                #expect(item.drivingMeters == Self.double(exp["drivingMeters"]), "\(c)")
                #expect(item.drivingMinutes == Self.double(exp["drivingMinutes"]), "\(c)")
                #expect(item.drivingText == (exp["drivingText"] as! String), "\(c)")
                #expect(item.recommendedEntranceIndex == (exp["recommendedEntranceIndex"] as? Int), "\(c)")
                #expect(item.recommendedEntranceLabel == (exp["recommendedEntranceLabel"] as! String), "\(c)")
                #expect(item.routeHintText == (exp["routeHintText"] as! String), "\(c)")
                #expect(item.pricingText == (exp["pricingText"] as! String), "\(c)")
                #expect(item.radiusDistanceMeters == Self.double(exp["radiusDistanceMeters"]), "\(c)")
                #expect(item.score == Self.double(exp["score"]), "\(c) score")
                #expect(item.tags == (exp["tags"] as! [String]), "\(c)")
                #expect(item.rank == (exp["rank"] as! Int), "\(c)")
                #expect(item.isBest == (exp["isBest"] as! Bool), "\(c)")
                #expect(item.reason == (exp["reason"] as! String), "\(c)")
            }
            #expect(Recommendations.summary(list) == (scenarioCase["summary"] as! String), "\(context)")
            let sorted = scenarioCase["sorted"] as! [String: [String]]
            for mode in SortMode.allCases {
                #expect(Recommendations.sort(list, mode: mode).map(\.id) == sorted[mode.rawValue]!, "\(context) \(mode)")
            }
        }
    }

    // MARK: - 表单

    @Test func lotFormMatchesJavaScript() throws {
        for item in Self.golden["formCases"] as! [[String: Any]] {
            let form = try Self.decode(LotFormState.self, item["form"]!)
            let context = "\(item["form"]!)"
            #expect(form.validate() == (item["validation"] as? String), "\(context)")
            #expect(form.isPriceFilled == (item["priceFilled"] as! Bool), "\(context)")
            let payload = Self.object(form.payload(evidencePhotos: []))
            let expected = (item["payload"] as! NSDictionary)
            #expect(payload.isEqual(expected), "\(context)\nswift: \(payload)\njs: \(expected)")
            #expect(form.pricePreview.map(\.feeText) == (item["pricePreview"] as! [String]), "\(context)")
        }
    }

    @Test func recognitionFillsFormLikeJavaScript() throws {
        for item in Self.golden["recognitionCases"] as! [[String: Any]] {
            var form = try Self.decode(LotFormState.self, item["form"]!)
            let recognition = try Self.decode(RecognitionResult.self, item["recognition"]!)
            form.apply(recognition)
            let actual = Self.object(form)
            let expected = item["result"] as! NSDictionary
            #expect(actual.isEqual(expected), "case \(item["index"]!)\nswift: \(actual)\njs: \(expected)")
        }
    }

    // MARK: - 车牌

    @Test func plateKeyboardMatchesJavaScript() {
        for item in Self.golden["plateCases"] as! [[String: Any]] {
            var editor = PlateEditor()
            let keys = item["keys"] as! [String]
            let steps = item["steps"] as! [[String: Any]]
            for (key, step) in zip(keys, steps) {
                if key.hasPrefix("focus:") {
                    editor.focus(Int(key.dropFirst(6))!)
                } else if key == "删除" {
                    editor.deleteBackward()
                } else {
                    editor.tap(key)
                }
                #expect(editor.plate == (step["plate"] as! String), "\(keys) after \(key)")
                #expect(editor.activeIndex == (step["activeIndex"] as! Int), "\(keys) after \(key)")
            }
            #expect(Plate.format(editor.plate) == (item["display"] as! String))
            #expect(editor.vehicleType.rawValue == (item["vehicleType"] as! String))
            #expect(Plate.validate(editor.plate) == (item["validation"] as? String))
        }
    }
}
