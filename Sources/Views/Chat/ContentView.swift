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
    @ObservedObject private var speech = SpeechPlayer.shared
    @ObservedObject private var router = AppRouter.shared
    @ObservedObject private var artifactStore = ArtifactStore.shared
    @FocusState private var inputFocused: Bool

    @State private var showSettings = false
    @State private var showArtifacts = false
    @State private var showBrowser = false
    @State private var showContextPopover = false
    @State private var showPhotoPicker = false
    @State private var showCamera = false
    @State private var showLiveCall = false
    @State private var showFileImporter = false
    @State private var showSetup = false
    @State private var isAtBottom = true
    @State private var editingMessage: ChatMessage?
    @State private var editingText = ""
    @State private var pickerItems: [PhotosPickerItem] = []
    @State private var dictationBase = ""

    // Menú lateral de historial. `drawerOffset` es la posición en reposo (0 = abierto, -ancho = cerrado);
    // `dragOffset` sigue al dedo en coordenadas globales con bloqueo de eje para evitar tirones.
    private enum DragAxis { case horizontal, vertical }
    @State private var drawerOffset: CGFloat = -320
    @State private var drawerWidth: CGFloat = 320
    @State private var dragOffset: CGFloat = 0
    @State private var dragAxis: DragAxis?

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

            // Mantener montado fuera de pantalla evita crear HistoryView y su @Query en el primer frame del gesto.
            historyDrawer
        }
        .background {
            GeometryReader { proxy in
                Color.clear
                    .onChange(of: proxy.size.width, initial: true) { _, width in
                        let target = min(width * 0.8, 320)
                        drawerWidth = target
                        if drawerOffset < 0 { drawerOffset = -target }
                    }
            }
        }
    }

    // MARK: Menú lateral de historial

    private var isDrawerOpen: Bool {
        drawerOffset >= -1
    }

    private var drawerX: CGFloat {
        min(0, max(-drawerWidth, drawerOffset + dragOffset))
    }

    private var drawerProgress: CGFloat {
        guard drawerWidth > 0 else { return 0 }
        return max(0, min(1, (drawerX + drawerWidth) / drawerWidth))
    }

    /// Arrastre horizontal en espacio global con bloqueo de eje:
    /// una vez detectado el deslizamiento horizontal, sigue al dedo sin saltos ni vibración.
    private var drawerDragGesture: some Gesture {
        DragGesture(minimumDistance: 10, coordinateSpace: .global)
            .onChanged { value in
                let dx = value.translation.width
                let dy = value.translation.height

                if dragAxis == nil {
                    guard max(abs(dx), abs(dy)) > 8 else { return }
                    if abs(dx) > abs(dy) * 1.15 {
                        // Solo abre hacia la derecha cuando está cerrado, o cierra hacia la izquierda cuando está abierto.
                        if (!isDrawerOpen && dx > 0) || (isDrawerOpen && dx < 0) {
                            dragAxis = .horizontal
                        } else {
                            dragAxis = .vertical
                            return
                        }
                    } else {
                        dragAxis = .vertical
                        return
                    }
                }

                guard dragAxis == .horizontal else { return }
                dragOffset = dx
            }
            .onEnded { value in
                let wasHorizontal = dragAxis == .horizontal
                dragAxis = nil
                guard wasHorizontal else {
                    dragOffset = 0
                    return
                }
                let projected = min(0, max(-drawerWidth, drawerOffset + value.predictedEndTranslation.width))
                let shouldOpen = projected > -drawerWidth * 0.5
                settleDrawer(open: shouldOpen)
            }
    }

    private func settleDrawer(open: Bool) {
        let wasOpen = isDrawerOpen
        if open {
            inputFocused = false
            if !wasOpen { UIImpactFeedbackGenerator(style: .light).impactOccurred() }
        }
        withAnimation(.spring(response: 0.30, dampingFraction: 0.88)) {
            drawerOffset = open ? 0 : -drawerWidth
            dragOffset = 0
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
            .allowsHitTesting(drawerProgress > 0.01)
            .accessibilityHidden(drawerProgress < 0.01)
    }

    // MARK: Capa del chat

    private var chatLayer: some View {
        ZStack {
            LiquidBackground(calm: !chat.messages.isEmpty, provider: settings.provider).ignoresSafeArea()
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
            handlePendingRouterAction()
        }
        .onChange(of: router.pendingAction) { _, _ in
            handlePendingRouterAction()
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
        .sheet(isPresented: $showArtifacts) {
            ArtifactsZoneView()
        }
        .sheet(isPresented: $showBrowser) {
            InAppBrowserSheet()
        }
        .sheet(isPresented: $showSetup) {
            KeySetupWizard()
                .environmentObject(settings)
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
                .environmentObject(chat)
                .environmentObject(settings)
        }
        .alert(
            "Editar mensaje",
            isPresented: Binding(
                get: { editingMessage != nil },
                set: { if !$0 { editingMessage = nil } }
            )
        ) {
            TextField("Mensaje", text: $editingText)
            Button("Enviar") {
                if let target = editingMessage {
                    chat.editMessage(target, newText: editingText, using: settings)
                }
                editingMessage = nil
            }
            Button("Cancelar", role: .cancel) { editingMessage = nil }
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

            // Bloque 2: nombre limpio sobre el fondo (sin burbuja, borde ni cristal).
            Text("Lauv AI")
                .font(.title3.weight(.bold))
                .lineLimit(1)
                .layoutPriority(1)

            Spacer(minLength: 0)

            // Bloque 3: cápsula independiente con acciones.
            HStack(spacing: 2) {
                Button {
                    showBrowser = true
                } label: {
                    Image(systemName: "safari")
                }
                .buttonStyle(HeaderActionButtonStyle())
                .accessibilityLabel("Navegador integrado")

                Button {
                    showArtifacts = true
                } label: {
                    ZStack(alignment: .topTrailing) {
                        Image(systemName: "sparkles.rectangle.stack")
                        if !artifactStore.artifacts.isEmpty {
                            Circle()
                                .fill(settings.provider.accentColor)
                                .frame(width: 7, height: 7)
                                .offset(x: 4, y: -3)
                        }
                    }
                }
                .buttonStyle(HeaderActionButtonStyle())
                .accessibilityLabel("Artifacts y archivos")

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

    /// Selector de proveedor y modelo compacto dentro del cuadro de texto.
    /// - Tocar: elige entre Orion, Groq y NVIDIA (o despliega submenús por proveedor).
    /// - Mantener presionado: despliega los modelos de chat/texto del proveedor activo.
    private var modelMenu: some View {
        Menu {
            ForEach(AIProvider.allCases) { provider in
                Menu {
                    Button {
                        settings.autoModeEnabled = false
                        settings.provider = provider
                    } label: {
                        Label("Usar \(provider.displayName)", systemImage: settings.provider == provider && !settings.autoModeEnabled ? "checkmark.circle.fill" : provider.symbol)
                    }
                    Divider()
                    ForEach(provider.suggestedModels, id: \.self) { model in
                        Button {
                            settings.autoModeEnabled = false
                            settings.provider = provider
                            settings.setModel(model, for: provider)
                        } label: {
                            if settings.provider == provider && settings.model(for: provider) == model {
                                Label(provider.modelLabel(model), systemImage: "checkmark")
                            } else {
                                Text(provider.modelLabel(model))
                            }
                        }
                    }
                } label: {
                    Label(
                        provider.displayName,
                        systemImage: settings.provider == provider && !settings.autoModeEnabled ? "checkmark" : provider.symbol
                    )
                }
            }
        } label: {
            HStack(spacing: 5) {
                Image(systemName: settings.provider.symbol)
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(settings.provider.accentColor)
                Text(settings.provider.displayName)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.primary.opacity(0.9))
                Image(systemName: "chevron.up.chevron.down")
                    .font(.system(size: 9, weight: .bold))
                    .foregroundStyle(.secondary)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .background(settings.provider.accentColor.opacity(settings.provider == .groq ? 0.12 : 0.16), in: Capsule())
            .overlay {
                Capsule().strokeBorder(settings.provider.accentColor.opacity(0.32), lineWidth: 0.5)
            }
            .fixedSize(horizontal: true, vertical: false)
        }
        .contextMenu {
            Section("Modelos de \(settings.provider.displayName)") {
                ForEach(settings.provider.suggestedModels, id: \.self) { model in
                    Button {
                        settings.autoModeEnabled = false
                        settings.setModel(model, for: settings.provider)
                    } label: {
                        if settings.model(for: settings.provider) == model {
                            Label(settings.provider.modelLabel(model), systemImage: "checkmark")
                        } else {
                            Text(settings.provider.modelLabel(model))
                        }
                    }
                }
            }
        }
        .animation(.easeInOut(duration: 0.25), value: settings.provider)
        .accessibilityLabel("Elegir proveedor y modelo")
    }

    private var activeContextModelID: String {
        if settings.autoModeEnabled, let last = chat.lastUsedModel, !last.trimmed.isEmpty {
            return last
        }
        return settings.model(for: settings.provider)
    }

    /// Botón «Automático» para enrutar cada mensaje al modelo ideal.
    private var autoModeButton: some View {
        Button {
            withAnimation(.easeInOut(duration: 0.2)) {
                settings.autoModeEnabled.toggle()
            }
        } label: {
            HStack(spacing: 4) {
                Image(systemName: "wand.and.stars")
                    .font(.system(size: 10, weight: .semibold))
                Text("Automático")
                    .font(.caption2.weight(.semibold))
            }
            .foregroundStyle(settings.autoModeEnabled ? settings.provider.buttonForeground : .secondary)
            .padding(.horizontal, 9)
            .padding(.vertical, 6)
            .background(
                settings.autoModeEnabled ? settings.provider.accentColor : Color.primary.opacity(0.08),
                in: Capsule()
            )
            .fixedSize(horizontal: true, vertical: false)
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Modo Automático")
    }

    /// Indicador circular de contexto consumido (anillo) con popover detallado y alerta ≥95%.
    private var contextRingButton: some View {
        let modelID = activeContextModelID
        let maxTokens = max(1, AIProvider.maxContext(for: modelID))
        let used = chat.usedContextTokens
        let ratio = min(1.0, Double(used) / Double(maxTokens))
        let percent = Int((ratio * 100).rounded())
        let ringColor: Color = ratio >= 0.90 ? .red : (ratio >= 0.70 ? .orange : .green)
        let isNearFull = ratio >= 0.95

        return Button {
            showContextPopover.toggle()
        } label: {
            ZStack {
                Circle()
                    .stroke(Color.primary.opacity(0.14), lineWidth: 3)
                Circle()
                    .trim(from: 0, to: max(0.03, ratio))
                    .stroke(ringColor, style: StrokeStyle(lineWidth: 3, lineCap: .round))
                    .rotationEffect(.degrees(-90))
                if isNearFull {
                    Image(systemName: "exclamationmark")
                        .font(.system(size: 9, weight: .bold))
                        .foregroundStyle(.red)
                }
            }
            .frame(width: 24, height: 24)
            .padding(4)
            .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Uso de contexto: \(percent)%")
        .popover(isPresented: $showContextPopover, attachmentAnchor: .rect(.bounds), arrowEdge: .bottom) {
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 6) {
                    Circle().fill(ringColor).frame(width: 8, height: 8)
                    Text(AIProvider.displayModelName(modelID))
                        .font(.subheadline.weight(.semibold))
                }
                Text("\(used.formatted()) / \(maxTokens.formatted()) tokens (\(percent)%)")
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.primary)
                Text("Máximo del modelo: \(maxTokens.formatted()) tokens")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                if isNearFull {
                    HStack(spacing: 6) {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .foregroundStyle(.red)
                        Text("Contexto lleno. Abre un chat nuevo para continuar sin perder calidad.")
                            .font(.caption2.weight(.medium))
                            .foregroundStyle(.red)
                    }
                    .padding(.top, 2)
                }
            }
            .padding(14)
            .frame(minWidth: 230, maxWidth: 270, alignment: .leading)
            .presentationCompactAdaptation(.popover)
        }
    }

    // MARK: Mensajes

    private var messagesList: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(spacing: 12) {
                    if chat.messages.isEmpty {
                        EmptyStateView(
                            provider: settings.provider,
                            needsKey: settings.makeConfig().apiKey.trimmed.isEmpty,
                            openSettings: { showSettings = true }
                        )
                        .padding(.top, 60)
                    }
                    ForEach(chat.messages) { message in
                        if message.isBlankAssistant {
                            ThinkingBubble(label: chat.isGeneratingImage ? "Creando imagen…" : "Pensando…")
                        } else {
                            let streamingThis = chat.isLoading && message.id == chat.messages.last?.id
                            MessageBubble(
                                message: message,
                                accent: settings.provider.accentColor,
                                onRetry: retryAction(for: message),
                                onEdit: editAction(for: message),
                                onRegenerate: regenerateAction(for: message),
                                isSpeaking: speech.speakingMessageID == message.id,
                                onToggleSpeak: { plainText in
                                    speech.toggle(messageID: message.id, text: plainText)
                                },
                                isStreaming: streamingThis
                            )
                            .equatable()
                        }
                    }
                    Color.clear
                        .frame(height: 1)
                        .id("bottom")
                        .onAppear { isAtBottom = true }
                        .onDisappear { isAtBottom = false }
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 12)
                .animation(.spring(response: 0.4, dampingFraction: 0.85), value: chat.messages.count)
            }
            .scrollDismissesKeyboard(.interactively)
            .simultaneousGesture(TapGesture().onEnded { _ in inputFocused = false })
            .overlay(alignment: .bottomTrailing) {
                if !isAtBottom && !chat.messages.isEmpty {
                    Button {
                        scrollToBottom(proxy, animated: true)
                    } label: {
                        Image(systemName: "arrow.down")
                            .font(.system(size: 14, weight: .bold))
                            .foregroundStyle(.primary)
                            .frame(width: 38, height: 38)
                            .contentShape(Circle())
                            .glass(in: Circle(), material: .regularMaterial, interactive: true)
                    }
                    .buttonStyle(.plain)
                    .padding(.trailing, 16)
                    .padding(.bottom, 10)
                    .transition(.scale(scale: 0.8).combined(with: .opacity))
                    .accessibilityLabel("Ir al final del chat")
                }
            }
            .animation(.easeInOut(duration: 0.2), value: isAtBottom)
            // Solo baja al enviar un mensaje o cambiar de chat: nunca obliga a bajar mientras la IA escribe.
            .onChange(of: chat.messages.count) { oldCount, newCount in
                if newCount > oldCount { scrollToBottom(proxy, animated: true) }
            }
            .onChange(of: chat.currentID) { _, _ in
                speech.stop()
                isAtBottom = true
                scrollToBottom(proxy, animated: false)
            }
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

    private func editAction(for message: ChatMessage) -> (() -> Void)? {
        guard message.role == .user, !chat.isLoading, !message.text.isEmpty else { return nil }
        return {
            editingText = message.text
            editingMessage = message
        }
    }

    private func regenerateAction(for message: ChatMessage) -> (() -> Void)? {
        guard message.role == .assistant, !message.isError, !chat.isLoading else { return nil }
        return { chat.regenerate(from: message, using: settings) }
    }

    // MARK: Barra de escritura flotante

    private static let quickPrompts: [(title: String, icon: String, prompt: String)] = [
        ("Resumir", "text.alignleft", "Resume esto de forma clara y en puntos clave: "),
        ("Explicar simple", "lightbulb", "Explícame de forma muy sencilla y con un ejemplo: "),
        ("Traducir", "globe", "Traduce esto de forma natural al español: "),
        ("Crear PDF", "doc.richtext", "Créame un PDF bien estructurado sobre: "),
        ("Revisar código", "chevron.left.forwardslash.chevron.right", "Revisa este código, encuentra posibles errores y mejóralo:\n\n")
    ]

    private var quickPromptsStrip: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(Self.quickPrompts, id: \.title) { item in
                    Button {
                        chat.input = item.prompt
                        inputFocused = true
                    } label: {
                        Label(item.title, systemImage: item.icon)
                            .font(.caption.weight(.medium))
                            .foregroundStyle(.secondary)
                            .padding(.horizontal, 12)
                            .padding(.vertical, 7)
                            .glass(in: Capsule(), material: .ultraThinMaterial)
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 14)
        }
    }

    private var inputBar: some View {
        let canSend = !chat.input.trimmed.isEmpty || !chat.pendingImages.isEmpty || !chat.pendingFiles.isEmpty
        let showsVoiceButton = !canSend && !chat.isLoading
        let showPrompts = chat.messages.isEmpty
            && chat.input.isEmpty
            && !chat.isLoading
            && !chat.imageMode
            && chat.pendingImages.isEmpty
            && chat.pendingFiles.isEmpty

        return VStack(spacing: 8) {
            if showPrompts {
                quickPromptsStrip
                    .transition(.opacity.combined(with: .move(edge: .bottom)))
            }

            VStack(spacing: 6) {
                if chat.imageMode {
                    imageModeChip
                }
                if !chat.pendingImages.isEmpty || !chat.pendingFiles.isEmpty {
                    attachmentStrip
                }

                TextField(
                    chat.isLoading && chat.activeRunnerSessionId != nil
                        ? "Agregar mensaje a la cola…"
                        : (chat.imageMode ? "Describe la imagen que quieres crear…" : "Escribe un mensaje…"),
                    text: $chat.input,
                    axis: .vertical
                )
                    .focused($inputFocused)
                    .lineLimit(1...5)
                    .padding(.horizontal, 8)
                    .padding(.top, 6)
                    .padding(.bottom, 2)

                HStack(alignment: .center, spacing: 6) {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(alignment: .center, spacing: 6) {
                            attachMenu
                            fileButton
                            modelMenu
                            autoModeButton
                            contextRingButton

                            if settings.canUseRemoteRunner {
                                Button {
                                    settings.agentModeEnabled.toggle()
                                } label: {
                                    HStack(spacing: 4) {
                                        Image(systemName: "cpu")
                                            .font(.system(size: 11, weight: .semibold))
                                        Text("Agente")
                                            .font(.caption.weight(.semibold))
                                    }
                                    .foregroundStyle(settings.agentModeEnabled ? settings.provider.buttonForeground : .secondary)
                                    .padding(.horizontal, 9)
                                    .padding(.vertical, 6)
                                    .background(
                                        settings.agentModeEnabled ? settings.provider.accentColor : Color.primary.opacity(0.08),
                                        in: Capsule()
                                    )
                                }
                                .buttonStyle(.plain)
                                .accessibilityLabel("Activar modo Agente Remoto")
                            }
                        }
                        .padding(.vertical, 1)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)

                    // Micrófono contextual: solo con el campo de texto enfocado (o mientras se dicta).
                    if inputFocused || dictation.isRecording {
                        micButton
                            .transition(.scale.combined(with: .opacity))
                    }

                    if chat.isLoading && chat.activeRunnerSessionId != nil && !chat.input.trimmed.isEmpty {
                        Button {
                            chat.queueMessageWhileRunning(using: settings)
                        } label: {
                            Image(systemName: "text.badge.plus")
                                .font(.system(size: 15, weight: .bold))
                                .foregroundStyle(settings.provider.buttonForeground)
                                .frame(width: 38, height: 38)
                                .background(settings.provider.accentColor, in: Circle())
                        }
                        .accessibilityLabel("Enviar a la cola del agente")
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
            .padding(.horizontal, 8)
            .padding(.vertical, 6)
            .glass(in: RoundedRectangle(cornerRadius: 26, style: .continuous), material: .regularMaterial)
            .padding(.horizontal, 12)
            .padding(.top, 2)
            .padding(.bottom, 6)
        }
        .animation(.easeInOut(duration: 0.2), value: showPrompts)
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
            speech.stop()
            dictation.stop()
            inputFocused = false
            showLiveCall = true
        } label: {
            Image(systemName: "waveform")
                .font(.system(size: 16, weight: .bold))
                .foregroundStyle(settings.provider.buttonForeground)
                .frame(width: 38, height: 38)
                .background(
                    Circle().fill(LinearGradient(
                        colors: [settings.provider.accentColor, settings.provider.secondaryAccent],
                        startPoint: .top,
                        endPoint: .bottom
                    ))
                )
                .shadow(color: settings.provider.accentColor.opacity(0.45), radius: 8)
        }
        .animation(.easeInOut(duration: 0.25), value: settings.provider)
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
                .foregroundStyle(settings.provider.buttonForeground)
                .frame(width: 38, height: 38)
                .background(
                    Circle().fill(LinearGradient(
                        colors: [settings.provider.accentColor, settings.provider.secondaryAccent],
                        startPoint: .top,
                        endPoint: .bottom
                    ))
                )
                .contentTransition(.symbolEffect(.replace))
        }
        .disabled(!chat.isLoading && !canSend)
        .opacity(chat.isLoading || canSend ? 1 : 0.45)
        .animation(.easeInOut(duration: 0.25), value: settings.provider)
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

    private func handlePendingRouterAction() {
        guard let action = router.pendingAction else { return }
        router.pendingAction = nil
        switch action {
        case .openLive:
            speech.stop()
            dictation.stop()
            inputFocused = false
            settleDrawer(open: false)
            showLiveCall = true
        case .newChat:
            speech.stop()
            settleDrawer(open: false)
            chat.newConversation()
            inputFocused = true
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
