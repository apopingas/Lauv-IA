import SwiftUI

/// Paleta cósmica de la llamada en vivo (también usada por el botón de voz del chat).
enum LiveTheme {
    static let violet = Color(red: 139 / 255, green: 92 / 255, blue: 246 / 255)   // #8B5CF6
    static let purple = Color(red: 168 / 255, green: 85 / 255, blue: 247 / 255)   // #A855F7
    static let indigo = Color(red: 79 / 255, green: 70 / 255, blue: 229 / 255)    // #4F46E5
    static let lavender = Color(red: 216 / 255, green: 180 / 255, blue: 254 / 255) // #D8B4FE
    static let cyan = Color(red: 56 / 255, green: 189 / 255, blue: 248 / 255)     // #38BDF8
    static let magenta = Color(red: 232 / 255, green: 121 / 255, blue: 249 / 255) // #E879F9
    static let background = Color(red: 0.024, green: 0.014, blue: 0.058)
}

struct GeminiLiveView: View {
    @Environment(\.dismiss) private var dismiss
    @StateObject private var service = GeminiLiveService()

    private var isActiveCall: Bool {
        service.state == .listening || service.state == .speaking
    }

    private var statusText: String {
        switch service.state {
        case .idle, .connecting: return "Conectando con Orión..."
        case .failed: return "No se pudo conectar"
        case .speaking: return "Orión hablando..."
        case .listening: return service.isMuted ? "Micrófono silenciado" : "Escuchando..."
        }
    }

    private var statusDotColor: Color {
        if service.isMuted { return .orange }
        switch service.state {
        case .speaking: return LiveTheme.magenta
        case .listening: return LiveTheme.cyan
        case .connecting, .idle: return LiveTheme.lavender
        case .failed: return .red
        }
    }

    var body: some View {
        ZStack {
            background

            VStack(spacing: 0) {
                headerPill
                    .padding(.top, 20)

                Spacer(minLength: 0)

                if service.missingAPIKey {
                    missingKeyContent
                } else {
                    OrionLiveOrb(
                        state: service.state,
                        audioLevel: service.audioLevel,
                        isMuted: service.isMuted
                    )

                    Text(statusText)
                        .font(.system(size: 20, weight: .medium))
                        .foregroundStyle(.white)
                        .padding(.top, 10)
                        .animation(.easeInOut(duration: 0.2), value: statusText)

                    if let message = service.errorMessage {
                        Text(message)
                            .font(.footnote)
                            .foregroundStyle(.white.opacity(0.65))
                            .multilineTextAlignment(.center)
                            .padding(.horizontal, 32)
                            .padding(.top, 10)
                    }
                }

                Spacer(minLength: 0)

                controls
                    .padding(.bottom, 36)
            }
        }
        .preferredColorScheme(.dark)
        .task { await service.start() }
        .onDisappear { service.stop() }
    }

    // MARK: Cabecera

    private var headerPill: some View {
        HStack(spacing: 8) {
            Circle()
                .fill(statusDotColor)
                .frame(width: 8, height: 8)
                .shadow(color: statusDotColor.opacity(0.8), radius: 4)
            Text("Orión Live")
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(.white.opacity(0.92))
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .glass(in: Capsule(), material: .ultraThinMaterial)
    }

    // MARK: Fondo

    private var background: some View {
        ZStack {
            LiveTheme.background
            RadialGradient(
                colors: [LiveTheme.violet.opacity(0.24), LiveTheme.indigo.opacity(0.10), .clear],
                center: .init(x: 0.5, y: 0.42),
                startRadius: 10,
                endRadius: 420
            )
            RadialGradient(
                colors: [LiveTheme.cyan.opacity(0.10), .clear],
                center: .init(x: 0.2, y: 0.15),
                startRadius: 10,
                endRadius: 280
            )
        }
        .ignoresSafeArea()
    }

    // MARK: Sin clave

    private var missingKeyContent: some View {
        VStack(spacing: 14) {
            Image(systemName: "key.fill")
                .font(.system(size: 34, weight: .semibold))
                .foregroundStyle(LiveTheme.purple)
                .padding(22)
                .background(Circle().fill(LiveTheme.violet.opacity(0.18)))
            Text("Falta la clave de Orión (Gemini)")
                .font(.system(size: 20, weight: .semibold))
                .foregroundStyle(.white)
            Text("Para conversar por voz necesitas guardar tu clave de Gemini. Ve a Ajustes, configura la clave de Orión (Gemini) y vuelve a intentarlo.")
                .font(.subheadline)
                .foregroundStyle(.white.opacity(0.7))
                .multilineTextAlignment(.center)
                .padding(.horizontal, 36)
        }
    }

    // MARK: Controles

    private var controls: some View {
        HStack(spacing: 56) {
            if service.state == .failed && !service.missingAPIKey {
                circleButton(
                    icon: "arrow.clockwise",
                    label: "Reintentar",
                    foreground: .white,
                    background: LiveTheme.violet
                ) {
                    service.stop()
                    Task { await service.start() }
                }
            } else if !service.missingAPIKey {
                circleButton(
                    icon: service.isMuted ? "mic.slash.fill" : "mic.fill",
                    label: service.isMuted ? "Activar micrófono" : "Silenciar",
                    foreground: service.isMuted ? .black : .white,
                    background: service.isMuted ? .white : .white.opacity(0.14)
                ) {
                    service.toggleMute()
                }
                .disabled(!isActiveCall)
                .opacity(isActiveCall ? 1 : 0.45)
            }

            circleButton(
                icon: "phone.down.fill",
                label: "Colgar",
                foreground: .white,
                background: .red
            ) {
                service.stop()
                dismiss()
            }
        }
    }

    private func circleButton(
        icon: String,
        label: String,
        foreground: Color,
        background: Color,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            Image(systemName: icon)
                .font(.system(size: 28, weight: .semibold))
                .foregroundStyle(foreground)
                .frame(width: 72, height: 72)
                .background(Circle().fill(background))
                .overlay {
                    Circle().strokeBorder(.white.opacity(0.18), lineWidth: 0.75)
                }
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
    }
}
