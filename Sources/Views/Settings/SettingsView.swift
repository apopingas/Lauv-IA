import SwiftUI

struct SettingsView: View {
    @EnvironmentObject private var settings: SettingsStore
    @Environment(\.dismiss) private var dismiss
    @State private var availableModels: [AIProvider: [String]] = [:]
    @State private var modelsStatus: [AIProvider: String] = [:]
    @State private var loadingProvider: AIProvider?
    @State private var showWizard = false
    @State private var showPaywall = false
    @AppStorage("userSubscriptionPlan") private var subscriptionPlan: String = "free"

    /// Campo con el foco del teclado. Un único origen de verdad evita que el teclado se cierre al escribir o pegar.
    private enum Field: Hashable {
        case key(AIProvider)
        case model(AIProvider)
        case imageModel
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

                        GlassCard(title: "Tu plan", icon: "crown.fill") {
                            let plan = SubscriptionPlan(rawValue: subscriptionPlan) ?? .free
                            HStack(alignment: .center, spacing: 12) {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text("Plan \(plan.title)")
                                        .font(.headline)
                                    Text(plan.price)
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                                Spacer(minLength: 0)
                                Button {
                                    showPaywall = true
                                } label: {
                                    Text("Ver planes")
                                        .font(.subheadline.weight(.semibold))
                                        .padding(.horizontal, 16)
                                        .padding(.vertical, 9)
                                        .glass(in: Capsule(), material: .regularMaterial, tint: .indigo)
                                }
                                .buttonStyle(.plain)
                            }
                        }

                        GlassCard(title: "Claves gratuitas", icon: "wand.and.stars") {
                            Text("Te guiamos paso a paso para conseguir tu clave de \(AIProvider.gemini.displayName) y de \(AIProvider.groq.displayName). Puedes repetirlo cuando quieras, también para reemplazar una clave.")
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
                                    .glass(in: Capsule(), material: .regularMaterial, tint: .blue)
                            }
                            .buttonStyle(.plain)
                        }

                        providerCard(.groq)
                        providerCard(.gemini)
                        providerCard(.claude)

                        GlassCard(title: "Personalidad (System Prompt)", icon: "person.text.rectangle") {
                            TextEditor(text: $settings.systemPrompt)
                                .focused($focusedField, equals: .prompt)
                                .scrollContentBackground(.hidden)
                                .frame(minHeight: 120)
                                .glassField()
                            Button("Restaurar valor por defecto") {
                                settings.systemPrompt = SettingsStore.defaultSystemPrompt
                            }
                            .font(.footnote.weight(.semibold))
                            Text("Este texto se usa con la personalidad «Asistente». Las demás personalidades (Programador, Corrector y Redactor, Tutor, Creativo) tienen su propio prompt y se eligen desde el chat.")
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
            .sheet(isPresented: $showPaywall) {
                PaywallView()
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

    private func keyBinding(_ provider: AIProvider) -> Binding<String> {
        switch provider {
        case .groq: return $settings.groqKey
        case .gemini: return $settings.geminiKey
        case .claude: return $settings.claudeKey
        }
    }

    private func modelBinding(_ provider: AIProvider) -> Binding<String> {
        switch provider {
        case .groq: return $settings.groqModel
        case .gemini: return $settings.geminiModel
        case .claude: return $settings.claudeModel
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
                TextField("Modelo de imágenes", text: $settings.imageModel)
                    .focused($focusedField, equals: .imageModel)
                    .submitLabel(.done)
                    .onSubmit { focusedField = nil }
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .glassField()
                Text("Se usa en el modo «Crear imagen». Por defecto: \(SettingsStore.defaultImageModel). La creación de imágenes puede requerir facturación activa en Google AI Studio.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Button {
                Task { await loadModels(provider) }
            } label: {
                Label(loadingProvider == provider ? "Cargando…" : "Cargar modelos disponibles",
                      systemImage: "arrow.triangle.2.circlepath")
                    .font(.footnote.weight(.semibold))
            }
            .disabled(loadingProvider != nil)

            if provider == .claude {
                Text("Modelo activo: \(provider.modelLabel(modelBinding(provider).wrappedValue))")
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.secondary)
            }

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
