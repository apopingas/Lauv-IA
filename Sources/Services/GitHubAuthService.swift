import Foundation
import SwiftUI

struct GitHubUserProfile: Codable, Equatable, Sendable {
    let login: String
    let name: String?
    let avatarURL: String?

    enum CodingKeys: String, CodingKey {
        case login
        case name
        case avatarURL = "avatar_url"
    }

    var displayName: String {
        let trimmed = (name ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? "@\(login)" : trimmed
    }
}

/// Servicio de autenticación OAuth sin backend usando GitHub Device Flow.
/// Solo requiere un `client_id` público con Device Flow activado en GitHub Developer Settings.
@MainActor
final class GitHubAuthService: ObservableObject {
    static let shared = GitHubAuthService()

    private static let tokenAccount = "github.oauth.access_token"
    private static let profileAccount = "github.oauth.profile"
    private static let clientIDStorageKey = "lauv.github.oauth.client_id"

    enum AuthState: Equatable {
        case disconnected
        case awaitingUserCode(userCode: String, verificationURI: URL)
        case connected(GitHubUserProfile)
        case error(String)
    }

    @Published private(set) var state: AuthState = .disconnected
    @Published private(set) var isWorking = false
    @Published var clientID: String {
        didSet {
            UserDefaults.standard.set(clientID.trimmingCharacters(in: .whitespacesAndNewlines), forKey: Self.clientIDStorageKey)
        }
    }

    private var pollingTask: Task<Void, Never>?

    private init() {
        let saved = UserDefaults.standard.string(forKey: Self.clientIDStorageKey) ?? ""
        let bundled = (Bundle.main.object(forInfoDictionaryKey: "LAUV_GITHUB_CLIENT_ID") as? String ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        self.clientID = saved.isEmpty ? bundled : saved
        restoreSession()
    }

    var accessToken: String? {
        KeychainHelper.read(Self.tokenAccount)
    }

    var isConnected: Bool {
        if case .connected = state { return true }
        return false
    }

    func restoreSession() {
        guard let token = KeychainHelper.read(Self.tokenAccount), !token.isEmpty else {
            state = .disconnected
            return
        }
        if let cached = KeychainHelper.readCodable(GitHubUserProfile.self, for: Self.profileAccount) {
            state = .connected(cached)
        }
        Task {
            await refreshUserProfile(token: token)
        }
    }

    /// Inicia el flujo de GitHub Device Flow: solicita el código de dispositivo y comienza el polling.
    func startDeviceFlow(customClientID: String? = nil) async {
        let resolvedID = (customClientID ?? clientID).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !resolvedID.isEmpty else {
            state = .error("Ingresa primero el Client ID de tu GitHub OAuth App.")
            return
        }
        if let customClientID {
            clientID = customClientID
        }

        cancelPolling()
        isWorking = true

        do {
            let device = try await requestDeviceCode(clientID: resolvedID)
            guard let verifyURL = URL(string: device.verificationURI) else {
                isWorking = false
                state = .error("GitHub devolvió una URL de verificación inválida.")
                return
            }

            state = .awaitingUserCode(userCode: device.userCode, verificationURI: verifyURL)
            isWorking = false

            pollingTask = Task { [weak self] in
                await self?.pollForAccessToken(
                    clientID: resolvedID,
                    deviceCode: device.deviceCode,
                    intervalSeconds: max(5, device.interval),
                    expiresIn: device.expiresIn
                )
            }
        } catch {
            isWorking = false
            state = .error(error.localizedDescription)
        }
    }

    func cancelPolling() {
        pollingTask?.cancel()
        pollingTask = nil
        if case .awaitingUserCode = state {
            state = .disconnected
        }
    }

    func disconnect() {
        pollingTask?.cancel()
        pollingTask = nil
        KeychainHelper.delete(Self.tokenAccount)
        KeychainHelper.delete(Self.profileAccount)
        state = .disconnected
    }

    // MARK: - Networking (Device Flow + User Profile)

    private struct DeviceCodeResponse: Decodable {
        let deviceCode: String
        let userCode: String
        let verificationURI: String
        let expiresIn: Int
        let interval: Int

        enum CodingKeys: String, CodingKey {
            case deviceCode = "device_code"
            case userCode = "user_code"
            case verificationURI = "verification_uri"
            case expiresIn = "expires_in"
            case interval
        }
    }

    private struct AccessTokenResponse: Decodable {
        let accessToken: String?
        let error: String?
        let errorDescription: String?

        enum CodingKeys: String, CodingKey {
            case accessToken = "access_token"
            case error
            case errorDescription = "error_description"
        }
    }

    private func requestDeviceCode(clientID: String) async throws -> DeviceCodeResponse {
        var req = URLRequest(url: URL(string: "https://github.com/login/device/code")!)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Accept")
        req.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")

        let scopes = "repo workflow read:user"
        let body = "client_id=\(urlEncode(clientID))&scope=\(urlEncode(scopes))"
        req.httpBody = Data(body.utf8)

        let (data, response) = try await URLSession.shared.data(for: req)
        guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
            throw AuthError.message("No se pudo iniciar Device Flow con GitHub. Verifica el Client ID y que Device Flow esté habilitado.")
        }
        return try JSONDecoder().decode(DeviceCodeResponse.self, from: data)
    }

