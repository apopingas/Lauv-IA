import SwiftUI
import SwiftData
import PhotosUI
import UIKit

// MARK: - Pantalla principal

struct ContentView: View {
    @EnvironmentObject private var settings: SettingsStore
    @EnvironmentObject private var chat: ChatViewModel
    @Environment(\.modelContext) private var modelContext

    @StateObject private var dictation = DictationManager()
    @FocusState private var inputFocused: Bool

    @State private var showSettings = false
    @State private var showPhotoPicker = false
    @State private var showCamera = false
    @State private var showLiveCall = false
    @State private var showFileImporter = false
    @State private var showSetup = false
    @State private var showPaywall = false
    @AppStorage("userSubscriptionPlan") private var subscriptionPlan: String = "free"
    @State private var pickerItems: [PhotosPickerItem] = []
    @State private var dictationBase = ""

    // Menú lateral de historial. `drawerOffset` es la posición en reposo (0 = abierto, -ancho = cerrado);
    // `dragTranslation` es el desplazamiento en vivo del dedo y vuelve a 0 al soltar.
    @State private var drawerOffset: CGFloat = -320
    @State private var drawerWidth: CGFloat = 320
    @GestureState private var dragTranslation: CGFloat = 0

    var body: some View {
        ZStack(alignment: .leading) {
            chatLayer

            // Fondo atenuado: su opacidad sigue al panel y al tocarlo se cierra el menú.
            Color.black
                .opacity(0.45 * drawerProgress)
                .ignoresSafeArea()
                .onTapGesture { settleDrawer(open: false) }
                .gesture(drawerDragGesture)
                .allowsHitTesting(drawerProgress > 0.01)

            if drawerProgress > 0.001 {
                historyDrawer
                    .transition(.identity)
            }
        }
        .background {
            GeometryReader { proxy in
                Color.clear
                    .onChange(of: proxy.size.width, initial: true) { _, width in
                        drawerWidth = min(width * 0.8, 320)
                    }
            }
        }
        .onChange(of: drawerWidth) { _, newWidth in
            // Si el menú está cerrado, mantenerlo exactamente fuera de pantalla con el nuevo ancho.
            if drawerOffset < 0 { drawerOffset = -newWidth }
        }
    }

    // MARK: Menú lateral de historial

    private var drawerX: CGFloat {
        min(0, max(-drawerWidth, drawerOffset + dragTranslation))
    }

    private var drawerProgress: CGFloat {
        guard drawerWidth > 0 else { return 0 }
        return max(0, min(1, (drawerX + drawerWidth) / drawerWidth))
    }

    /// Arrastre horizontal: el panel sigue al dedo en tiempo real. Los gestos verticales se ignoran
    /// para no interferir con el scroll del chat.
    private var drawerDragGesture: some Gesture {
        DragGesture(minimumDistance: 12)
            .updating($dragTranslation) { value, state, _ in
                let dx = value.translation.width
                let dy = value.translation.height
                state = abs(dx) > abs(dy) ? dx : 0
            }
            .onEnded { value in
                let dx = value.translation.width
                let dy = value.translation.height
                guard abs(dx) > abs(dy) else { return }
                let projected = min(0, max(-drawerWidth, drawerOffset + value.predictedEndTranslation.width))
                settleDrawer(open: projected > -drawerWidth / 2)
            }
    }

    private func settleDrawer(open: Bool) {
        let wasOpen = drawerOffset == 0
        if open {
            inputFocused = false
            if !wasOpen { UIImpactFeedbackGenerator(style: .light).impactOccurred() }
        }
        withAnimation(.interactiveSpring(response: 0.32, dampingFraction: 0.85)) {
            drawerOffset = open ? 0 : -drawerWidth
        }
    }

    private var historyDrawer: some View {
        HistoryView(onClose: { settleDrawer(open: false) })
            .frame(width: drawerWidth)
            .frame(maxHeight: .infinity)
            .background {
                UnevenRoundedRectangle(bottomTrailingRadius: 36, topTrailingRadius: 36, style: .continuous)
                    .fill(.regularMaterial)
                    .overlay {
                        UnevenRoundedRectangle(bottomTrailingRadius: 36, topTrailingRadius: 36, style: .continuous)
                            .strokeBorder(Color.white.opacity(0.14), lineWidth: 0.5)
                    }
                    .shadow(color: .black.opacity(0.35 * drawerProgress), radius: 24, x: 8, y: 0)
                    .ignoresSafeArea()
            }
            .overlay(alignment: .trailing) {
                // Franja para cerrar arrastrando sin chocar con el deslizar para borrar/renombrar de la lista.
                Color.clear
                    .frame(width: 28)
                    .contentShape(Rectangle())
                    .gesture(drawerDragGesture)
            }
            .offset(x: drawerX)
    }

