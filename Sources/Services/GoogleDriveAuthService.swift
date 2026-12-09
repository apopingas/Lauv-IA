import Foundation
import AuthenticationServices
import CryptoKit
import UIKit

struct GoogleUserProfile: Codable, Equatable, Sendable {
    let email: String
    let name: String?
    let picture: String?
}

/// Servicio de autenticación OAuth 2.0 + PKCE nativo para Google Drive usando `ASWebAuthenticationSession`.
/// Guarda `access_token` y `refresh_token` en el iOS Keychain y renueva el token automáticamente al expirar.
@MainActor
final class GoogleDriveAuthService: NSObject, ObservableObject, ASWebAuthenticationPresentationContextProviding {
    static let shared = GoogleDriveAuthService()

    private static let accessTokenAccount = "gdrive.oauth.access_token"
    private static let refreshTokenAccount = "gdrive.oauth.refresh_token"
    private static let expiryAccount = "gdrive.oauth.expiry"
    private static let profileAccount = "gdrive.oauth.profile"
    private static let clientIDStorageKey = "lauv.gdrive.oauth.client_id"
    private static let redirectSchemeStorageKey = "lauv.gdrive.oauth.redirect_scheme"

    enum AuthState: Equatable {
        case disconnected
        case connected(GoogleUserProfile)
        case error(String)
    }

    @Published private(set) var state: AuthState = .disconnected
    @Published private(set) var isWorking = false
    @Published var clientID: String {
        didSet {
            UserDefaults.standard.set(clientID.trimmingCharacters(in: .whitespacesAndNewlines), forKey: Self.clientIDStorageKey)
        }
    }
    @Published var redirectScheme: String {
        didSet {
            UserDefaults.standard.set(redirectScheme.trimmingCharacters(in: .whitespacesAndNewlines), forKey: Self.redirectSchemeStorageKey)
        }
    }

    private var authSession: ASWebAuthenticationSession?

