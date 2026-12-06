import SwiftUI

/// Colores Morado Neón de la llamada en vivo (también usados por el botón de voz del chat).
enum LiveTheme {
    static let violet = Color(red: 139 / 255, green: 92 / 255, blue: 246 / 255)  // #8B5CF6
    static let purple = Color(red: 168 / 255, green: 85 / 255, blue: 247 / 255)  // #A855F7
    static let background = Color(red: 0.027, green: 0.016, blue: 0.063)
}

struct GeminiLiveView: View {
    @Environment(\.dismiss) private var dismiss
    @StateObject private var service = GeminiLiveService()
    @State private var breathe = false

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

    var body: some View {
        ZStack {
            background

            VStack(spacing: 0) {
                Text("Orión")
                    .font(.system(size: 17, weight: .semibold))
                    .foregroundStyle(.white.opacity(0.85))
                    .padding(.top, 24)

                Spacer(minLength: 0)

                if service.missingAPIKey {
                    missingKeyContent
                } else {
                    orb
                    Text(statusText)
                        .font(.system(size: 20, weight: .medium))
                        .foregroundStyle(.white)
                        .padding(.top, 8)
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
        .onAppear { breathe = true }
        .onDisappear { service.stop() }
    }

    // MARK: Fondo

    private var background: some View {
        ZStack {
            LiveTheme.background
            RadialGradient(
                colors: [LiveTheme.violet.opacity(0.28), .clear],
                center: .init(x: 0.5, y: 0.38),
                startRadius: 10,
                endRadius: 420
            )
        }
        .ignoresSafeArea()
    }

    // MARK: Orbe

    private var orb: some View {
        let level = service.audioLevel
        return ZStack {
            Circle()
                .fill(RadialGradient(
                    colors: [LiveTheme.violet.opacity(0.35), .clear],
                    center: .center,
                    startRadius: 40,
                    endRadius: 190
                ))
                .frame(width: 380, height: 380)
                .scaleEffect(breathe ? 1.06 : 0.94)
                .animation(.easeInOut(duration: 1.8).repeatForever(autoreverses: true), value: breathe)

            Circle()
                .fill(LiveTheme.purple.opacity(0.18 + 0.32 * level))
                .frame(width: 250, height: 250)
                .blur(radius: 30)
                .scaleEffect(1 + level * 0.5)

            Circle()
                .fill(RadialGradient(
                    colors: [
                        .white.opacity(0.85),
                        LiveTheme.purple,
                        LiveTheme.violet,
                        Color(red: 0.25, green: 0.10, blue: 0.55)
                    ],
                    center: .init(x: 0.35, y: 0.3),
                    startRadius: 4,
                    endRadius: 120
                ))
                .frame(width: 190, height: 190)
                .scaleEffect(1 + level * 0.35)
                .shadow(color: LiveTheme.purple.opacity(0.5 + 0.5 * level), radius: 20 + 40 * level)
        }
        .animation(.easeOut(duration: 0.12), value: level)
        .saturation(service.isMuted ? 0.25 : 1)
        .opacity(service.state == .failed ? 0.4 : 1)
        .frame(height: 380)
        .accessibilityHidden(true)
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
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
    }
}