    // MARK: Capa del chat

    private var chatLayer: some View {
        ZStack {
            LiquidBackground(calm: !chat.messages.isEmpty).ignoresSafeArea()
            messagesList
        }
        // Desenfoque progresivo bajo la cabecera (la cabecera, como safeAreaInset, queda por encima).
        .overlay(alignment: .top) { HeaderBlurBackdrop() }
        .simultaneousGesture(drawerDragGesture)
        .safeAreaInset(edge: .top, spacing: 0) { header }
        .safeAreaInset(edge: .bottom, spacing: 0) { inputBar }
        .task {
            chat.attach(modelContext)
            presentSetupIfFirstLaunch()
        }
        // Háptico sutil al cambiar de proveedor (selector de la cabecera, Ajustes o cambio sugerido).
        .sensoryFeedback(.impact(flexibility: .soft, intensity: 0.7), trigger: settings.provider)
        .onChange(of: settings.provider) { _, provider in
            if !provider.supportsImages && !chat.imageMode { chat.pendingImages = [] }
        }
        .sheet(isPresented: $showSettings) {
            SettingsView()
                .environmentObject(settings)
        }
        .sheet(isPresented: $showSetup) {
            KeySetupWizard()
                .environmentObject(settings)
        }
        .sheet(isPresented: $showPaywall) {
            PaywallView()
        }
        .photosPicker(
            isPresented: $showPhotoPicker,
            selection: $pickerItems,
            maxSelectionCount: ChatViewModel.maxAttachments,
            matching: .images
        )
        .onChange(of: pickerItems) { _, items in
            guard !items.isEmpty else { return }
            Task { await loadPicked(items) }
        }
        .fullScreenCover(isPresented: $showCamera) {
            CameraPicker { data in chat.addImages([data]) }
                .ignoresSafeArea()
        }
        .fullScreenCover(isPresented: $showLiveCall) {
            GeminiLiveView()
        }
        .alert(
            "Dictado",
            isPresented: Binding(
                get: { dictation.errorMessage != nil },
                set: { if !$0 { dictation.errorMessage = nil } }
            )
        ) {
            Button("Aceptar", role: .cancel) {}
        } message: {
            Text(dictation.errorMessage ?? "")
        }
    }

    // MARK: Cabecera

    private var header: some View {
        HStack(alignment: .center, spacing: 12) {
            // Bloque 1: botón circular independiente (abre el historial).
            Button {
                settleDrawer(open: true)
            } label: {
                Image(systemName: "line.3.horizontal")
            }
            .buttonStyle(GlassIconButtonStyle())
            .accessibilityLabel("Historial de chats")

            // Bloque 2: texto libre sobre el fondo (sin burbuja, borde ni cristal).
            VStack(alignment: .leading, spacing: 2) {
                Text("Lauv AI")
                    .font(.title3.weight(.bold))
                    .lineLimit(1)
                HStack(spacing: 12) {
                    modelMenu
                    personalityMenu
                }
            }
            .layoutPriority(1)

            Spacer(minLength: 0)

            // Bloque 3: cápsula independiente con las dos acciones.
            HStack(spacing: 2) {
                Button {
                    chat.newConversation()
                } label: {
                    Image(systemName: "square.and.pencil")
                }
                .buttonStyle(HeaderActionButtonStyle())
                .accessibilityLabel("Nueva conversación")

                Button {
                    showSettings = true
                } label: {
                    Image(systemName: "ellipsis")
                }
                .buttonStyle(HeaderActionButtonStyle())
                .accessibilityLabel("Ajustes")
            }
            .padding(.horizontal, 4)
            .padding(.vertical, 2)
            .glass(in: Capsule(), material: .regularMaterial)
        }
        .padding(.horizontal, 12)
        .padding(.top, 4)
        .padding(.bottom, 6)
        .alert(
            "Falta la clave de \(AIProvider.gemini.displayName)",
            isPresented: $chat.geminiKeyRequired
        ) {
            Button("Configurar ahora") { showSetup = true }
            Button("Ahora no", role: .cancel) {}
        } message: {
            Text("Los archivos, los enlaces y la creación de imágenes se procesan con \(AIProvider.gemini.displayName). Configura su clave en un minuto; tu mensaje y los adjuntos se conservan.")
        }
    }