    private override init() {
        let saved = UserDefaults.standard.string(forKey: Self.clientIDStorageKey) ?? ""
        let bundled = (Bundle.main.object(forInfoDictionaryKey: "LAUV_GOOGLE_CLIENT_ID") as? String ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        self.clientID = saved.isEmpty ? bundled : saved
        self.redirectScheme = UserDefaults.standard.string(forKey: Self.redirectSchemeStorageKey) ?? ""
        super.init()
        restoreSession()
    }

    var accessToken: String? {
        KeychainHelper.read(Self.accessTokenAccount)
    }

    var isConnected: Bool {
        if case .connected = state { return true }
        return false
    }

    func restoreSession() {
        guard let token = KeychainHelper.read(Self.accessTokenAccount), !token.isEmpty else {
            state = .disconnected
            return
        }
        if let profile = KeychainHelper.readCodable(GoogleUserProfile.self, for: Self.profileAccount) {
            state = .connected(profile)
        }
        Task {
            _ = await validAccessToken()
        }
    }

    /// Devuelve un `access_token` válido, renovándolo automáticamente con `refresh_token` si expiró.
    func validAccessToken() async -> String? {
        let token = KeychainHelper.read(Self.accessTokenAccount)
        let expiryStr = KeychainHelper.read(Self.expiryAccount)
        let expiryTime = expiryStr.flatMap(TimeInterval.init) ?? 0
        if let token, !token.isEmpty, Date().timeIntervalSince1970 < (expiryTime - 60) {
            return token
        }
        if let refreshed = await refreshAccessToken() {
            return refreshed
        }
        return token
    }

    func signIn(customClientID: String? = nil) async {
        let resolvedID = (customClientID ?? clientID).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !resolvedID.isEmpty else {
            state = .error("Ingresa el Client ID de iOS de Google Cloud Console.")
            return
        }
        if let customClientID { clientID = customClientID }

        let scheme = resolvedRedirectScheme(for: resolvedID)
        let redirectURI = "\(scheme):/oauthredirect"
        let verifier = generateCodeVerifier()
        let challenge = codeChallenge(for: verifier)

        var components = URLComponents(string: "https://accounts.google.com/o/oauth2/v2/auth")!
        components.queryItems = [
            URLQueryItem(name: "client_id", value: resolvedID),
            URLQueryItem(name: "redirect_uri", value: redirectURI),
            URLQueryItem(name: "response_type", value: "code"),
            URLQueryItem(name: "scope", value: "https://www.googleapis.com/auth/drive https://www.googleapis.com/auth/userinfo.email https://www.googleapis.com/auth/userinfo.profile"),
            URLQueryItem(name: "code_challenge", value: challenge),
            URLQueryItem(name: "code_challenge_method", value: "S256"),
            URLQueryItem(name: "access_type", value: "offline"),
            URLQueryItem(name: "prompt", value: "consent")
        ]

        guard let authURL = components.url else {
            state = .error("No se pudo construir la URL de Google OAuth.")
            return
        }

        isWorking = true
        defer { isWorking = false }

        do {
            let callbackURL = try await runWebAuth(url: authURL, callbackScheme: scheme)
            guard let queryItems = URLComponents(url: callbackURL, resolvingAgainstBaseURL: false)?.queryItems,
                  let code = queryItems.first(where: { $0.name == "code" })?.value else {
                let err = URLComponents(url: callbackURL, resolvingAgainstBaseURL: false)?
                    .queryItems?.first(where: { $0.name == "error" })?.value
                state = .error(err ?? "No se recibió el código de autorización de Google.")
                return
            }

            try await exchangeCodeForTokens(
                code: code,
                clientID: resolvedID,
                redirectURI: redirectURI,
                codeVerifier: verifier
            )
        } catch {
            if (error as? ASWebAuthenticationSessionError)?.code == .canceledLogin {
                if !isConnected { state = .disconnected }
            } else {
                state = .error(error.localizedDescription)
            }
        }
    }

    func disconnect() {
        KeychainHelper.delete(Self.accessTokenAccount)
        KeychainHelper.delete(Self.refreshTokenAccount)
        KeychainHelper.delete(Self.expiryAccount)
        KeychainHelper.delete(Self.profileAccount)
        state = .disconnected
    }

    // MARK: - ASWebAuthenticationPresentationContextProviding

    nonisolated func presentationAnchor(for session: ASWebAuthenticationSession) -> ASPresentationAnchor {
        MainActor.assumeIsolated {
            UIApplication.shared.connectedScenes
                .compactMap { $0 as? UIWindowScene }
                .flatMap(\.windows)
                .first(where: \.isKeyWindow) ?? ASPresentationAnchor()
        }
    }

    // MARK: - OAuth Helpers

    private func runWebAuth(url: URL, callbackScheme: String) async throws -> URL {
        try await withCheckedThrowingContinuation { continuation in
            let session = ASWebAuthenticationSession(url: url, callbackURLScheme: callbackScheme) { callbackURL, error in
                if let error {
                    continuation.resume(throwing: error)
                } else if let callbackURL {
                    continuation.resume(returning: callbackURL)
                } else {
                    continuation.resume(throwing: URLError(.badServerResponse))
                }
            }
            session.presentationContextProvider = self
            session.prefersEphemeralWebBrowserSession = false
            self.authSession = session
            session.start()
        }
    }

    private struct TokenResponse: Decodable {
        let accessToken: String
        let refreshToken: String?
        let expiresIn: Int?

        enum CodingKeys: String, CodingKey {
            case accessToken = "access_token"
            case refreshToken = "refresh_token"
            case expiresIn = "expires_in"
        }
    }

    private func exchangeCodeForTokens(
        code: String,
        clientID: String,
        redirectURI: String,
        codeVerifier: String
    ) async throws {
        var req = URLRequest(url: URL(string: "https://oauth2.googleapis.com/token")!)
        req.httpMethod = "POST"
        req.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")

        let params = [
            "client_id=\(urlEncode(clientID))",
            "code=\(urlEncode(code))",
            "code_verifier=\(urlEncode(codeVerifier))",
            "redirect_uri=\(urlEncode(redirectURI))",
            "grant_type=authorization_code"
        ].joined(separator: "&")
        req.httpBody = Data(params.utf8)

        let (data, response) = try await URLSession.shared.data(for: req)
        guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
            throw AuthError.message("Error intercambiando el código de Google por tokens.")
        }

        let tokenRes = try JSONDecoder().decode(TokenResponse.self, from: data)
        persistTokens(tokenRes)
        await fetchUserProfile(accessToken: tokenRes.accessToken)
    }

