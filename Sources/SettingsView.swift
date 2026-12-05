import SwiftUI

struct SettingsView: View {
    @EnvironmentObject private var settings: SettingsStore
    @Environment(\.dismiss) private var dismiss
    @State private var availableModels: [AIProvider: [String]] = [:]
    @State private var modelsStatus: [AIProvider: String] = [:]
    @State private var loadingProvider: AIProvider?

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

                        providerCard(.groq)
                        providerCard(.gemini)

                        GlassCard(title: "Personalidad (System Prompt)", icon: "person.text.rectangle") {
                            TextEditor(text: $settings.systemPrompt)
                                .scrollContentBackground(.hidden)
                                .frame(minHeight: 120)
                                .glassField()
                            Button("Restaurar valor por defecto") {
                                settings.systemPrompt = SettingsStore.defaultSystemPrompt
                            }
                            .font(.footnote.weight(.semibold))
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
                    Button("Cerrar teclado") { hideKeyboard() }
                }
            }
        }
    }

    private func keyBinding(_ provider: AIProvider) -> Binding<String> {
        provider == .groq ? $settings.groqKey : $settings.geminiKey
    }

    private func modelBinding(_ provider: AIProvider) -> Binding<String> {
        provider == .groq ? $settings.groqModel : $settings.geminiModel
    }

    private func providerCard(_ provider: AIProvider) -> some View {
        let title = provider.displayName + (settings.provider == provider ? " · activo" : "")
        return GlassCard(title: title, icon: "key.fill") {
            SecureField("API Key de \(provider.displayName)", text: keyBinding(provider))
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .glassField()

            HStack(spacing: 8) {
                TextField("Modelo", text: modelBinding(provider))
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .glassField()
                Menu {
                    ForEach(availableModels[provider] ?? provider.suggestedModels, id: \.self) { model in
                        Button(model) { modelBinding(provider).wrappedValue = model }
                    }
                } label: {
                    Image(systemName: "list.bullet")
                        .frame(width: 40, height: 40)
                        .glass(in: Circle())
                }
                .accessibilityLabel("Modelos sugeridos")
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
                Text("Este proveedor solo trabaja con texto. Para adjuntar imágenes usa \(AIProvider.gemini.displayName).")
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