    /// Selector de proveedor: muestra solo el alias, nunca el nombre comercial.
    private var modelMenu: some View {
        Menu {
            ForEach(AIProvider.allCases) { provider in
                // Claude requiere Plan Pro o Ultra: en el plan gratis muestra el candado y abre los planes.
                let locked = provider == .claude && subscriptionPlan == "free"
                Button {
                    if locked {
                        showPaywall = true
                    } else {
                        settings.provider = provider
                    }
                } label: {
                    Label(
                        provider.displayName,
                        systemImage: locked ? "lock.fill" : (settings.provider == provider ? "checkmark" : provider.symbol)
                    )
                    Text(locked ? "Requiere Plan Pro o Ultra" : provider.tagline)
                }
            }
        } label: {
            HStack(spacing: 4) {
                Image(systemName: settings.provider.symbol)
                Text(settings.provider.displayName)
                Image(systemName: "chevron.down")
                    .font(.system(size: 9, weight: .bold))
            }
            .font(.caption)
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: true, vertical: false)
        }
        .accessibilityLabel("Elegir proveedor")
    }

    /// Selector de personalidad (system prompt) activa.
    private var personalityMenu: some View {
        Menu {
            ForEach(Personality.allCases) { personality in
                Button {
                    settings.personality = personality
                } label: {
                    if settings.personality == personality {
                        Label(personality.displayName, systemImage: "checkmark")
                    } else {
                        Label(personality.displayName, systemImage: personality.symbol)
                    }
                }
            }
        } label: {
            HStack(spacing: 4) {
                Image(systemName: settings.personality.symbol)
                Text(settings.personality.shortName)
                    .lineLimit(1)
                Image(systemName: "chevron.down")
                    .font(.system(size: 9, weight: .bold))
            }
            .font(.caption)
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: true, vertical: false)
        }
        .accessibilityLabel("Elegir personalidad")
    }

    // MARK: Mensajes

    private var messagesList: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(spacing: 12) {
                    if chat.messages.isEmpty {
                        EmptyStateView(
                            providerName: settings.provider.displayName,
                            needsKey: settings.makeConfig().apiKey.trimmed.isEmpty,
                            openSettings: { showSettings = true }
                        )
                        .padding(.top, 60)
                    }
                    ForEach(chat.messages) { message in
                        if message.isBlankAssistant {
                            ThinkingBubble(label: chat.isGeneratingImage ? "Creando imagen…" : "Pensando…")
                        } else {
                            MessageBubble(
                                message: message,
                                onRetry: retryAction(for: message),
                                isStreaming: chat.isLoading && message.id == chat.messages.last?.id
                            )
                            .equatable()
                        }
                    }
                    Color.clear.frame(height: 1).id("bottom")
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 12)
                .animation(.spring(response: 0.4, dampingFraction: 0.85), value: chat.messages.count)
            }
            .scrollDismissesKeyboard(.interactively)
            .simultaneousGesture(TapGesture().onEnded { _ in inputFocused = false })
            .onChange(of: chat.messages.count) { _, _ in scrollToBottom(proxy, animated: true) }
            .onChange(of: chat.scrollTick) { _, _ in scrollToBottom(proxy, animated: false) }
            .onChange(of: chat.currentID) { _, _ in scrollToBottom(proxy, animated: false) }
        }
    }

    private func scrollToBottom(_ proxy: ScrollViewProxy, animated: Bool) {
        if animated {
            withAnimation(.easeOut(duration: 0.25)) { proxy.scrollTo("bottom", anchor: .bottom) }
        } else {
            proxy.scrollTo("bottom", anchor: .bottom)
        }
    }

    private func retryAction(for message: ChatMessage) -> (() -> Void)? {
        guard message.isError, message.id == chat.messages.last?.id else { return nil }
        return { chat.retry(using: settings) }
    }

    // MARK: Barra de escritura flotante

    private var inputBar: some View {
        let canSend = !chat.input.trimmed.isEmpty || !chat.pendingImages.isEmpty || !chat.pendingFiles.isEmpty
        let showsVoiceButton = !canSend && !chat.isLoading
        return VStack(spacing: 8) {
            if chat.imageMode {
                imageModeChip
            }
            if !chat.pendingImages.isEmpty || !chat.pendingFiles.isEmpty {
                attachmentStrip
            }
            HStack(alignment: .bottom, spacing: 8) {
                attachMenu

                TextField(chat.imageMode ? "Describe la imagen que quieres crear…" : "Escribe un mensaje…", text: $chat.input, axis: .vertical)
                    .focused($inputFocused)
                    .lineLimit(1...5)
                    .padding(.vertical, 9)

                fileButton

                // Micrófono contextual: solo con el campo de texto enfocado (o mientras se dicta).
                if inputFocused || dictation.isRecording {
                    micButton
                        .transition(.scale.combined(with: .opacity))
                }

                // Campo vacío y sin envío en curso → voz en vivo; con texto → enviar.
                Group {
                    if showsVoiceButton {
                        voiceButton
                            .transition(.scale.combined(with: .opacity))
                    } else {
                        sendButton(canSend: canSend)
                            .transition(.scale.combined(with: .opacity))
                    }
                }
                .animation(.spring(response: 0.25, dampingFraction: 0.8), value: showsVoiceButton)
            }
        }
        .animation(.spring(response: 0.3, dampingFraction: 0.8), value: inputFocused)
        .animation(.spring(response: 0.3, dampingFraction: 0.8), value: dictation.isRecording)
        .padding(.leading, 8)
        .padding(.trailing, 6)
        .padding(.vertical, 6)
        .glass(in: RoundedRectangle(cornerRadius: 28, style: .continuous), material: .regularMaterial)
        .padding(.horizontal, 12)
        .padding(.top, 6)
        .padding(.bottom, 6)
        .alert(
            "Aviso",
            isPresented: Binding(
                get: { chat.attachmentNotice != nil },
                set: { if !$0 { chat.attachmentNotice = nil } }
            )
        ) {
            Button("Aceptar", role: .cancel) {}
        } message: {
            Text(chat.attachmentNotice ?? "")
        }
    }

    /// Botón discreto para adjuntar PDF, texto, CSV, JSON, Markdown, código fuente o imágenes.
    private var fileButton: some View {
        Button {
            showFileImporter = true
        } label: {
            Image(systemName: "paperclip")
                .font(.system(size: 17, weight: .medium))
                .foregroundStyle(.secondary)
                .frame(width: 32, height: 38)
        }
        .disabled(chat.pendingFiles.count >= ChatViewModel.maxFiles)
        .accessibilityLabel("Adjuntar archivo")
        .fileImporter(
            isPresented: $showFileImporter,
            allowedContentTypes: AttachmentLoader.allowedTypes,
            allowsMultipleSelection: true
        ) { result in
            switch result {
            case .success(let urls):
                Task { await chat.addFiles(from: urls) }
            case .failure(let error):
                chat.attachmentNotice = error.localizedDescription
            }
        }
    }

    /// Indicador del modo «Crear imagen» (se desactiva con la X o desde el menú +).
    private var imageModeChip: some View {
        HStack {
            HStack(spacing: 6) {
                Image(systemName: "wand.and.stars")
                Text("Crear imagen · \(AIProvider.gemini.displayName)")
                    .lineLimit(1)
                Button {
                    chat.imageMode = false
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .symbolRenderingMode(.hierarchical)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Salir del modo Crear imagen")
            }
            .font(.caption.weight(.semibold))
            .foregroundStyle(Color.purple)
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .background(Color.purple.opacity(0.18), in: Capsule())

            Spacer(minLength: 0)
        }
        .padding(.horizontal, 6)
    }

    private var attachMenu: some View {
        Menu {
            Button {
                chat.imageMode.toggle()
            } label: {
                Label(chat.imageMode ? "Salir de «Crear imagen»" : "Crear imagen", systemImage: "wand.and.stars")
            }

            Divider()

            // En modo «Crear imagen» las fotos sirven de referencia y se envían siempre a Orion.
            if settings.provider.supportsImages || chat.imageMode {
                Button {
                    showPhotoPicker = true
                } label: {
                    Label("Galería", systemImage: "photo.on.rectangle")
                }
                if UIImagePickerController.isSourceTypeAvailable(.camera) {
                    Button {
                        showCamera = true
                    } label: {
                        Label("Cámara", systemImage: "camera")
                    }
                }
            } else {
                Button {
                    settings.provider = .gemini
                } label: {
                    Label("Imágenes solo con \(AIProvider.gemini.displayName): cambiar", systemImage: "arrow.left.arrow.right")
                }
            }
        } label: {
            Image(systemName: chat.imageMode ? "wand.and.stars" : "plus")
                .font(.system(size: 16, weight: .semibold))
                .foregroundStyle(chat.imageMode ? Color.purple : Color.primary)
                .frame(width: 38, height: 38)
                .background(Color.primary.opacity(0.08), in: Circle())
        }
        .disabled(settings.provider.supportsImages && chat.pendingImages.count >= ChatViewModel.maxAttachments)
        .accessibilityLabel("Adjuntar o crear imagen")
    }

    private var micButton: some View {
        Button {
            toggleDictation()
        } label: {
            Image(systemName: dictation.isRecording ? "mic.fill" : "mic")
                .font(.system(size: 16, weight: .semibold))
                .foregroundStyle(dictation.isRecording ? Color.red : Color.primary)
                .frame(width: 38, height: 38)
                .background(Color.primary.opacity(0.08), in: Circle())
        }
        .accessibilityLabel(dictation.isRecording ? "Detener dictado" : "Dictar mensaje")
    }

    private var voiceButton: some View {
        Button {
            dictation.stop()
            inputFocused = false
            showLiveCall = true
        } label: {
            Image(systemName: "waveform")
                .font(.system(size: 16, weight: .bold))
                .foregroundStyle(.white)
                .frame(width: 38, height: 38)
                .background(
                    Circle().fill(LinearGradient(
                        colors: [LiveTheme.purple, LiveTheme.violet],
                        startPoint: .top,
                        endPoint: .bottom
                    ))
                )
                .shadow(color: LiveTheme.violet.opacity(0.6), radius: 8)
        }
        .accessibilityLabel("Conversar por voz con Orión")
    }

    private func sendButton(canSend: Bool) -> some View {
        Button {
            if chat.isLoading {
                chat.cancel()
            } else {
                dictation.stop()
                chat.send(using: settings)
            }
        } label: {
            Image(systemName: chat.isLoading ? "stop.fill" : "arrow.up")
                .font(.system(size: 16, weight: .bold))
                .foregroundStyle(.white)
                .frame(width: 38, height: 38)
                .background(
                    Circle().fill(LinearGradient(
                        colors: chat.imageMode ? [.purple, .indigo] : [.blue, .indigo],
                        startPoint: .top,
                        endPoint: .bottom
                    ))
                )
                .contentTransition(.symbolEffect(.replace))
        }
        .disabled(!chat.isLoading && !canSend)
        .opacity(chat.isLoading || canSend ? 1 : 0.45)
        .accessibilityLabel(chat.isLoading ? "Detener" : "Enviar")
    }

    private var attachmentStrip: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(chat.pendingFiles) { file in
                    FileChip(file: file, onRemove: { chat.removePendingFile(id: file.id) })
                        .padding(.top, 6)
                }
                ForEach(Array(chat.pendingImages.enumerated()), id: \.offset) { index, data in
                    ZStack(alignment: .topTrailing) {
                        if let image = UIImage(data: data) {
                            Image(uiImage: image)
                                .resizable()
                                .scaledToFill()
                                .frame(width: 56, height: 56)
                                .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                        }
                        Button {
                            chat.removePendingImage(at: index)
                        } label: {
                            Image(systemName: "xmark.circle.fill")
                                .symbolRenderingMode(.palette)
                                .foregroundStyle(.white, .black.opacity(0.6))
                                .font(.system(size: 18))
                        }
                        .offset(x: 6, y: -6)
                        .accessibilityLabel("Quitar imagen")
                    }
                    .padding(.top, 6)
                    .padding(.trailing, 6)
                }
            }
            .padding(.horizontal, 6)
        }
    }

    // MARK: Acciones

    private func toggleDictation() {
        if dictation.isRecording {
            dictation.stop()
        } else {
            dictationBase = chat.input
            dictation.start { transcript in
                chat.input = dictationBase.isEmpty ? transcript : dictationBase + " " + transcript
            }
        }
    }

    /// Muestra el asistente de claves solo la primera vez que se entra sin ninguna clave guardada.
    private func presentSetupIfFirstLaunch() {
        let defaults = UserDefaults.standard
        guard !defaults.bool(forKey: "lauv.setupShown") else { return }
        guard AIProvider.allCases.allSatisfy({ settings.key(for: $0).trimmed.isEmpty }) else { return }
        defaults.set(true, forKey: "lauv.setupShown")
        showSetup = true
    }

    private func loadPicked(_ items: [PhotosPickerItem]) async {
        var collected: [Data] = []
        for item in items {
            if let data = try? await item.loadTransferable(type: Data.self) {
                collected.append(data)
            }
        }
        pickerItems = []
        chat.addImages(collected)
    }
}

