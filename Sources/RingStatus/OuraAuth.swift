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

/// Keeps the app off the main thread while the keychain is slow or asks for access.
/// A serial queue, so a sign-out's delete always lands after an earlier save; quitting waits for it.
let keychainQueue = DispatchQueue(label: "app.ringstatus.keychain")

/// Oura OAuth2: authorization code with PKCE. Token requests go to a relay (worker/index.js) that holds the client secret. Tokens live in the login keychain.
@MainActor
final class OuraAuth: NSObject {
    private var tokens = TokenStore.load()
    private var tokenRefresh: Task<Tokens, Error>?
    private var authSession: ASWebAuthenticationSession?
    /// Set when the keychain refused the latest tokens; saving is retried on the next request.
    private var unsavedTokens = false
    /// Bumped on sign-out so token responses to requests sent before it are dropped.
    private(set) var session = 0

    private static let authorizeURL = URL(string: "https://cloud.ouraring.com/oauth/authorize")!
    private static let redirectScheme = "app.ringstatus"
    private static let redirectURI = "\(redirectScheme)://oauth/callback"
    private static let scope = "daily ring_configuration workout heartrate tag session spo2 stress"
    private static let userAgent = "RingStatus/\(Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "dev")"
    nonisolated private static let unfinished = "Sign-in didn’t finish. Try again."

    var hasTokens: Bool { tokens != nil }
    /// Signed in before the app asked for everything in `scope`; only a new sign-in adds the rest.
    var needsNewConsent: Bool { tokens.map { $0.scope != Self.scope } ?? false }
    var hasClient: Bool { Client.id != nil && Client.tokenURL != nil }

