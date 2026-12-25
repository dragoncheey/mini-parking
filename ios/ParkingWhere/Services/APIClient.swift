import Foundation
import ParkingCore

/// 接口错误：带上服务端返回的 code 和 requestId，方便对照服务端日志排查。
struct APIError: LocalizedError {
    var statusCode: Int?
    var code: String
    var message: String
    var requestId: String

    var errorDescription: String? { message }

    var isUnauthorized: Bool { statusCode == 401 }

    /// 给用户看的简短说明。
    var userMessage: String {
        if statusCode == nil { return "网络不可用，请稍后重试" }
        switch code {
        case "PLATE_DUPLICATED": return "车牌已存在"
        case "ENTRANCE_TOO_FAR", "AREA_INVALID": return message
        case "LOGIN_NOT_CONFIGURED", "LOGIN_UNAVAILABLE": return "登录服务暂时不可用"
        case "APPLE_LOGIN_FAILED": return "Apple 登录校验失败，请重试"
        case "PASSPHRASE_INVALID": return "口令不对"
        case "LOGIN_RATE_LIMITED": return "输错次数太多，请 15 分钟后再试"
        default: return message.count > 60 ? String(message.prefix(57)) + "..." : message
        }
    }
}

struct LoginResponse: Decodable {
    var token: String
    var user: AppUser
}

struct LotDetailResponse: Decodable {
    var lot: ParkingLot?
    var userVote: String?
    var reports: ReportSummary

    enum CodingKeys: String, CodingKey { case data, userVote, reports }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        lot = try? c.decodeIfPresent(ParkingLot.self, forKey: .data)
        userVote = try? c.decodeIfPresent(String.self, forKey: .userVote)
        reports = (try? c.decodeIfPresent(ReportSummary.self, forKey: .reports)) ?? ReportSummary()
    }
}

struct UploadResponse: Decodable {
    var uploadedUrl: String?
    var url: String?
    var storageBucket: String?
    var storagePath: String?

    var photo: EvidencePhoto? {
        guard let address = uploadedUrl ?? url, !address.isEmpty else { return nil }
        return EvidencePhoto(uploadedUrl: address, storageBucket: storageBucket ?? "", storagePath: storagePath ?? "")
    }
}

struct VoteResult: Decodable {
    var upvotes: Int
    var downvotes: Int
}

private struct DataEnvelope<T: Decodable>: Decodable {
    var data: T
}

/// 解码列表时跳过个别坏数据，不让整页加载失败。
private struct LossyList<T: Decodable>: Decodable {
    var items: [T]
    init(from decoder: Decoder) throws {
        var container = try decoder.unkeyedContainer()
        var items: [T] = []
        while !container.isAtEnd {
            if let item = try? container.decode(T.self) {
                items.append(item)
            } else {
                _ = try? container.decode(Skip.self)
            }
        }
        self.items = items
    }
    /// 什么都不读，只让容器前进到下一个元素（任何 JSON 值都能「解码」成功）。
    private struct Skip: Decodable {
        init(from decoder: Decoder) throws {}
    }
}

private struct ErrorBody: Decodable {
    var error: String?
    var code: String?
    var requestId: String?
}

/// 后端 REST 接口（server/index.js）。
@MainActor
final class APIClient {
    var tokenProvider: () -> String? = { nil }
    /// 带着 token 却收到 401：登录过期。
    var onUnauthorized: () -> Void = {}

    private let session: URLSession
    private let encoder = JSONEncoder()
    private let decoder = JSONDecoder()

    init(session: URLSession = .shared) {
        self.session = session
    }

    // MARK: - 通用请求

    private func makeRequest(_ method: String, _ path: String, query: [URLQueryItem], timeout: TimeInterval) -> URLRequest {
        var components = URLComponents(url: AppConfig.baseURL.appendingPathComponent(path), resolvingAgainstBaseURL: false)!
        if !query.isEmpty { components.queryItems = query }
        var request = URLRequest(url: components.url!, timeoutInterval: timeout)
        request.httpMethod = method
        request.setValue("ios-\(UUID().uuidString.prefix(8))", forHTTPHeaderField: "X-Request-Id")
        if let token = tokenProvider(), !token.isEmpty {
            request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        }
        return request
    }

