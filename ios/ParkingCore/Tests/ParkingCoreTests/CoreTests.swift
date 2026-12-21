import Foundation
import Testing
@testable import ParkingCore

struct JSCompatTests {
    @Test func toFixedRoundsHalfUpLikeJavaScript() {
        #expect(JS.toFixed(1.25, 1) == "1.3")
        #expect(JS.toFixed(1.35, 1) == "1.4")
        #expect(JS.toFixed(1.005, 2) == "1.00")
        #expect(JS.toFixed(0.125, 2) == "0.13")
        #expect(JS.toFixed(9.96, 1) == "10.0")
        #expect(JS.toFixed(0, 1) == "0.0")
        #expect(JS.toFixed(99.999, 2) == "100.00")
    }

    @Test func numberToStringLikeJavaScript() {
        #expect(JS.string(10) == "10")
        #expect(JS.string(2.5) == "2.5")
        #expect(JS.string(0.1 + 0.2) == "0.30000000000000004")
        #expect(JS.string(-0.0) == "0")
        #expect(JS.string(121.4737) == "121.4737")
    }

    @Test func mathRoundLikeJavaScript() {
        #expect(JS.round(2.5) == 3)
        #expect(JS.round(-2.5) == -2)
        #expect(JS.round(-2.6) == -3)
    }

    @Test func parsesSupabaseAndDateOnlyTimestamps() {
        let micro = JS.parseDate("2026-12-20T08:15:30.123456+00:00")!
        #expect(abs(micro.timeIntervalSince1970 - 1_797_754_530.123) < 0.0005)
        let dateOnly = JS.parseDate("2026-06-01")!
        #expect(dateOnly.timeIntervalSince1970 == 1_780_272_000)
        #expect(JS.parseDate("2026-12-21T04:00:00.000Z")!.timeIntervalSince1970 == 1_797_825_600)
        #expect(JS.parseDate("not a date") == nil)
    }
}

struct ChinaCoordinateTests {
    @Test func convertsWgsToGcjInsideChinaOnly() {
        let tiananmenWgs = Coordinate(latitude: 39.907333, longitude: 116.391083)
        let gcj = ChinaCoordinate.wgs84ToGcj02(tiananmenWgs)
        let shift = Geo.distanceMeters(tiananmenWgs, gcj)!
        #expect(shift > 300 && shift < 800)
        let back = ChinaCoordinate.gcj02ToWgs84(gcj)
        #expect(Geo.distanceMeters(back, tiananmenWgs)! < 1)

        let tokyo = Coordinate(latitude: 35.6812, longitude: 139.7671)
        #expect(ChinaCoordinate.wgs84ToGcj02(tokyo) == tokyo)
    }
}

struct DecodingTests {
    static let serverLot = """
    {
      "id": "8d3a",
      "name": "翠苑小区",
      "address": "翠苑路 1 号",
      "source": "user",
      "updatedAt": "2026-12-20T08:15:30.123456+00:00",
      "createdAt": "2026-12-01T00:00:00+00:00",
      "confidence": 57,
      "rawConfidence": 57,
      "availability": "medium",
      "parkingType": "offstreet",
      "location": { "latitude": 31.2321, "longitude": 121.4751 },
      "entrances": [
        { "kind": "entrance", "name": "北门", "latitude": 31.2329, "longitude": 121.4751, "note": "" },
        { "kind": "gate", "name": "", "latitude": "31.2316", "longitude": 121.4745 },
        { "kind": "exit", "latitude": null, "longitude": 121.4 }
      ],
      "area": [],
      "access": { "entrance": "入口待补充", "walkingPenaltyMinutes": 0, "tags": [] },
      "pricing": { "chargeType": "hourly", "freeMinutes": 15, "billingUnitMinutes": 60, "unitPrice": 4,
                   "pricingByVehicle": { "new_energy": { "freeMinutes": 120, "notes": "新能源两小时免费" } } },
      "evidence": { "photos": [{ "path": "https://x/1.jpg", "uploadedUrl": "https://x/1.jpg", "storageBucket": "b", "storagePath": "p" }, "https://x/2.jpg"],
                    "recognitionStatus": "已上传现场图片", "recognitionWarnings": [] },
      "ownerId": "apple:001",
      "owner": { "id": "apple:001", "nickname": "老王", "avatarUrl": "", "avatarText": "老", "avatarColor": "#166a5b" },
      "openReports": 2,
      "voteStats": { "up": 3, "down": 1, "total": 4, "score": 2, "currentUserVote": "" },
      "routes": { "provider": "tencent", "walking": [{ "entranceIndex": 0, "meters": 410.4, "seconds": 330 }, { "entranceIndex": "x", "meters": 1 }], "driving": [] }
    }
    """

