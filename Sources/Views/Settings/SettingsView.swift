import SwiftUI
import SwiftData
import UniformTypeIdentifiers

struct SettingsView: View {
    @EnvironmentObject private var settings: SettingsStore
    @Environment(\.modelContext) private var modelContext
    @Environment(\.dismiss) private var dismiss
    @State private var availableModels: [AIProvider: [String]] = [:]
    @State private var modelsStatus: [AIProvider: String] = [:]
    @State private var loadingProvider: AIProvider?
    @State private var showWizard = false
    @State private var showSkills = false
    @State private var showIntegrations = false
    @State private var backupShareFile: ShareFile?
    @State private var showBackupImporter = false
    @State private var backupStatus: String?

    /// Campo con el foco del teclado. Un único origen de verdad evita que el teclado se cierre al escribir o pegar.
    private enum Field: Hashable {
        case key(AIProvider)
        case model(AIProvider)
        case imageModel
        case memory
        case prompt
    }

    @FocusState private var focusedField: Field?

    var body: some View {
        NavigationStack {
            ZStack {
                LiquidBackground(calm: true).ignoresSafeArea()
                ScrollView {
                    VStack(spacing: 16) {
                        GlassCard(title: "Proveedor activo", icon: "bolt.horizontal.fill") {
                            Picker("Proveedor", selection: $settings.provider) {
                                ForEach(AIProvider.allCases) { provider in
                                    Text(provider.displayName).tag(provider)
                                }
                            }
                            .pickerStyle(.segmented)
                        }

                        GlassCard(title: "Claves gratuitas", icon: "wand.and.stars") {
                            Text("Te guiamos paso a paso para conseguir tu clave de \(AIProvider.gemini.displayName), \(AIProvider.groq.displayName) y \(AIProvider.nvidia.displayName). Puedes repetirlo cuando quieras, también para reemplazar una clave.")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                            Button {
                                showWizard = true
                            } label: {
                                Label("Configurar claves gratuitas", systemImage: "key.viewfinder")
                                    .font(.subheadline.weight(.semibold))
                                    .frame(maxWidth: .infinity)
                                    .padding(.horizontal, 16)
                                    .padding(.vertical, 11)
                                    .glass(in: Capsule(), material: .regularMaterial, tint: settings.provider == .groq ? nil : settings.provider.accentColor)
                            }
                            .buttonStyle(.plain)
                        }

                        providerCard(.groq)
                        providerCard(.gemini)
                        providerCard(.nvidia)

                        GlassCard(title: "Conexiones del Agente (GitHub y Drive)", icon: "link.badge.plus") {
                            Button {
                                showIntegrations = true
                            } label: {
                                Label("Conectar cuentas con OAuth (sin backend)", systemImage: "person.badge.key.fill")
                                    .font(.subheadline.weight(.semibold))
                                    .frame(maxWidth: .infinity)
                                    .padding(.horizontal, 16)
                                    .padding(.vertical, 11)
                                    .glass(in: Capsule(), material: .regularMaterial, tint: settings.provider == .groq ? nil : settings.provider.accentColor)
                            }
                            .buttonStyle(.plain)

                            Divider().opacity(0.3)

                            SecureField("Token manual de GitHub (ghp_…)", text: $settings.githubToken)
                                .textInputAutocapitalization(.never)
                                .autocorrectionDisabled()
                                .glassField()

                            SecureField("Access Token manual de Google Drive", text: $settings.driveToken)
                                .textInputAutocapitalization(.never)
                                .autocorrectionDisabled()
                                .glassField()
                        }

                        GlassCard(title: "Runner Remoto (Modo Agente)", icon: "terminal.fill") {
                            Toggle("Activar Runner Remoto", isOn: $settings.runnerEnabled)
                            TextField("URL del Runner (ej. https://runner.tudominio.com)", text: $settings.runnerURL)
                                .textInputAutocapitalization(.never)
                                .autocorrectionDisabled()
                                .keyboardType(.URL)
                                .glassField()
                            SecureField("Runner Token (Bearer)", text: $settings.runnerToken)
                                .textInputAutocapitalization(.never)
                                .autocorrectionDisabled()
                                .glassField()
                            Text("Opcional: conecta tu servidor Docker `agent-runner` para ejecutar terminal bash, clonar repos, instalar paquetes y correr pruebas en vivo.")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }

                        GlassCard(title: "Skills del Agente (SKILL.md)", icon: "sparkles") {
                            Text("Instala o crea habilidades compatibles con Claude (`SKILL.md` o `.zip`). Lauv las carga bajo demanda y también puede aprender nuevas si se lo pides.")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                            Button {
                                showSkills = true
                            } label: {
                                Label("Gestionar Skills", systemImage: "square.stack.3d.up.fill")
                                    .font(.subheadline.weight(.semibold))
                                    .frame(maxWidth: .infinity)
                                    .padding(.horizontal, 16)
                                    .padding(.vertical, 11)
                                    .glass(in: Capsule(), material: .regularMaterial, tint: settings.provider == .groq ? nil : settings.provider.accentColor)
                            }
                            .buttonStyle(.plain)
                        }

                        GlassCard(title: "Sobre mí (Memoria personal)", icon: "person.badge.shield.checkmark") {
                            TextEditor(text: $settings.personalMemory)
                                .focused($focusedField, equals: .memory)
                                .scrollContentBackground(.hidden)
                                .frame(minHeight: 90)
                                .glassField()
                            Text("Cuéntale a Lauv AI quién eres, tus gustos, proyectos o cómo prefieres que responda. Se aplica en el chat y en Orión Live.")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }

                        GlassCard(title: "Instrucciones (System Prompt)", icon: "person.text.rectangle") {
                            TextEditor(text: $settings.systemPrompt)
                                .focused($focusedField, equals: .prompt)
                                .scrollContentBackground(.hidden)
                                .frame(minHeight: 120)
                                .glassField()
                            Button("Restaurar valor por defecto") {
                                settings.systemPrompt = SettingsStore.defaultSystemPrompt
                            }
                            .font(.footnote.weight(.semibold))
                            Text("Define cómo se comporta y responde Lauv AI en tus conversaciones.")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }

                        GlassCard(title: "Memoria de la conversación", icon: "brain") {
                            Stepper(
                                "Mensajes de contexto: \(settings.historyLimit)",
                                value: $settings.historyLimit,
                                in: 2...60,
                                step: 2
                            )
                            Text("Cuántos mensajes recientes se envían en cada petición para que la IA recuerde lo hablado.")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }

                        GlassCard(title: "Respaldo de chats y memoria", icon: "externaldrive.badge.icloud") {
                            HStack(spacing: 10) {
                                Button {
                                    exportBackup()
                                } label: {
                                    Label("Exportar", systemImage: "square.and.arrow.up")
                                        .font(.subheadline.weight(.semibold))
                                        .frame(maxWidth: .infinity)
                                        .padding(.vertical, 10)
                                        .glass(in: Capsule(), material: .regularMaterial, tint: settings.provider == .groq ? nil : settings.provider.accentColor)
                                }
                                .buttonStyle(.plain)

                                Button {
                                    showBackupImporter = true
                                } label: {
                                    Label("Importar", systemImage: "square.and.arrow.down")
                                        .font(.subheadline.weight(.semibold))
                                        .frame(maxWidth: .infinity)
                                        .padding(.vertical, 10)
                                        .glass(in: Capsule(), material: .regularMaterial)
                                }
                                .buttonStyle(.plain)
                            }
                            if let backupStatus {
                                Text(backupStatus)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                            Text("Guarda tus conversaciones y tu memoria personal en un archivo .json para no perder nada si reinstalas la app.")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }

                        Text("Las API Keys se guardan en el Llavero de tu iPhone y solo se envían al proveedor elegido.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .multilineTextAlignment(.center)
                            .padding(.horizontal, 24)
                            .padding(.bottom, 20)
                    }
                    .padding(.horizontal, 16)
                    .padding(.top, 8)
                }
                // Cierra el teclado al arrastrar. No se usa un gesto de toque sobre todo el ScrollView:
                // se disparaba también al tocar un campo y cerraba el teclado antes de poder pegar la clave.
                .scrollDismissesKeyboard(.interactively)
            }
            .sheet(isPresented: $showWizard) {
                KeySetupWizard()
                    .environmentObject(settings)
            }
            .sheet(isPresented: $showSkills) {
                SkillsView()
            }
            .sheet(isPresented: $showIntegrations) {
                IntegrationsSettingsView()
                    .environmentObject(settings)
            }
            .sheet(item: $backupShareFile) { file in
                ShareSheet(url: file.url)
                    .presentationDetents([.medium, .large])
            }
            .fileImporter(
                isPresented: $showBackupImporter,
                allowedContentTypes: [.json],
                allowsMultipleSelection: false
            ) { result in
                switch result {
                case .success(let urls):
                    guard let url = urls.first else { return }
                    do {
                        backupStatus = try BackupManager.importBackup(from: url, into: modelContext, settings: settings)
                    } catch {
                        backupStatus = "No se pudo importar el respaldo: \(error.localizedDescription)"
                    }
                case .failure(let error):
                    backupStatus = error.localizedDescription
                }
            }
            .navigationTitle("Ajustes")
            .navigationBarTitleDisplayMode(.inline)
            .toolbarBackground(.hidden, for: .navigationBar)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Listo") { dismiss() }
                        .fontWeight(.semibold)
                }
                ToolbarItemGroup(placement: .keyboard) {
                    Spacer()
                    Button("Cerrar teclado") { focusedField = nil }
                }
            }
        }
    }

