// ChatGPTSignIn — Registered iOS public-client OAuth with PKCE and verified OpenID identity.
// INVARIANT: Registration must include the exact associated HTTPS callback and direct plan grant.
// WHY: OpenAI's open-source loopback callback belongs to a different registration flow.
// https://developers.openai.com/siwc/native-mobile
import AuthenticationServices
import CryptoKit
import Foundation
import Security
import UIKit

enum ChatGPTError: Error, LocalizedError, Equatable {
    case unregistered, unavailable, busy, invalidIdentity, noGrant, disconnected, rateLimit
    case invalidResponse, unexpectedAction, actionLimit, remoteSignOut

    var errorDescription: String? {
        switch self {
        case .unregistered: "ChatGPT needs an approved iPhone client and callback for this build."
        case .unavailable: "ChatGPT couldn’t connect. Try again when you’re online."
        case .busy: "A ChatGPT request is already running."
        case .invalidIdentity: "Ballast couldn’t verify the account. Sign in again."
        case .noGrant: "This account or app doesn’t have permission to use a ChatGPT plan."
        case .disconnected: "Connect your ChatGPT account in Ballast settings."
        case .rateLimit: "Check your usage limit in ChatGPT settings."
        case .invalidResponse: "ChatGPT didn’t return a complete response."
        case .unexpectedAction: "ChatGPT requested an unavailable or repeated action."
        case .actionLimit: "The review reached its action limit. Try a smaller request."
        case .remoteSignOut: "Signed out on this iPhone. Disconnect Ballast in ChatGPT settings to confirm remote sign-out."
        }
    }
}

struct ChatGPTRegistration: Sendable {
    let clientID: String
    let callback: URL
    let host: String

    init?(clientID: String?, callback: String?) {
        guard let clientID, clientID.hasPrefix("oaiapp_"), clientID.count > 7,
              !clientID.contains(where: \.isWhitespace),
              let callback, let url = URL(string: callback, encodingInvalidCharacters: false),
              url.scheme == "https", let host = url.host, !host.isEmpty,
              url.user == nil, url.password == nil, url.port == nil,
              url.query == nil, url.fragment == nil, url.path.count > 1 else { return nil }
        self.clientID = clientID
        self.callback = url
        self.host = host
    }

    static let current = ChatGPTRegistration(
        clientID: Bundle.main.object(forInfoDictionaryKey: "ChatGPTClientID") as? String,
        callback: Bundle.main.object(forInfoDictionaryKey: "ChatGPTCallbackURL") as? String)
}

private extension Data {
    var base64URL: String {
        base64EncodedString().replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
    }

    init?(base64URL: String) {
        let base = base64URL.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        self.init(base64Encoded: base + String(repeating: "=", count: (4 - base.count % 4) % 4))
    }
}

struct ChatGPTAttempt {
    static let resource = "https://api.openai.com/v1"
    static let issuer = "https://auth.openai.com"
    let registration: ChatGPTRegistration
    let state = UUID().uuidString
    let nonce = UUID().uuidString
    let verifier = SymmetricKey(size: .bits256).withUnsafeBytes { Data($0).base64URL }

    func authorize() throws -> URL {
        var url = URLComponents(string: Self.issuer + "/api/accounts/authorize")
        let fields = [
            "client_id": registration.clientID, "redirect_uri": registration.callback.absoluteString,
            "response_type": "code", "scope": "openid profile email offline_access resource.invoke chatgpt.tokens.use.direct",
            "resource": Self.resource, "state": state, "nonce": nonce, "code_challenge_method": "S256",
            "code_challenge": Data(SHA256.hash(data: Data(verifier.utf8))).base64URL
        ]
        url?.queryItems = fields.map { URLQueryItem(name: $0.key, value: $0.value) }
        guard let destination = url?.url else { throw ChatGPTError.unregistered }
        return destination
    }

    func code(from url: URL) throws -> String {
        guard var components = URLComponents(url: url, resolvingAgainstBaseURL: false),
              let items = components.queryItems else { throw ChatGPTError.invalidIdentity }
        components.queryItems = nil
        guard components.url == registration.callback, Set(items.map(\.name)).count == items.count,
              items.first(where: { $0.name == "state" })?.value == state,
              items.allSatisfy({ $0.name != "client_id" || $0.value == registration.clientID })
        else { throw ChatGPTError.invalidIdentity }
        if items.contains(where: { $0.name == "error" }) { throw ChatGPTError.noGrant }
        guard let code = items.first(where: { $0.name == "code" })?.value, !code.isEmpty else {
            throw ChatGPTError.invalidIdentity
        }
        return code
    }
}

