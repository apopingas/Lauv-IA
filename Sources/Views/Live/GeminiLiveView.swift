import SwiftUI

/// Paleta de la llamada en vivo (también usada por el botón de voz del chat).
enum LiveTheme {
    static let violet = Color(red: 139 / 255, green: 92 / 255, blue: 246 / 255)   // #8B5CF6
    static let purple = Color(red: 168 / 255, green: 85 / 255, blue: 247 / 255)   // #A855F7
    static let indigo = Color(red: 79 / 255, green: 70 / 255, blue: 229 / 255)    // #4F46E5
    static let sky = Color(red: 110 / 255, green: 196 / 255, blue: 255 / 255)     // #6EC4FF
    static let cyan = Color(red: 56 / 255, green: 189 / 255, blue: 248 / 255)     // #38BDF8
    static let magenta = Color(red: 232 / 255, green: 121 / 255, blue: 249 / 255) // #E879F9
    static let background = Color(red: 0.02, green: 0.02, blue: 0.03)
}

struct GeminiLiveView: View {
    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject private var chat: ChatViewModel
    @EnvironmentObject private var settings: SettingsStore
    @StateObject private var service = GeminiLiveService()
    @StateObject private var camera = LiveCameraManager()
    @State private var showSubtitles = true
    @State private var isCameraOn = false
    @State private var didSaveTranscript = false

    private var isActiveCall: Bool {
        service.state == .listening || service.state == .speaking
    }

    private var statusText: String {
        switch service.state {
        case .idle, .connecting: return "Conectando…"
        case .failed: return "No se pudo conectar"
        case .speaking: return "Orión"
        case .listening: return service.isMuted ? "Silenciado" : "Escuchando"
        }
    }

    private var statusDotColor: Color {
        if service.isMuted { return .orange }
        switch service.state {
        case .speaking: return LiveTheme.sky
        case .listening: return .white.opacity(0.85)
        case .connecting, .idle: return LiveTheme.violet
        case .failed: return .red
        }
    }

    /// Último texto del usuario (en vivo o último turno guardado).
    private var displayedUserSubtitle: String {
        let live = service.liveUserText.trimmed
        if !live.isEmpty { return live }
        return service.transcriptMessages.last(where: { $0.role == .user })?.text ?? ""
    }

    /// Último texto de Orión (en vivo o último turno guardado).
    private var displayedAssistantSubtitle: String {
        let live = service.liveAssistantText.trimmed
        if !live.isEmpty { return live }
        return service.transcriptMessages.last(where: { $0.role == .assistant })?.text ?? ""
    }

    var body: some View {
        ZStack {
            background

            VStack(spacing: 0) {
                topBar
                    .padding(.top, 16)
                    .padding(.horizontal, 16)

                Spacer(minLength: 0)

                if service.missingAPIKey {
                    missingKeyContent
                } else {
                    if isCameraOn {
                        cameraPreviewCard
                            .transition(.scale(scale: 0.92).combined(with: .opacity))
                    } else {
                        OrionLiveOrb(
                            state: service.state,
                            audioLevel: service.audioLevel,
                            isMuted: service.isMuted
                        )
                        .transition(.opacity)
                    }

                    Text(statusText)
                        .font(.system(size: 16, weight: .medium))
                        .foregroundStyle(.white.opacity(0.72))
                        .padding(.top, isCameraOn ? 14 : 4)
                        .animation(.easeInOut(duration: 0.25), value: statusText)

                    if showSubtitles {
                        subtitlesCard
                            .padding(.horizontal, 22)
                            .padding(.top, 14)
                            .transition(.opacity.combined(with: .move(edge: .bottom)))
                    }

                    if let message = service.errorMessage ?? camera.errorMessage {
                        Text(message)
                            .font(.footnote)
                            .foregroundStyle(.white.opacity(0.6))
                            .multilineTextAlignment(.center)
                            .padding(.horizontal, 32)
                            .padding(.top, 10)
                    }
                }

                Spacer(minLength: 0)

                controls
                    .padding(.bottom, 34)
            }
        }
        .preferredColorScheme(.dark)
        .task {
            Haptics.callStart()
            LiveSounds.shared.playCallStart()
            camera.onFrame = { [weak service] jpeg in
                Task { @MainActor in
                    service?.sendVideoFrame(jpeg)
                }
            }
            await service.start(personalMemory: settings.personalMemory, voiceName: settings.liveVoice)
        }
        .onDisappear { endCallAndSave() }
    }