    private func exportBackup() {
        do {
            let url = try BackupManager.export(context: modelContext, settings: settings)
            backupShareFile = ShareFile(url: url)
            backupStatus = nil
        } catch {
            backupStatus = "No se pudo exportar el respaldo: \(error.localizedDescription)"
        }
    }

    private func keyBinding(_ provider: AIProvider) -> Binding<String> {
        switch provider {
        case .groq: return $settings.groqKey
        case .gemini: return $settings.geminiKey
        case .nvidia: return $settings.nvidiaKey
        }
    }

    private func modelBinding(_ provider: AIProvider) -> Binding<String> {
        switch provider {
        case .groq: return $settings.groqModel
        case .gemini: return $settings.geminiModel
        case .nvidia: return $settings.nvidiaModel
        }
    }

    private func providerCard(_ provider: AIProvider) -> some View {
        let title = provider.displayName + (settings.provider == provider ? " · activo" : "")
        return GlassCard(title: title, icon: "key.fill") {
            SecureField("API Key de \(provider.displayName)", text: keyBinding(provider))
                .focused($focusedField, equals: .key(provider))
                .submitLabel(.done)
                .onSubmit { focusedField = nil }
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .glassField()

            HStack(spacing: 8) {
                TextField("Modelo", text: modelBinding(provider))
                    .focused($focusedField, equals: .model(provider))
                    .submitLabel(.done)
                    .onSubmit { focusedField = nil }
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .glassField()
                Menu {
                    ForEach(availableModels[provider] ?? provider.suggestedModels, id: \.self) { model in
                        Button {
                            modelBinding(provider).wrappedValue = model
                        } label: {
                            if modelBinding(provider).wrappedValue == model {
                                Label(provider.modelLabel(model), systemImage: "checkmark")
                            } else {
                                Text(provider.modelLabel(model))
                            }
                        }
                    }
                } label: {
                    Image(systemName: "list.bullet")
                        .frame(width: 40, height: 40)
                        .glass(in: Circle())
                }
                .accessibilityLabel("Modelos sugeridos")
            }

            if provider == .gemini {
                Picker("Voz de Orión Live", selection: $settings.liveVoice) {
                    ForEach(SettingsStore.LiveVoice.allCases) { voice in
                        Text(voice.description).tag(voice.rawValue)
                    }
                }
                .font(.subheadline)

                Divider().opacity(0.3)

                Toggle("Búsqueda en Google en vivo", isOn: $settings.webSearchEnabled)
                    .font(.subheadline)
                Text("Permite a \(AIProvider.gemini.displayName) consultar Internet en tiempo real para información actualizada.")
                    .font(.caption)
                    .foregroundStyle(.secondary)

                Divider().opacity(0.3)

                Toggle("Usar \(AIProvider.gemini.displayName) para crear imágenes", isOn: $settings.useGeminiForImages)
                    .font(.subheadline)
                Text(settings.useGeminiForImages
                     ? "Intenta crear imágenes con Gemini (si falla, usa Pollinations AI gratis)."
                     : "Usa Pollinations AI gratis sin gastar cuota de tu clave.")
                    .font(.caption)
                    .foregroundStyle(.secondary)

                if settings.useGeminiForImages {
                    TextField("Modelo de imágenes", text: $settings.imageModel)
                        .focused($focusedField, equals: .imageModel)
                        .submitLabel(.done)
                        .onSubmit { focusedField = nil }
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .glassField()
                    Text("Por defecto: \(SettingsStore.defaultImageModel).")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }

            Button {
                Task { await loadModels(provider) }
            } label: {
                Label(loadingProvider == provider ? "Cargando…" : "Cargar modelos disponibles",
                      systemImage: "arrow.triangle.2.circlepath")
                    .font(.footnote.weight(.semibold))
            }
            .disabled(loadingProvider != nil)

            if let status = modelsStatus[provider] {
                Text(status)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Text(provider.keyHint)
                .font(.caption)
                .foregroundStyle(.secondary)

            if !provider.supportsImages {
                Text("Este proveedor trabaja con texto. Los archivos, imágenes y enlaces se envían automáticamente a \(AIProvider.gemini.displayName).")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
    }

    @MainActor
    private func loadModels(_ provider: AIProvider) async {
        loadingProvider = provider
        defer { loadingProvider = nil }
        do {
            let models = try await AIService.shared.availableModels(
                provider: provider,
                key: keyBinding(provider).wrappedValue
            )
            availableModels[provider] = models
            modelsStatus[provider] = models.isEmpty
                ? "No se encontraron modelos para esta clave."
                : "\(models.count) modelos disponibles. Elígelo en el botón de lista (☰)."
        } catch {
            modelsStatus[provider] = error.localizedDescription
        }
    }
}