// MARK: - Estado vacío

struct EmptyStateView: View {
    let providerName: String
    let needsKey: Bool
    let openSettings: () -> Void

    var body: some View {
        VStack(spacing: 14) {
            Image(systemName: "sparkles")
                .font(.system(size: 34, weight: .semibold))
                .foregroundStyle(.primary)
                .frame(width: 84, height: 84)
                .glass(in: Circle(), material: .thinMaterial)

            Text("Hola, soy Lauv AI")
                .font(.title2.weight(.bold))

            Text(needsKey
                 ? "Añade tu API Key de \(providerName) en Ajustes para empezar."
                 : "Conectado a \(providerName). Escribe tu primer mensaje.")
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 30)

            if needsKey {
                Button(action: openSettings) {
                    Label("Abrir Ajustes", systemImage: "slider.horizontal.3")
                        .font(.subheadline.weight(.semibold))
                        .padding(.horizontal, 16)
                        .padding(.vertical, 10)
                        .glass(in: Capsule(), material: .regularMaterial, tint: .blue)
                }
                .buttonStyle(.plain)
            }
        }
        .frame(maxWidth: .infinity)
    }
}

// MARK: - Burbujas

struct MessageBubble: View, Equatable {
    let message: ChatMessage
    var onRetry: (() -> Void)? = nil
    var isStreaming = false
    @State private var copied = false
    @State private var shareFile: ShareFile?
    @State private var exportFailed = false

