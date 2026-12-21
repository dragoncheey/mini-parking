import AuthenticationServices
import CryptoKit
import Foundation

/// 通过 Apple 登录用的 nonce：随机原文发给服务端，sha256 交给 Apple，服务端核对两者，防止 token 被截获重放。
struct AppleNonce {
    let raw: String
    var hashed: String {
        SHA256.hash(data: Data(raw.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    static func make() -> AppleNonce {
        var bytes = [UInt8](repeating: 0, count: 32)
        _ = SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes)
        return AppleNonce(raw: bytes.map { String(format: "%02x", $0) }.joined())
    }
}

struct AppleCredential {
    var identityToken: String
    var authorizationCode: String?
    var nickname: String
}

enum AppleSignInError: LocalizedError {
    case canceled
    case missingToken

    var errorDescription: String? {
        switch self {
        case .canceled: return "已取消"
        case .missingToken: return "没有拿到 Apple 登录凭证，请重试"
        }
    }
}

extension ASAuthorization {
    func appleCredential() throws -> AppleCredential {
        guard let credential = credential as? ASAuthorizationAppleIDCredential,
              let tokenData = credential.identityToken,
              let token = String(data: tokenData, encoding: .utf8) else {
            throw AppleSignInError.missingToken
        }
        // Apple 只在第一次授权时给姓名。中文名按「姓名」顺序拼。
        let name = [credential.fullName?.familyName, credential.fullName?.givenName]
            .compactMap { $0 }
            .joined()
        return AppleCredential(
            identityToken: token,
            authorizationCode: credential.authorizationCode.flatMap { String(data: $0, encoding: .utf8) },
            nickname: name
        )
    }
}

/// 不带按钮发起一次 Apple 登录（注销账号前重新确认身份，拿新的 authorizationCode 给服务端撤销授权）。
@MainActor
final class AppleReauthorization: NSObject, ASAuthorizationControllerDelegate, ASAuthorizationControllerPresentationContextProviding {
    private var continuation: CheckedContinuation<AppleCredential, Error>?

    func run(nonce: AppleNonce) async throws -> AppleCredential {
        let request = ASAuthorizationAppleIDProvider().createRequest()
        request.nonce = nonce.hashed
        let controller = ASAuthorizationController(authorizationRequests: [request])
        controller.delegate = self
        controller.presentationContextProvider = self
        return try await withCheckedThrowingContinuation { continuation in
            self.continuation = continuation
            controller.performRequests()
        }
    }

    nonisolated func authorizationController(controller: ASAuthorizationController, didCompleteWithAuthorization authorization: ASAuthorization) {
        let result = Result { try authorization.appleCredential() }
        MainActor.assumeIsolated {
            continuation?.resume(with: result)
            continuation = nil
        }
    }

    nonisolated func authorizationController(controller: ASAuthorizationController, didCompleteWithError error: Error) {
        let canceled = (error as? ASAuthorizationError)?.code == .canceled
        MainActor.assumeIsolated {
            continuation?.resume(throwing: canceled ? AppleSignInError.canceled : error)
            continuation = nil
        }
    }

    nonisolated func presentationAnchor(for controller: ASAuthorizationController) -> ASPresentationAnchor {
        MainActor.assumeIsolated {
            let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
            return scenes.flatMap(\.windows).first(where: \.isKeyWindow) ?? ASPresentationAnchor()
        }
    }
}