    private func refreshAccessToken() async -> String? {
        guard let refreshToken = KeychainHelper.read(Self.refreshTokenAccount),
              !refreshToken.isEmpty,
              !clientID.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        else { return nil }

        var req = URLRequest(url: URL(string: "https://oauth2.googleapis.com/token")!)
        req.httpMethod = "POST"
        req.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")

        let params = [
            "client_id=\(urlEncode(clientID))",
            "refresh_token=\(urlEncode(refreshToken))",
            "grant_type=refresh_token"
        ].joined(separator: "&")
        req.httpBody = Data(params.utf8)

        guard let (data, response) = try? await URLSession.shared.data(for: req),
              let http = response as? HTTPURLResponse,
              (200..<300).contains(http.statusCode),
              let tokenRes = try? JSONDecoder().decode(TokenResponse.self, from: data)
        else { return nil }

        persistTokens(tokenRes)
        await fetchUserProfile(accessToken: tokenRes.accessToken)
        return tokenRes.accessToken
    }

    private func persistTokens(_ res: TokenResponse) {
        KeychainHelper.save(res.accessToken, for: Self.accessTokenAccount)
        if let refresh = res.refreshToken, !refresh.isEmpty {
            KeychainHelper.save(refresh, for: Self.refreshTokenAccount)
        }
        let expiresAt = Date().timeIntervalSince1970 + TimeInterval(res.expiresIn ?? 3600)
        KeychainHelper.save(String(expiresAt), for: Self.expiryAccount)
    }

    private func fetchUserProfile(accessToken: String) async {
        var req = URLRequest(url: URL(string: "https://www.googleapis.com/oauth2/v2/userinfo")!)
        req.setValue("Bearer \(accessToken)", forHTTPHeaderField: "Authorization")

        guard let (data, response) = try? await URLSession.shared.data(for: req),
              let http = response as? HTTPURLResponse,
              (200..<300).contains(http.statusCode),
              let profile = try? JSONDecoder().decode(GoogleUserProfile.self, from: data)
        else { return }

        KeychainHelper.saveCodable(profile, for: Self.profileAccount)
        state = .connected(profile)
    }

    private func resolvedRedirectScheme(for clientID: String) -> String {
        let custom = redirectScheme.trimmingCharacters(in: .whitespacesAndNewlines)
        if !custom.isEmpty { return custom }
        // Esquema inverso estándar de Google iOS Client ID (ej. com.googleusercontent.apps.123-abc)
        if clientID.hasSuffix(".apps.googleusercontent.com") {
            let prefix = clientID.replacingOccurrences(of: ".apps.googleusercontent.com", with: "")
            return "com.googleusercontent.apps.\(prefix)"
        }
        return "lauvia"
    }

    private func generateCodeVerifier() -> String {
        var bytes = [UInt8](repeating: 0, count: 32)
        _ = SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes)
        return Data(bytes).base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }

    private func codeChallenge(for verifier: String) -> String {
        let digest = SHA256.hash(data: Data(verifier.utf8))
        return Data(digest).base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }

    private func urlEncode(_ value: String) -> String {
        value.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? value
    }

    private enum AuthError: LocalizedError {
        case message(String)
        var errorDescription: String? {
            switch self {
            case .message(let text): return text
            }
        }
    }
}