    /// Solo se vuelve a dibujar si cambia el mensaje (evita redibujar todas las burbujas en cada fragmento del streaming).
    static func == (lhs: MessageBubble, rhs: MessageBubble) -> Bool {
        lhs.message == rhs.message && (lhs.onRetry == nil) == (rhs.onRetry == nil) && lhs.isStreaming == rhs.isStreaming
    }

    private var shape: RoundedRectangle {
        RoundedRectangle(cornerRadius: 22, style: .continuous)
    }

    var body: some View {
        HStack(spacing: 0) {
            if message.role == .user { Spacer(minLength: 48) }
            bubble
            if message.role == .assistant { Spacer(minLength: 28) }
        }
        .frame(maxWidth: .infinity)
        .transition(.asymmetric(insertion: .move(edge: .bottom).combined(with: .opacity), removal: .opacity))
        .sheet(item: $shareFile) { file in
            ShareSheet(url: file.url)
                .presentationDetents([.medium, .large])
        }
        .alert("No se pudo crear el archivo", isPresented: $exportFailed) {
            Button("OK", role: .cancel) {}
        }
    }

    @ViewBuilder
    private var bubble: some View {
        if message.isError {
            errorBubble
        } else if message.role == .user {
            VStack(alignment: .trailing, spacing: 8) {
                if !message.files.isEmpty {
                    VStack(alignment: .trailing, spacing: 6) {
                        ForEach(message.files) { file in
                            FileChip(file: file)
                        }
                    }
                }
                if !message.images.isEmpty { imageRow }
                if !message.text.isEmpty {
                    Text(message.text)
                        .textSelection(.enabled)
                }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
            .glass(in: shape, material: .regularMaterial, tint: .blue)
        } else {
            VStack(alignment: .leading, spacing: 8) {
                if !message.generatedImages.isEmpty {
                    GeneratedImagesView(images: message.generatedImages)
                }
                assistantBody
                if let routed = message.routedProvider.flatMap({ AIProvider(rawValue: $0) }) {
                    Label("Procesado con \(routed.displayName)", systemImage: "arrow.triangle.branch")
                        .font(.caption2.weight(.medium))
                        .foregroundStyle(.secondary)
                }
                if !message.text.isEmpty {
                    HStack(spacing: 18) {
                        copyButton
                        exportMenu
                    }
                }
            }
            .padding(14)
            .glass(in: shape, material: .ultraThinMaterial)
        }
    }

    private var parsed: ParsedMessage {
        DocumentTag.parse(message.text, isStreaming: isStreaming)
    }

    /// Texto de la respuesta; si la IA creó un documento, aparece como tarjeta de archivo.
    @ViewBuilder
    private var assistantBody: some View {
        let content = parsed
        if !content.before.isEmpty {
            MarkdownView(text: content.before)
                .textSelection(.enabled)
        }
        if let document = content.document {
            DocumentCard(part: document)
        }
        if !content.after.isEmpty {
            MarkdownView(text: content.after)
                .textSelection(.enabled)
        }
    }

    private var imageRow: some View {
        HStack(spacing: 6) {
            ForEach(Array(message.images.enumerated()), id: \.offset) { _, data in
                if let image = UIImage(data: data) {
                    Image(uiImage: image)
                        .resizable()
                        .scaledToFill()
                        .frame(width: 72, height: 72)
                        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                }
            }
        }
    }

    private var copyButton: some View {
        Button {
            UIPasteboard.general.string = parsed.plainText
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
            withAnimation { copied = true }
            Task {
                try? await Task.sleep(nanoseconds: 1_400_000_000)
                withAnimation { copied = false }
            }
        } label: {
            Label(copied ? "Copiado" : "Copiar", systemImage: copied ? "checkmark" : "doc.on.doc")
                .font(.caption2.weight(.medium))
                .foregroundStyle(.secondary)
                .contentTransition(.symbolEffect(.replace))
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Copiar respuesta")
    }

    private var exportMenu: some View {
        Menu {
            Button {
                export(.pdf)
            } label: {
                Label("PDF", systemImage: "doc.richtext")
            }
            Button {
                export(.word)
            } label: {
                Label("Word (.docx)", systemImage: "doc.text")
            }
        } label: {
            Label("Exportar", systemImage: "square.and.arrow.up")
                .font(.caption2.weight(.medium))
                .foregroundStyle(.secondary)
        }
        .accessibilityLabel("Exportar respuesta como documento")
    }

    private func export(_ kind: ExportKind) {
        do {
            let url = try DocumentExporter.export(kind, markdown: parsed.plainText)
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
            shareFile = ShareFile(url: url)
        } catch {
            exportFailed = true
        }
    }

    private var errorBubble: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .top, spacing: 10) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .foregroundStyle(.orange)
                Text(message.text)
                    .font(.subheadline)
                    .textSelection(.enabled)
            }
            if let onRetry {
                Button(action: onRetry) {
                    Label("Reintentar", systemImage: "arrow.clockwise")
                        .font(.footnote.weight(.semibold))
                }
            }
        }
        .padding(14)
        .glass(in: shape, material: .ultraThinMaterial, tint: .red)
    }
}

