import SwiftUI

struct SettingsView: View {
    @EnvironmentObject private var settings: SettingsStore
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            ZStack {
                LiquidBackground(calm: true).ignoresSafeArea()
                ScrollView {
                    VStack(spacing: 16) {
                        engineCard
                        connectionCard

                        if settings.mode == .openRouter {
                            openRouterCard
                        } else {
                            ForEach(ModelFamily.allCases) { family in
                                directKeyCard(family)
                            }
                        }

                        advancedCard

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

                        GlassCard(title: "Longitud de respuesta", icon: "text.alignleft") {
                            Stepper(
                                "Máximo: \(settings.maxTokens) tokens",
                                value: $settings.maxTokens,
                                in: 512...16384,
                                step: 512
                            )
                            Text("Límite de cada respuesta. Si tu saldo es bajo, un valor menor evita errores de crédito; la app también lo ajusta sola cuando puede.")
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

                        Text("Las claves se guardan en el Llavero de tu iPhone y solo se envían al servicio que elijas.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .multilineTextAlignment(.center)
                            .padding(.horizontal, 24)
                            .padding(.bottom, 20)
                    }
                    .padding(.horizontal, 16)
                    .padding(.top, 8)
                }
                .scrollDismissesKeyboard(.immediately)
                .simultaneousGesture(TapGesture().onEnded { _ in hideKeyboard() })
            }
            .navigationTitle("Ajustes")
            .navigationBarTitleDisplayMode(.inline)
            .toolbarBackground(.hidden, for: .navigationBar)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Listo") { dismiss() }
                        .fontWeight(.semibold)
                }
            }
        }
    }

    // MARK: Tarjetas

    private var engineCard: some View {
        GlassCard(title: "Motor activo", icon: "bolt.horizontal.fill") {
            Picker("Motor", selection: $settings.family) {
                ForEach(ModelFamily.allCases) { family in
                    Text(family.alias).tag(family)
                }
            }
            .pickerStyle(.segmented)
        }
    }

    private var connectionCard: some View {
        GlassCard(title: "Conexión", icon: "network") {
            Picker("Conexión", selection: $settings.mode) {
                ForEach(ConnectionMode.allCases) { mode in
                    Text(mode.title).tag(mode)
                }
            }
            .pickerStyle(.segmented)

            Text(settings.mode == .openRouter
                 ? "Una sola clave de OpenRouter sirve para todos los motores."
                 : "Cada motor usa su propia clave, gestionada en la consola de su fabricante.")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }

    private var openRouterCard: some View {
        GlassCard(title: "OpenRouter", icon: "key.fill") {
            SecureField("Clave de OpenRouter", text: $settings.openRouterKey)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .glassField()
            Text("Consigue tu clave en openrouter.ai/keys")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }

    private func directKeyCard(_ family: ModelFamily) -> some View {
        let title = family.alias + (settings.family == family ? " · activo" : "")
        return GlassCard(title: title, icon: "key.fill") {
            SecureField("Clave de \(family.alias)", text: Binding(
                get: { settings.key(for: family) },
                set: { settings.setKey($0, for: family) }
            ))
            .textInputAutocapitalization(.never)
            .autocorrectionDisabled()
            .glassField()
            Text(family.keyHint)
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }

    private var advancedCard: some View {
        GlassCard(title: "Avanzado", icon: "wrench.and.screwdriver") {
            DisclosureGroup("Identificador de modelo personalizado") {
                VStack(alignment: .leading, spacing: 10) {
                    Text("Déjalo vacío para usar el modelo por defecto. Solo cámbialo si ese modelo se retira o quieres probar otra versión (modo actual: \(settings.mode.title)).")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    ForEach(ModelFamily.allCases) { family in
                        VStack(alignment: .leading, spacing: 4) {
                            Text(family.alias)
                                .font(.caption.weight(.semibold))
                            TextField("Por defecto", text: Binding(
                                get: { settings.modelOverride(for: family) },
                                set: { settings.setModelOverride($0, for: family) }
                            ))
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                            .glassField()
                        }
                    }
                }
                .padding(.top, 8)
            }
            .font(.subheadline)
        }
    }
}