    private func perform(_ request: URLRequest) async throws -> Data {
        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await session.data(for: request)
        } catch {
            throw APIError(statusCode: nil, code: "NETWORK", message: "网络请求失败", requestId: "")
        }
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard (200..<300).contains(status) else {
            let body = try? decoder.decode(ErrorBody.self, from: data)
            let error = APIError(
                statusCode: status,
                code: body?.code ?? "",
                message: body?.error ?? "请求失败",
                requestId: body?.requestId ?? request.value(forHTTPHeaderField: "X-Request-Id") ?? ""
            )
            if status == 401, request.value(forHTTPHeaderField: "Authorization") != nil {
                onUnauthorized()
            }
            throw error
        }
        return data
    }

    private func send<Response: Decodable>(
        _ method: String,
        _ path: String,
        query: [URLQueryItem] = [],
        body: (any Encodable)? = nil,
        timeout: TimeInterval = AppConfig.requestTimeout,
        as type: Response.Type
    ) async throws -> Response {
        var request = makeRequest(method, path, query: query, timeout: timeout)
        if let body {
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.httpBody = try encoder.encode(body)
        }
        let data = try await perform(request)
        do {
            return try decoder.decode(type, from: data)
        } catch {
            throw APIError(statusCode: 200, code: "BAD_RESPONSE", message: "服务返回的数据格式不对", requestId: "")
        }
    }

    private struct Empty: Decodable {}

    // MARK: - 登录与账号

    func appleLogin(identityToken: String, nonce: String, nickname: String) async throws -> LoginResponse {
        try await send("POST", "/api/auth/apple", body: ["identityToken": identityToken, "nonce": nonce, "nickname": nickname], as: LoginResponse.self)
    }

    /// 个人口令登录：口令在服务器的 PERSONAL_LOGIN_PASSPHRASE 里设置。
    func personalLogin(passphrase: String) async throws -> LoginResponse {
        try await send("POST", "/api/auth/personal", body: ["passphrase": passphrase], as: LoginResponse.self)
    }

    /// 本地开发用：非生产环境的后端会把 code 当作用户 ID。
    func developmentLogin(code: String) async throws -> LoginResponse {
        try await send("POST", "/api/login", body: ["code": code], as: LoginResponse.self)
    }

    func updateProfile(nickname: String? = nil, avatarUrl: String? = nil) async throws -> AppUser {
        struct Body: Encodable { var nickname: String?; var avatarUrl: String? }
        struct Response: Decodable { var user: AppUser }
        return try await send("PUT", "/api/profile", body: Body(nickname: nickname, avatarUrl: avatarUrl), as: Response.self).user
    }

    func deleteAccount(authorizationCode: String?) async throws {
        struct Body: Encodable { var authorizationCode: String? }
        _ = try await send("DELETE", "/api/account", body: Body(authorizationCode: authorizationCode), as: Empty.self)
    }

    // MARK: - 停车场

    /// destination 用来算步行路线，origin（当前位置）用来算驾车路线；服务端据此附上 routes。
    private func routeQuery(destination: Coordinate?, origin: Coordinate?) -> [URLQueryItem] {
        var items: [URLQueryItem] = []
        if let destination {
            items.append(URLQueryItem(name: "latitude", value: JS.string(destination.latitude)))
            items.append(URLQueryItem(name: "longitude", value: JS.string(destination.longitude)))
        }
        if let origin {
            items.append(URLQueryItem(name: "from_latitude", value: JS.string(origin.latitude)))
            items.append(URLQueryItem(name: "from_longitude", value: JS.string(origin.longitude)))
        }
        return items
    }

    func parkingLots(near destination: Coordinate, origin: Coordinate?, radiusMeters: Double) async throws -> [ParkingLot] {
        var query = routeQuery(destination: destination, origin: origin)
        query.append(URLQueryItem(name: "radius", value: JS.string(radiusMeters)))
        return try await send("GET", "/api/parking-lots", query: query, as: DataEnvelope<LossyList<ParkingLot>>.self).data.items
    }

    func parkingLot(id: String, destination: Coordinate?, origin: Coordinate?) async throws -> LotDetailResponse {
        try await send("GET", "/api/parking-lots/\(id)", query: routeQuery(destination: destination, origin: origin), as: LotDetailResponse.self)
    }

    func createLot(_ payload: LotPayload) async throws {
        _ = try await send("POST", "/api/parking-lots", body: payload, as: Empty.self)
    }

    func updateLot(id: String, _ payload: LotPayload) async throws {
        _ = try await send("PUT", "/api/parking-lots/\(id)", body: payload, as: Empty.self)
    }

    func deleteLot(id: String) async throws {
        _ = try await send("DELETE", "/api/parking-lots/\(id)", as: Empty.self)
    }

    func vote(lotId: String, up: Bool) async throws -> VoteResult {
        try await send("POST", "/api/parking-lots/\(lotId)/vote", body: ["type": up ? "up" : "down"], as: DataEnvelope<VoteResult>.self).data
    }

    func report(lotId: String, type: ReportType, note: String) async throws {
        _ = try await send("POST", "/api/parking-lots/\(lotId)/reports", body: ["type": type.rawValue, "note": note], as: Empty.self)
    }

    // MARK: - 车辆

    func vehicles() async throws -> [Vehicle] {
        try await send("GET", "/api/vehicles", as: DataEnvelope<LossyList<Vehicle>>.self).data.items
    }

    func addVehicle(plate: String, type: VehicleType) async throws -> Vehicle {
        try await send("POST", "/api/vehicles", body: ["plate": plate, "type": type.rawValue], as: DataEnvelope<Vehicle>.self).data
    }

    func updateVehicle(id: String, plate: String, type: VehicleType) async throws -> Vehicle {
        try await send("PUT", "/api/vehicles/\(id)", body: ["plate": plate, "type": type.rawValue], as: DataEnvelope<Vehicle>.self).data
    }

    func deleteVehicle(id: String) async throws {
        _ = try await send("DELETE", "/api/vehicles/\(id)", as: Empty.self)
    }

    // MARK: - 图片和识别

    /// multipart 上传到 /api/upload（服务端写入 Supabase Storage）。
    func uploadImage(_ jpeg: Data, filename: String = "evidence-\(UUID().uuidString).jpg") async throws -> EvidencePhoto {
        var request = makeRequest("POST", "/api/upload", query: [], timeout: AppConfig.requestTimeout)
        let boundary = "ParkingWhere-\(UUID().uuidString)"
        request.setValue("multipart/form-data; boundary=\(boundary)", forHTTPHeaderField: "Content-Type")
        var body = Data()
        body.append(Data("--\(boundary)\r\n".utf8))
        body.append(Data("Content-Disposition: form-data; name=\"file\"; filename=\"\(filename)\"\r\n".utf8))
        body.append(Data("Content-Type: image/jpeg\r\n\r\n".utf8))
        body.append(jpeg)
        body.append(Data("\r\n--\(boundary)--\r\n".utf8))
        request.httpBody = body
        let data = try await perform(request)
        guard let photo = (try? decoder.decode(UploadResponse.self, from: data))?.photo else {
            throw APIError(statusCode: 200, code: "BAD_RESPONSE", message: "图片上传失败：上传接口未返回图片地址", requestId: "")
        }
        return photo
    }

    func recognize(form: [String: RecognitionFormValue], textHint: String, photos: [EvidencePhoto]) async throws -> RecognitionResult {
        struct PhotoRef: Encodable {
            var index: Int
            var uploadedUrl: String
            var storageBucket: String
            var storagePath: String
            var mediaType = "image/jpeg"
        }
        struct Body: Encodable {
            var form: [String: RecognitionFormValue]
            var textHint: String
            var photoRefs: [PhotoRef]
        }
        struct Response: Decodable { var recognition: RecognitionResult }
        let refs = photos.enumerated().map {
            PhotoRef(index: $0.offset, uploadedUrl: $0.element.uploadedUrl, storageBucket: $0.element.storageBucket, storagePath: $0.element.storagePath)
        }
        return try await send(
            "POST",
            "/api/recognize-parking",
            body: Body(form: form, textHint: textHint, photoRefs: refs),
            timeout: AppConfig.recognitionTimeout,
            as: Response.self
        ).recognition
    }
}