struct ThinkingBubble: View {
    var label = "Pensando…"
    @State private var animating = false

    var body: some View {
        HStack {
            HStack(spacing: 10) {
                HStack(spacing: 5) {
                    ForEach(0..<3, id: \.self) { index in
                        Circle()
                            .fill(.secondary)
                            .frame(width: 7, height: 7)
                            .scaleEffect(animating ? 1 : 0.5)
                            .opacity(animating ? 1 : 0.35)
                            .animation(
                                .easeInOut(duration: 0.55).repeatForever(autoreverses: true).delay(Double(index) * 0.18),
                                value: animating
                            )
                    }
                }
                Text(label)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)
            .glass(in: Capsule(), material: .ultraThinMaterial)
            Spacer()
        }
        .onAppear { animating = true }
        .accessibilityLabel(label)
    }
}

// MARK: - Botones de la cápsula de acciones (cabecera)

private struct HeaderActionButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 17, weight: .semibold))
            .foregroundStyle(.primary)
            .frame(width: 40, height: 40)
            .contentShape(Circle())
            .opacity(configuration.isPressed ? 0.55 : 1)
            .scaleEffect(configuration.isPressed ? 0.92 : 1)
            .animation(.spring(response: 0.25, dampingFraction: 0.7), value: configuration.isPressed)
    }
}
