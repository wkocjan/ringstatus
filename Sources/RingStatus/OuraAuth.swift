import AppKit
import AuthenticationServices
import CryptoKit
import Foundation
import Security

enum OuraError: Error {
    case signedOut
    case missingClient
    case http(Int)
    case message(String)
}

/// Oura OAuth2: authorization code with PKCE. Token requests go to a relay (worker/index.js) that holds the client secret. Tokens live in the login keychain.
@MainActor
final class OuraAuth: NSObject {
    private var tokens = TokenStore.load()
    private var tokenRefresh: Task<Tokens, Error>?
    private var authSession: ASWebAuthenticationSession?
    /// Bumped on sign-out so token responses to requests sent before it are dropped.
    private var session = 0

    private static let authorizeURL = URL(string: "https://cloud.ouraring.com/oauth/authorize")!
    private static let redirectScheme = "app.ringstatus"
    private static let redirectURI = "\(redirectScheme)://oauth/callback"
    private static let scope = "daily ring_configuration"
    private static let userAgent = "RingStatus/0.1"
    nonisolated private static let unfinished = "Sign-in didn’t finish. Try again."

    var hasTokens: Bool { tokens != nil }
    var hasClient: Bool { Client.id != nil && Client.tokenURL != nil }

    func signIn() async throws {
        guard let clientID = Client.id else { throw OuraError.missingClient }
        let verifier = Self.randomURLSafe(48)
        let state = Self.randomURLSafe(16)
        var authorize = URLComponents(url: Self.authorizeURL, resolvingAgainstBaseURL: false)!
        authorize.queryItems = [
            .init(name: "response_type", value: "code"),
            .init(name: "client_id", value: clientID),
            .init(name: "redirect_uri", value: Self.redirectURI),
            .init(name: "scope", value: Self.scope),
            .init(name: "state", value: state),
            .init(name: "code_challenge", value: Self.challenge(for: verifier)),
            .init(name: "code_challenge_method", value: "S256"),
        ]
        let callback = try await authenticate(url: authorize.url!)
        let items = URLComponents(url: callback, resolvingAgainstBaseURL: false)?.queryItems ?? []
        func value(_ name: String) -> String? { items.first(where: { $0.name == name })?.value }
        guard value("state") == state else { throw OuraError.message(Self.unfinished) }
        if value("error") == "access_denied" { throw OuraError.message("Oura access wasn’t allowed.") }
        guard let code = value("code") else { throw OuraError.message(Self.unfinished) }
        try await exchange([
            "grant_type": "authorization_code",
            "code": code,
            "redirect_uri": Self.redirectURI,
            "code_verifier": verifier,
        ])
    }

    func signOut() {
        TokenStore.clear()
        tokens = nil
        session += 1
        tokenRefresh?.cancel()
        tokenRefresh = nil
    }

    func accessToken(forceRefresh: Bool = false) async throws -> String {
        guard let tokens else { throw OuraError.signedOut }
        if !forceRefresh, tokens.expiresAt.timeIntervalSinceNow > 300 { return tokens.accessToken }
        guard let refreshToken = tokens.refreshToken else { throw OuraError.signedOut }
        // Refresh tokens are single-use, so concurrent callers must share one exchange.
        let refresh = tokenRefresh ?? Task {
            try await exchange(["grant_type": "refresh_token", "refresh_token": refreshToken])
        }
        tokenRefresh = refresh
        defer { tokenRefresh = nil }
        do {
            return try await refresh.value.accessToken
        } catch OuraError.http(let status) where (400..<500).contains(status) && status != 429 {
            throw OuraError.signedOut
        }
    }

    @discardableResult
    private func exchange(_ form: [String: String]) async throws -> Tokens {
        guard let tokenURL = Client.tokenURL else { throw OuraError.missingClient }
        let started = session
        var request = URLRequest(url: tokenURL)
        request.httpMethod = "POST"
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        request.httpBody = form.map { "\($0.key)=\(Self.formEscape($0.value))" }.joined(separator: "&").data(using: .utf8)
        let data: Data
        do {
            data = try await Self.send(request)
        } catch {
            NSLog("RingStatus token exchange (%@) failed: %@", form["grant_type"] ?? "", String(describing: error))
            throw error
        }
        struct Body: Decodable {
            let access_token: String
            let refresh_token: String?
            let expires_in: Double?
        }
        let body = try JSONDecoder().decode(Body.self, from: data)
        let fresh = Tokens(accessToken: body.access_token,
                           refreshToken: body.refresh_token ?? tokens?.refreshToken,
                           expiresAt: Date().addingTimeInterval(body.expires_in ?? 86_400))
        guard session == started else { throw CancellationError() }
        TokenStore.save(fresh)
        tokens = fresh
        return fresh
    }