    func signIn() async throws {
        guard let clientID = Client.id else { throw OuraError.missingClient }
        let verifier = try Self.randomURLSafe(48)
        let state = try Self.randomURLSafe(16)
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
        let started = session
        let callback = try await authenticate(url: authorize.url!)
        // Signed out while Oura's page was open: finishing it must not sign back in.
        guard session == started else { throw CancellationError() }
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

    /// `failed` runs on the main actor if the keychain kept the tokens, so they would come back on the next launch.
    func signOut(failed: @escaping @MainActor () -> Void) {
        tokens = nil
        unsavedTokens = false
        session += 1
        tokenRefresh?.cancel()
        tokenRefresh = nil
        keychainQueue.async {
            guard !TokenStore.clear() else { return }
            Task { @MainActor in failed() }
        }
    }

    /// `rejected` is an access token the API just answered 401 to; it forces a refresh unless the token already changed.
    func accessToken(replacing rejected: String? = nil) async throws -> String {
        guard let tokens else { throw OuraError.signedOut }
        if unsavedTokens { persist(tokens) }
        let isRejected = rejected == tokens.accessToken
        if !isRejected, tokens.expiresAt.timeIntervalSinceNow > 300 { return tokens.accessToken }
        guard let refreshToken = tokens.refreshToken else { throw OuraError.signedOut }
        // Refresh tokens are single-use, so concurrent callers must share one exchange.
        let refresh = tokenRefresh ?? Task {
            try await exchange(["grant_type": "refresh_token", "refresh_token": refreshToken])
        }
        tokenRefresh = refresh
        defer { if tokenRefresh == refresh { tokenRefresh = nil } }
        return try await refresh.value.accessToken
    }

    @discardableResult
    private func exchange(_ form: [String: String]) async throws -> Tokens {
        guard let tokenURL = Client.tokenURL else { throw OuraError.missingClient }
        let started = session
        var request = URLRequest(url: tokenURL)
        request.httpMethod = "POST"
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        request.httpBody = form.map { "\($0.key)=\(Self.formEscape($0.value))" }.joined(separator: "&").data(using: .utf8)
        let grant = form["grant_type"] ?? ""
        let (data, status): (Data, Int)
        do {
            (data, status) = try await Self.load(request)
        } catch {
            NSLog("RingStatus token exchange (%@) failed: %@", grant, String(describing: error))
            throw error
        }
        guard (200..<300).contains(status) else {
            NSLog("RingStatus token exchange (%@) failed: HTTP %d", grant, status)
            throw Self.isRevokedRefresh(grant: grant, body: data) ? OuraError.signedOut : OuraError.http(status)
        }
        struct Body: Decodable {
            let access_token: String
            let refresh_token: String?
            let expires_in: Double?
        }
        let body = try JSONDecoder().decode(Body.self, from: data)
        let fresh = Tokens(accessToken: body.access_token,
                           refreshToken: body.refresh_token ?? (grant == "refresh_token" ? tokens?.refreshToken : nil),
                           expiresAt: Date().addingTimeInterval(body.expires_in ?? 86_400),
                           scope: grant == "authorization_code" ? Self.scope : tokens?.scope)
        guard session == started else { throw CancellationError() }
        if grant == "authorization_code" {
            // A refresh still running for the previous sign-in must not overwrite these tokens.
            session += 1
            tokenRefresh?.cancel()
            tokenRefresh = nil
        }
        tokens = fresh
        persist(fresh)
        return fresh
    }

    /// Keeps the tokens in memory either way; if the keychain refuses them, the next request tries again.
    private func persist(_ fresh: Tokens) {
        unsavedTokens = false
        let started = session
        keychainQueue.async { [weak self] in
            guard !TokenStore.save(fresh) else { return }
            Task { @MainActor [weak self] in
                guard let self, self.session == started, self.tokens?.accessToken == fresh.accessToken else { return }
                self.unsavedTokens = true
            }
        }
    }

    static func send(_ request: URLRequest) async throws -> Data {
        let (data, status) = try await load(request)
        guard (200..<300).contains(status) else { throw OuraError.http(status) }
        return data
    }

    /// Only a refused refresh token means the sign-in is gone (Oura answers invalid_request for an unknown one);
    /// invalid_client and relay errors must not drop it.
    nonisolated static func isRevokedRefresh(grant: String, body: Data) -> Bool {
        struct Failure: Decodable { let error: String }
        let code = try? JSONDecoder().decode(Failure.self, from: body).error
        return grant == "refresh_token" && (code == "invalid_grant" || code == "invalid_request")
    }

    private static func load(_ request: URLRequest) async throws -> (Data, Int) {
        var request = request
        request.setValue(userAgent, forHTTPHeaderField: "User-Agent")
        let (data, response) = try await URLSession.shared.data(for: request)
        return (data, (response as? HTTPURLResponse)?.statusCode ?? 0)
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

    private static func randomURLSafe(_ bytes: Int) throws -> String {
        var data = Data(count: bytes)
        let status = data.withUnsafeMutableBytes { SecRandomCopyBytes(kSecRandomDefault, bytes, $0.baseAddress!) }
        guard status == errSecSuccess else { throw OuraError.message(unfinished) }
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

private struct Tokens: Codable, Sendable {
    let accessToken: String
    let refreshToken: String?
    let expiresAt: Date
    /// What the sign-in asked for; nil for sign-ins older than this field.
    let scope: String?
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

    /// Returns false when the keychain refused the write.
    static func save(_ tokens: Tokens) -> Bool {
        guard let data = try? JSONEncoder().encode(tokens) else { return false }
        var status = SecItemUpdate(query as CFDictionary, [kSecValueData as String: data] as CFDictionary)
        if status == errSecItemNotFound {
            var item = query
            item[kSecValueData as String] = data
            status = SecItemAdd(item as CFDictionary, nil)
        }
        if status != errSecSuccess { NSLog("RingStatus keychain save failed: %d", status) }
        return status == errSecSuccess
    }

    /// Returns false when the tokens are still in the keychain.
    static func clear() -> Bool {
        let status = SecItemDelete(query as CFDictionary)
        if status != errSecSuccess, status != errSecItemNotFound { NSLog("RingStatus keychain delete failed: %d", status) }
        return status == errSecSuccess || status == errSecItemNotFound
    }
}

private extension Data {
    var base64URL: String {
        base64EncodedString().replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }
}