    private func pollForAccessToken(
        clientID: String,
        deviceCode: String,
        intervalSeconds: Int,
        expiresIn: Int
    ) async {
        var currentInterval = TimeInterval(intervalSeconds)
        let deadline = Date().addingTimeInterval(TimeInterval(expiresIn))

        while !Task.isCancelled && Date() < deadline {
            try? await Task.sleep(nanoseconds: UInt64(currentInterval * 1_000_000_000))
            if Task.isCancelled { return }

            do {
                var req = URLRequest(url: URL(string: "https://github.com/login/oauth/access_token")!)
                req.httpMethod = "POST"
                req.setValue("application/json", forHTTPHeaderField: "Accept")
                req.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")

                let grant = "urn:ietf:params:oauth:grant-type:device_code"
                let body = "client_id=\(urlEncode(clientID))&device_code=\(urlEncode(deviceCode))&grant_type=\(urlEncode(grant))"
                req.httpBody = Data(body.utf8)

                let (data, _) = try await URLSession.shared.data(for: req)
                let decoded = try JSONDecoder().decode(AccessTokenResponse.self, from: data)

                if let token = decoded.accessToken, !token.isEmpty {
                    KeychainHelper.save(token, for: Self.tokenAccount)
                    await refreshUserProfile(token: token)
                    return
                }

                switch decoded.error {
                case "authorization_pending":
                    continue
                case "slow_down":
                    currentInterval += 5
                case "expired_token":
                    state = .error("El código expiró. Intenta conectar de nuevo.")
                    return
                case "access_denied":
                    state = .error("Autorización cancelada en GitHub.")
                    return
                default:
                    state = .error(decoded.errorDescription ?? decoded.error ?? "Error autorizando en GitHub.")
                    return
                }
            } catch {
                // Error temporal de red: reintenta en el siguiente intervalo.
                continue
            }
        }

        if !Task.isCancelled {
            state = .error("Se agotó el tiempo para autorizar el código en GitHub.")
        }
    }

    func refreshUserProfile(token: String) async {
        var req = URLRequest(url: URL(string: "https://api.github.com/user")!)
        req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        req.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")

        do {
            let (data, response) = try await URLSession.shared.data(for: req)
            guard let http = response as? HTTPURLResponse else { return }
            if http.statusCode == 401 {
                disconnect()
                state = .error("Tu sesión de GitHub expiró o fue revocada.")
                return
            }
            guard (200..<300).contains(http.statusCode) else { return }
            let profile = try JSONDecoder().decode(GitHubUserProfile.self, from: data)
            KeychainHelper.saveCodable(profile, for: Self.profileAccount)
            state = .connected(profile)
        } catch {
            // Si hay perfil en caché, se conserva cuando no hay red.
        }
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