    private func endCallAndSave() {
        camera.stop()
        camera.onFrame = nil
        isCameraOn = false
        if !didSaveTranscript {
            didSaveTranscript = true
            let messages = service.finalizeTranscript()
            chat.saveLiveConversation(messages, using: settings)
        }
        service.stop()
    }

    private func toggleCamera() {
        withAnimation(.spring(response: 0.32, dampingFraction: 0.85)) {
            isCameraOn.toggle()
        }
        Haptics.muteToggle(isMuted: !isCameraOn)
        if isCameraOn {
            camera.start()
        } else {
            camera.stop()
        }
    }

    // MARK: Vista previa de cámara

    private var cameraPreviewCard: some View {
        ZStack(alignment: .bottomTrailing) {
            LiveCameraPreview(session: camera.session)
                .frame(width: 260, height: 320)
                .clipShape(RoundedRectangle(cornerRadius: 30, style: .continuous))
                .overlay {
                    RoundedRectangle(cornerRadius: 30, style: .continuous)
                        .strokeBorder(.white.opacity(0.22), lineWidth: 1)
                }
                .shadow(color: .black.opacity(0.45), radius: 24, y: 12)

            Button {
                UIImpactFeedbackGenerator(style: .light).impactOccurred()
                camera.flipCamera()
            } label: {
                Image(systemName: "arrow.triangle.2.circlepath.camera.fill")
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(.white)
                    .frame(width: 42, height: 42)
                    .contentShape(Circle())
                    .glass(in: Circle(), material: .regularMaterial, interactive: true)
            }
            .buttonStyle(LiquidPressStyle())
            .padding(12)
            .accessibilityLabel("Cambiar cámara")
        }
    }

    // MARK: Cabecera

