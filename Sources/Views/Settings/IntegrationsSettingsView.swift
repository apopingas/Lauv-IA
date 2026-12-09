import SwiftUI
import SafariServices

/// Vista dedicada para vincular cuentas directamente desde el iPhone (sin backend):
/// - GitHub (OAuth Device Flow)
/// - Google Drive (OAuth 2.0 + PKCE nativo con ASWebAuthenticationSession)
struct IntegrationsSettingsView: View {
    @EnvironmentObject private var settings: SettingsStore
    @Environment(\.dismiss) private var dismiss

    @ObservedObject private var github = GitHubAuthService.shared
    @ObservedObject private var drive = GoogleDriveAuthService.shared

    @State private var safariItem: IdentifiableURL?
    @State private var copiedCode = false
    @State private var showGitHubSetup = false
    @State private var showDriveSetup = false

    var body: some View {
        NavigationStack {
            ZStack {
                LiquidBackground(calm: true).ignoresSafeArea()

                ScrollView {
                    VStack(spacing: 16) {
                        githubCard
                        driveCard
                    }
                    .padding(.horizontal, 16)
                    .padding(.vertical, 12)
                }
                .scrollDismissesKeyboard(.interactively)
            }
            .navigationTitle("Cuentas conectadas")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Listo") { dismiss() }
                }
            }
            .sheet(item: $safariItem) { item in
                SafariAuthView(url: item.url)
                    .ignoresSafeArea()
            }
        }
    }

    // MARK: - Tarjeta GitHub (Device Flow)

    private var githubCard: some View {
        GlassCard(title: "GitHub", icon: "chevron.left.forwardslash.chevron.right") {
            switch github.state {
            case .connected(let profile):
                HStack(spacing: 12) {
                    avatarView(urlString: profile.avatarURL, fallbackSystem: "person.crop.circle.fill")
                    VStack(alignment: .leading, spacing: 2) {
                        Text(profile.displayName)
                            .font(.subheadline.weight(.semibold))
                        Text("@\(profile.login)")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    Label("Conectado", systemImage: "checkmark.circle.fill")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.green)
                }

                Button(role: .destructive) {
                    github.disconnect()
                } label: {
                    Text("Desconectar GitHub")
                        .font(.subheadline.weight(.semibold))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 10)
                        .glass(in: Capsule(), material: .regularMaterial, tint: .red)
                }
                .buttonStyle(.plain)

            case .awaitingUserCode(let userCode, let verifyURL):
                VStack(alignment: .leading, spacing: 10) {
                    Text("Copia este código y presiona Abrir GitHub:")
                        .font(.caption)
                        .foregroundStyle(.secondary)

                    HStack {
                        Text(userCode)
                            .font(.title2.monospaced().bold())
                            .textSelection(.enabled)
                        Spacer()
                        Button {
                            UIPasteboard.general.string = userCode
                            copiedCode = true
                        } label: {
                            Label(copiedCode ? "Copiado" : "Copiar", systemImage: copiedCode ? "checkmark" : "doc.on.doc")
                                .font(.caption.weight(.semibold))
                        }
                        .buttonStyle(.borderedProminent)
                    }
                    .padding(12)
                    .glassField()

                    HStack(spacing: 10) {
                        Button {
                            safariItem = IdentifiableURL(url: verifyURL)
                        } label: {
                            Label("Abrir GitHub", systemImage: "safari")
                                .font(.subheadline.weight(.semibold))
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 10)
                                .glass(in: Capsule(), material: .regularMaterial, tint: settings.provider.accentColor)
                        }
                        .buttonStyle(.plain)

                        Button("Cancelar", role: .cancel) {
                            github.cancelPolling()
                        }
                        .buttonStyle(.bordered)
                    }

                    HStack(spacing: 6) {
                        ProgressView().controlSize(.small)
                        Text("Esperando autorización…")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                }

            case .disconnected, .error:
                if case .error(let msg) = github.state {
                    Text(msg)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                Button {
                    if github.clientID.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        withAnimation { showGitHubSetup = true }
                        return
                    }
                    copiedCode = false
                    Task {
                        await github.startDeviceFlow()
                        if case .awaitingUserCode(_, let url) = github.state {
                            safariItem = IdentifiableURL(url: url)
                        }
                    }
                } label: {
                    HStack {
                        if github.isWorking { ProgressView().controlSize(.small) }
                        Label("Conectar con GitHub", systemImage: "link.badge.plus")
                    }
                    .font(.subheadline.weight(.semibold))
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 11)
                    .glass(in: Capsule(), material: .regularMaterial, tint: settings.provider == .groq ? nil : settings.provider.accentColor)
                }
                .buttonStyle(.plain)
                .disabled(github.isWorking)

                DisclosureGroup("Configurar Client ID (solo 1 vez)", isExpanded: $showGitHubSetup) {
                    VStack(alignment: .leading, spacing: 8) {
                        TextField("GitHub OAuth Client ID", text: $github.clientID)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                            .glassField()
                        Text("Crea una OAuth App en GitHub con «Enable Device Flow» activo y pega aquí su Client ID.")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                    .padding(.top, 6)
                }
                .font(.caption.weight(.medium))
                .foregroundStyle(.secondary)
            }
        }
    }

    // MARK: - Tarjeta Google Drive (OAuth PKCE)

    private var driveCard: some View {
        GlassCard(title: "Google Drive", icon: "folder.fill") {
            switch drive.state {
            case .connected(let profile):
                HStack(spacing: 12) {
                    avatarView(urlString: profile.picture, fallbackSystem: "person.crop.circle.fill")
                    VStack(alignment: .leading, spacing: 2) {
                        Text(profile.name ?? "Cuenta de Google")
                            .font(.subheadline.weight(.semibold))
                        Text(profile.email)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    Label("Conectado", systemImage: "checkmark.circle.fill")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.green)
                }

                Button(role: .destructive) {
                    drive.disconnect()
                } label: {
                    Text("Desconectar Google Drive")
                        .font(.subheadline.weight(.semibold))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 10)
                        .glass(in: Capsule(), material: .regularMaterial, tint: .red)
                }
                .buttonStyle(.plain)

            case .disconnected, .error:
                if case .error(let msg) = drive.state {
                    Text(msg)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                Button {
                    if drive.clientID.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        withAnimation { showDriveSetup = true }
                        return
                    }
                    Task { await drive.signIn() }
                } label: {
                    HStack {
                        if drive.isWorking { ProgressView().controlSize(.small) }
                        Label("Conectar con Google Drive", systemImage: "externaldrive.badge.plus")
                    }
                    .font(.subheadline.weight(.semibold))
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 11)
                    .glass(in: Capsule(), material: .regularMaterial, tint: settings.provider == .groq ? nil : settings.provider.accentColor)
                }
                .buttonStyle(.plain)
                .disabled(drive.isWorking)

                DisclosureGroup("Configurar Client ID (solo 1 vez)", isExpanded: $showDriveSetup) {
                    VStack(alignment: .leading, spacing: 8) {
                        TextField("Google OAuth Client ID (iOS)", text: $drive.clientID)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                            .glassField()
                        Text("En Google Cloud Console crea un ID de cliente OAuth tipo iOS para el Bundle ID `com.lauv.app` y pégalo aquí una sola vez. Luego el botón abrirá la pantalla de «Permitir» directo.")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                    .padding(.top, 6)
                }
                .font(.caption.weight(.medium))
                .foregroundStyle(.secondary)
            }
        }
    }

    @ViewBuilder
    private func avatarView(urlString: String?, fallbackSystem: String) -> some View {
        if let urlString, let url = URL(string: urlString) {
            AsyncImage(url: url) { phase in
                switch phase {
                case .success(let image):
                    image.resizable().scaledToFill()
                default:
                    Image(systemName: fallbackSystem).resizable().foregroundStyle(.secondary)
                }
            }
            .frame(width: 40, height: 40)
            .clipShape(Circle())
        } else {
            Image(systemName: fallbackSystem)
                .resizable()
                .foregroundStyle(.secondary)
                .frame(width: 40, height: 40)
        }
    }
}

private struct IdentifiableURL: Identifiable {
    let id = UUID()
    let url: URL
}

private struct SafariAuthView: UIViewControllerRepresentable {
    let url: URL

    func makeUIViewController(context: Context) -> SFSafariViewController {
        SFSafariViewController(url: url)
    }

    func updateUIViewController(_ uiViewController: SFSafariViewController, context: Context) {}
}