    @Test func decodesServerLot() throws {
        let lot = try JSONDecoder().decode(ParkingLot.self, from: Data(Self.serverLot.utf8))
        #expect(lot.id == "8d3a")
        #expect(lot.entrances.count == 2)
        #expect(lot.entrances[1].kind == .both)
        #expect(lot.entrances[1].latitude == 31.2316)
        #expect(lot.access.hasEntranceTip == false)
        #expect(lot.pricing.pricingByVehicle?["new_energy"]?.freeMinutes == 120)
        #expect(lot.evidencePhotos.map(\.uploadedUrl) == ["https://x/1.jpg", "https://x/2.jpg"])
        #expect(lot.owner.nickname == "老王")
        #expect(lot.voteStats == VoteStats(up: 3, down: 1))
        #expect(lot.openReports == 2)
        #expect(lot.routes?.walking.count == 1)
        #expect(lot.routes?.walking.first?.meters == 410)
    }

    @Test func decodesRawRowFallbacks() throws {
        let raw = """
        { "id": 12, "name": "老数据", "latitude": "31.2", "longitude": 121.4, "credibility": 70,
          "entrance_tip": "东门", "walk_extra_minutes": 3, "owner_openid": "wx-1", "owner_nickname": "",
          "evidence_photos": ["https://x/a.png"], "upvotes": 2, "downvotes": "1", "pricing": null,
          "entrances": "[{\\"kind\\":\\"exit\\",\\"latitude\\":31.2,\\"longitude\\":121.4}]" }
        """
        let lot = try JSONDecoder().decode(ParkingLot.self, from: Data(raw.utf8))
        #expect(lot.id == "12")
        #expect(lot.location == Coordinate(latitude: 31.2, longitude: 121.4))
        #expect(lot.confidence == 70)
        #expect(lot.access.entrance == "东门")
        #expect(lot.access.walkingPenaltyMinutes == 3)
        #expect(lot.ownerId == "wx-1")
        #expect(lot.owner.nickname == "用户分享")
        #expect(lot.voteStats == VoteStats(up: 2, down: 1))
        #expect(lot.entrances.first?.kind == .exit)
        #expect(Pricing.isPricingKnown(lot.pricing) == false)
    }

    @Test func decodesVehiclesAndUsers() throws {
        let vehicles = try JSONDecoder().decode([Vehicle].self, from: Data(#"[{"id": 7, "plate": "苏A123456", "type": "new_energy"}, {"id": "8", "plate": "沪B12345", "type": "truck"}]"#.utf8))
        #expect(vehicles.map(\.id) == ["7", "8"])
        #expect(vehicles.map(\.vehicleType) == [.newEnergy, .fuel])
        #expect(vehicles[0].plateDisplay == "苏A·123456")

        let user = try JSONDecoder().decode(AppUser.self, from: Data(#"{"id": 3, "openid": "apple:abc", "nickname": "", "avatar_url": "https://x/a.jpg"}"#.utf8))
        #expect(user.id == "apple:abc")
        #expect(user.avatarUrl == "https://x/a.jpg")
        #expect(user.displayName == "停车用户")
    }

    @Test func formFromLotRoundTripsPricing() throws {
        let lot = try JSONDecoder().decode(ParkingLot.self, from: Data(Self.serverLot.utf8))
        let form = LotFormState(lot: lot)
        #expect(form.entrance == "", "占位文字「入口待补充」不应回填到输入框")
        #expect(form.parkingType == "offstreet")
        #expect(form.availability == .medium)
        #expect(form.newEnergyEnabled)
        #expect(form.newEnergyFreeMinutes == "120")
        #expect(form.freeMinutes == "15")
        #expect(form.unitPrice == "4")
        #expect(form.validate() == nil)
        let pricing = form.pricing
        #expect(Pricing.fee(durationMinutes: 180, pricing: pricing) == Pricing.fee(durationMinutes: 180, pricing: lot.pricing))
        #expect(Pricing.fee(durationMinutes: 180, pricing: pricing, vehicleType: "new_energy") == Pricing.fee(durationMinutes: 180, pricing: lot.pricing, vehicleType: "new_energy"))
    }

    @Test func recognitionFormDropsNewEnergyFieldsWhenDisabled() throws {
        var form = LotFormState()
        form.name = "A"
        let encoded = String(data: try JSONEncoder().encode(form.recognitionForm), encoding: .utf8)!
        #expect(!encoded.contains("newEnergy"))
        form.newEnergyEnabled = true
        let enabled = String(data: try JSONEncoder().encode(form.recognitionForm), encoding: .utf8)!
        #expect(enabled.contains("newEnergyFreeMinutes"))
    }
}