@MainActor final class ChatGPTBrowser: NSObject, ASWebAuthenticationPresentationContextProviding {
    private let anchor: UIWindow
    private var session: ASWebAuthenticationSession?
    private var callback: CheckedContinuation<URL, Error>?

    init?(_ app: UIApplication = .shared) {
        guard let window = app.connectedScenes.compactMap({ $0 as? UIWindowScene })
            .first(where: { $0.activationState == .foregroundActive })?.keyWindow else { return nil }
        anchor = window
        super.init()
    }

    func presentationAnchor(for session: ASWebAuthenticationSession) -> ASPresentationAnchor { anchor }

    func open(_ attempt: ChatGPTAttempt) async throws -> URL {
        let destination = try attempt.authorize()
        guard anchor.isKeyWindow else { throw ChatGPTError.unavailable }
        return try await withCheckedThrowingContinuation { continuation in
            callback = continuation
            let login = ASWebAuthenticationSession(url: destination, callback: .https(
                host: attempt.registration.host, path: attempt.registration.callback.path
            )) { [weak self] url, _ in
                Task { @MainActor in
                    guard let self else { return }
                    if let url { self.callback?.resume(returning: url) }
                    else { self.callback?.resume(throwing: CancellationError()) }
                    self.callback = nil
                    self.session = nil
                }
            }
            session = login
            login.presentationContextProvider = self
            login.prefersEphemeralWebBrowserSession = true
            if !login.start() { cancel() }
        }
    }

    func cancel() {
        session?.cancel()
        session = nil
        callback?.resume(throwing: CancellationError())
        callback = nil
    }
}

struct ChatGPTIdentity: Decodable {
    let iss: String
    let sub: String
    let aud: String
    let exp: Double
    let iat: Double
    let nonce: String
    let email: String?
    let email_verified: Bool?

    private struct Header: Decodable { let alg, kid: String }
    private struct Keys: Decodable {
        struct Key: Decodable {
            let kty, kid: String
            let use, alg, n, e: String?
        }
        let keys: [Key]
    }

    static func validate(token: String, keys: Data, attempt: ChatGPTAttempt,
                         now: Date = .now) throws -> ChatGPTIdentity {
        let parts = token.split(separator: ".", omittingEmptySubsequences: false).map(String.init)
        let decoder = JSONDecoder()
        guard parts.count == 3, let header = Data(base64URL: parts[0]),
              let info = try? decoder.decode(Header.self, from: header), info.alg == "RS256", !info.kid.isEmpty,
              let all = try? decoder.decode(Keys.self, from: keys),
              let claims = Data(base64URL: parts[1]), let signature = Data(base64URL: parts[2]) else {
            throw ChatGPTError.invalidIdentity
        }
        let choices = all.keys.filter { $0.kid == info.kid }
        guard choices.count == 1, let key = choices.first,
              key.kty == "RSA", key.alg == nil || key.alg == info.alg, key.use == nil || key.use == "sig",
              let n = key.n.flatMap({ Data(base64URL: $0) }), (256...1024).contains(n.count),
              let e = key.e.flatMap({ Data(base64URL: $0) }), (1...8).contains(e.count) else {
            throw ChatGPTError.invalidIdentity
        }
        // Security expects a PKCS#1 sequence of two unsigned ASN.1 INTEGERs.
        func der(_ type: UInt8, _ bytes: Data) -> Data {
            var value = bytes
            if type == 2, value.first ?? 0 >= 128 { value.insert(0, at: 0) }
            let count = value.count
            let length: [UInt8] = count < 128 ? [UInt8(count)] : [0x82, UInt8(count >> 8), UInt8(count & 255)]
            return Data([type] + length) + value
        }
        let encoded = der(0x30, der(2, n) + der(2, e))
        let attributes = [kSecAttrKeyClass: kSecAttrKeyClassPublic, kSecAttrKeyType: kSecAttrKeyTypeRSA] as CFDictionary
        guard let rsa = SecKeyCreateWithData(encoded as CFData, attributes, nil),
              SecKeyVerifySignature(rsa, .rsaSignatureMessagePKCS1v15SHA256,
                                    Data((parts[0] + "." + parts[1]).utf8) as CFData, signature as CFData, nil),
              let subject = try? decoder.decode(Self.self, from: claims),
              subject.iss == ChatGPTAttempt.issuer, subject.aud == attempt.registration.clientID,
              subject.exp > now.timeIntervalSince1970, subject.iat <= now.timeIntervalSince1970 + 5,
              !subject.sub.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, subject.nonce == attempt.nonce
        else { throw ChatGPTError.invalidIdentity }
        return subject
    }
}