    private var topBar: some View {
        ZStack {
            HStack(spacing: 8) {
                Circle()
                    .fill(statusDotColor)
                    .frame(width: 7, height: 7)
                Text("Orión")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(.white.opacity(0.9))
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 8)
            .glass(in: Capsule(), material: .ultraThinMaterial)

            HStack {
                Spacer()
                Button {
                    withAnimation(.easeInOut(duration: 0.2)) {
                        showSubtitles.toggle()
                    }
                } label: {
                    Image(systemName: showSubtitles ? "captions.bubble.fill" : "captions.bubble")
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundStyle(showSubtitles ? .white : .white.opacity(0.55))
                        .frame(width: 40, height: 40)
                        .contentShape(Circle())
                        .glass(in: Circle(), material: .ultraThinMaterial, interactive: true)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(showSubtitles ? "Ocultar subtítulos" : "Mostrar subtítulos")
            }
        }
    }

    // MARK: Subtítulos en vivo

    @ViewBuilder
    private var subtitlesCard: some View {
        let userText = displayedUserSubtitle
        let aiText = displayedAssistantSubtitle

        if !userText.isEmpty || !aiText.isEmpty {
            ScrollView {
                VStack(alignment: .leading, spacing: 8) {
                    if !userText.isEmpty {
                        HStack(alignment: .top, spacing: 6) {
                            Text("Tú:")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(LiveTheme.sky)
                            Text(userText)
                                .font(.subheadline)
                                .foregroundStyle(.white.opacity(0.82))
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                    }
                    if !aiText.isEmpty {
                        HStack(alignment: .top, spacing: 6) {
                            Text("Orión:")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(.white.opacity(0.95))
                            Text(aiText)
                                .font(.subheadline)
                                .foregroundStyle(.white)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                    }
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 12)
            }
            .frame(maxHeight: 112)
            .glass(in: RoundedRectangle(cornerRadius: 22, style: .continuous), material: .ultraThinMaterial)
            .animation(.easeOut(duration: 0.15), value: userText)
            .animation(.easeOut(duration: 0.15), value: aiText)
        }
    }

    // MARK: Fondo

    private var background: some View {
        ZStack {
            LiveTheme.background
            RadialGradient(
                colors: [LiveTheme.indigo.opacity(0.14), .clear],
                center: .init(x: 0.5, y: 0.44),
                startRadius: 10,
                endRadius: 380
            )
        }
        .ignoresSafeArea()
    }

    // MARK: Sin clave

    private var missingKeyContent: some View {
        VStack(spacing: 14) {
            Image(systemName: "key.fill")
                .font(.system(size: 32, weight: .semibold))
                .foregroundStyle(.white)
                .frame(width: 76, height: 76)
                .glass(in: Circle(), material: .regularMaterial)
            Text("Falta la clave de Orión (Gemini)")
                .font(.system(size: 20, weight: .semibold))
                .foregroundStyle(.white)
            Text("Para conversar por voz necesitas guardar tu clave de Gemini. Ve a Ajustes, configura la clave de Orión y vuelve a intentarlo.")
                .font(.subheadline)
                .foregroundStyle(.white.opacity(0.65))
                .multilineTextAlignment(.center)
                .padding(.horizontal, 36)
        }
    }

    // MARK: Controles en Liquid Glass nativo

    private var controls: some View {
        HStack(spacing: 28) {
            if service.state == .failed && !service.missingAPIKey {
                glassCallButton(
                    icon: "arrow.clockwise",
                    label: "Reintentar",
                    foreground: .white,
                    tint: LiveTheme.sky
                ) {
                    Haptics.callStart()
                    LiveSounds.shared.playCallStart()
                    service.stop()
                    Task { await service.start(personalMemory: settings.personalMemory, voiceName: settings.liveVoice) }
                }
            } else if !service.missingAPIKey {
                glassCallButton(
                    icon: isCameraOn ? "video.fill" : "video",
                    label: isCameraOn ? "Apagar cámara" : "Activar cámara",
                    foreground: isCameraOn ? LiveTheme.sky : .white,
                    tint: isCameraOn ? LiveTheme.sky : nil
                ) {
                    toggleCamera()
                }
                .disabled(!isActiveCall)
                .opacity(isActiveCall ? 1 : 0.45)

                glassCallButton(
                    icon: service.isMuted ? "mic.slash.fill" : "mic.fill",
                    label: service.isMuted ? "Activar micrófono" : "Silenciar",
                    foreground: service.isMuted ? .orange : .white,
                    tint: service.isMuted ? .white : nil
                ) {
                    service.toggleMute()
                    Haptics.muteToggle(isMuted: service.isMuted)
                    LiveSounds.shared.playMute(isMuted: service.isMuted)
                }
                .disabled(!isActiveCall)
                .opacity(isActiveCall ? 1 : 0.45)
            }

            glassCallButton(
                icon: "xmark",
                label: "Colgar",
                foreground: .white,
                tint: .red
            ) {
                Haptics.callEnd()
                endCallAndSave()
                LiveSounds.shared.playCallEnd()
                dismiss()
            }
        }
    }

    private func glassCallButton(
        icon: String,
        label: String,
        foreground: Color,
        tint: Color?,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            Image(systemName: icon)
                .font(.system(size: 24, weight: .semibold))
                .foregroundStyle(foreground)
                .frame(width: 68, height: 68)
                .contentShape(Circle())
                .glass(in: Circle(), material: .regularMaterial, tint: tint, interactive: true)
        }
        .buttonStyle(LiquidPressStyle())
        .accessibilityLabel(label)
    }
}

private struct LiquidPressStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.92 : 1)
            .animation(.spring(response: 0.25, dampingFraction: 0.72), value: configuration.isPressed)
    }
}