    static func send(_ request: URLRequest) async throws -> Data {
        var request = request
        request.setValue(userAgent, forHTTPHeaderField: "User-Agent")
        let (data, response) = try await URLSession.shared.data(for: request)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard (200..<300).contains(status) else { throw OuraError.http(status) }
        return data
    }

    private func authenticate(url: URL) async throws -> URL {
        try await withCheckedThrowingContinuation { continuation in
            let session = ASWebAuthenticationSession(url: url, callbackURLScheme: Self.redirectScheme) { @Sendable callback, error in
                if let callback { continuation.resume(returning: callback) }
                else if (error as? ASWebAuthenticationSessionError)?.code == .canceledLogin { continuation.resume(throwing: CancellationError()) }
                else { continuation.resume(throwing: error ?? OuraError.message(Self.unfinished)) }
            }
            session.presentationContextProvider = self
            authSession = session
            NSApp.activate()
            if !session.start() { continuation.resume(throwing: OuraError.message("Couldn’t open the Oura sign-in page.")) }
        }
    }

    private static func challenge(for verifier: String) -> String {
        Data(SHA256.hash(data: Data(verifier.utf8))).base64URL
    }

    private static func randomURLSafe(_ bytes: Int) -> String {
        var data = Data(count: bytes)
        _ = data.withUnsafeMutableBytes { SecRandomCopyBytes(kSecRandomDefault, bytes, $0.baseAddress!) }
        return data.base64URL
    }

    private static func formEscape(_ value: String) -> String {
        var allowed = CharacterSet.alphanumerics
        allowed.insert(charactersIn: "-._~")
        return value.addingPercentEncoding(withAllowedCharacters: allowed) ?? value
    }
}

extension OuraAuth: ASWebAuthenticationPresentationContextProviding {
    nonisolated func presentationAnchor(for session: ASWebAuthenticationSession) -> ASPresentationAnchor {
        MainActor.assumeIsolated { NSApp.keyWindow ?? NSApp.windows.first ?? ASPresentationAnchor() }
    }
}

/// The Oura app's client ID and token relay, baked into Info.plist by build.sh from oura.env.
private enum Client {
    static var id: String? { value("OuraClientID") }
    static var tokenURL: URL? { value("OuraTokenURL").flatMap(URL.init(string:)) }

    private static func value(_ key: String) -> String? {
        guard let value = Bundle.main.infoDictionary?[key] as? String, !value.isEmpty else { return nil }
        return value
    }
}

private struct Tokens: Codable {
    let accessToken: String
    let refreshToken: String?
    let expiresAt: Date
}

private enum TokenStore {
    private static var query: [String: Any] { [
        kSecClass as String: kSecClassGenericPassword,
        kSecAttrService as String: "app.ringstatus.oauth",
        kSecAttrAccount as String: "api.ouraring.com",
    ] }

    static func load() -> Tokens? {
        var item: CFTypeRef?
        var search = query
        search[kSecReturnData as String] = true
        guard SecItemCopyMatching(search as CFDictionary, &item) == errSecSuccess, let data = item as? Data else { return nil }
        return try? JSONDecoder().decode(Tokens.self, from: data)
    }

    static func save(_ tokens: Tokens) {
        guard let data = try? JSONEncoder().encode(tokens) else { return }
        if SecItemUpdate(query as CFDictionary, [kSecValueData as String: data] as CFDictionary) == errSecItemNotFound {
            var item = query
            item[kSecValueData as String] = data
            let status = SecItemAdd(item as CFDictionary, nil)
            if status != errSecSuccess { NSLog("RingStatus keychain save failed: %d", status) }
        }
    }

    static func clear() {
        SecItemDelete(query as CFDictionary)
    }
}

private extension Data {
    var base64URL: String {
        base64EncodedString().replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }
}
