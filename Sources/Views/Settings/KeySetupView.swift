import SwiftUI
import SafariServices

// MARK: - Safari integrado

struct SafariView: UIViewControllerRepresentable {
    let url: URL

    func makeUIViewController(context: Context) -> SFSafariViewController {
        let configuration = SFSafariViewController.Configuration()
        configuration.entersReaderIfAvailable = false
        return SFSafariViewController(url: url, configuration: configuration)
    }

    func updateUIViewController(_ controller: SFSafariViewController, context: Context) {}
}

struct SafariDestination: Identifiable {
    let url: URL
    var id: String { url.absoluteString }
}

// MARK: - Datos de cada proveedor para el asistente

extension AIProvider {
    var keyConsoleURL: URL {
        switch self {
        case .gemini: return URL(string: "https://aistudio.google.com/apikey")!
        case .groq: return URL(string: "https://console.groq.com/keys")!
        case .claude: return URL(string: "https://console.anthropic.com/settings/keys")!
        }
    }

    var keyConsoleName: String {
        switch self {
        case .gemini: return "Google AI Studio"
        case .groq: return "Groq Console"
        case .claude: return "Anthropic Console"
        }
    }

    var keyGuideSteps: [String] {
        switch self {
        case .gemini:
            return [
                "Pulsa «Abrir Google AI Studio» e inicia sesión con tu cuenta de Google.",
                "Pulsa «Create API key» (Crear clave de API) y elige un proyecto.",
                "Copia la clave que aparece.",
                "Vuelve aquí y pulsa «Pegar desde el portapapeles»."
            ]
        case .groq:
            return [
                "Pulsa «Abrir Groq Console» y crea una cuenta o inicia sesión.",
                "Pulsa «Create API Key» y ponle un nombre.",
                "Copia la clave: solo se muestra una vez.",
                "Vuelve aquí y pulsa «Pegar desde el portapapeles»."
            ]
        case .claude:
            return [
                "Pulsa «Abrir Anthropic Console» e inicia sesión.",
                "Añade créditos en Billing: la API de Claude es de pago.",
                "Pulsa «Create Key» y copia la clave (empieza por sk-ant-).",
                "Vuelve aquí y pulsa «Pegar desde el portapapeles»."
            ]
        }
    }

    /// Devuelve el motivo si el texto no parece una clave de este proveedor; nil si es aceptable.
    func keyProblem(_ key: String) -> String? {
        if key.isEmpty { return "El portapapeles está vacío. Copia primero tu clave." }
        if key.contains(where: { $0.isWhitespace }) {
            return "Lo copiado contiene espacios o varias líneas. Copia solo la clave."
        }
        if key.count < 20 || key.count > 200 {
            return "Eso no parece una clave de API. Vuelve a copiarla completa."
        }
        if let owner = AIProvider.allCases.first(where: { $0 != self && $0.ownsKeyFormat(key) }) {
            if owner == .claude {
                return "Esa es una clave de \(owner.displayName). Se guarda desde Ajustes, no en este asistente."
            }
            return "Esa es una clave de \(owner.displayName). Pégala en el paso de \(owner.displayName)."
        }
        if self == .claude && !key.hasPrefix("sk-ant-") {
            return "Las claves de \(displayName) empiezan por sk-ant-. Vuelve a copiarla."
        }
        return nil
    }

    /// Reconoce el formato inconfundible de la clave de cada proveedor (para detectar claves pegadas en el sitio equivocado).
    fileprivate func ownsKeyFormat(_ key: String) -> Bool {
        switch self {
        case .groq: return key.hasPrefix("gsk_")
        case .gemini: return key.hasPrefix("AIza")
        case .claude: return key.hasPrefix("sk-ant-")
        }
    }
}

// MARK: - Asistente guiado

/// Flujo de 2 pasos para conseguir y guardar las claves gratuitas. Se muestra solo en el primer arranque
/// sin claves, y se puede abrir cuando se quiera desde Ajustes (también para reemplazar claves).
struct KeySetupWizard: View {
    @EnvironmentObject private var settings: SettingsStore
    @Environment(\.dismiss) private var dismiss

    private struct PasteResult {
        let text: String
        let isError: Bool
    }

    private let providers: [AIProvider] = [.gemini, .groq]

    @State private var step: Int
    @State private var safari: SafariDestination?
    @State private var results: [AIProvider: PasteResult] = [:]

    init(startAt step: Int = 0) {
        _step = State(initialValue: min(max(step, 0), 1))
    }

    private var provider: AIProvider { providers[step] }

    var body: some View {
        NavigationStack {
            ZStack {
                LiquidBackground(calm: true).ignoresSafeArea()
                ScrollView {
                    VStack(spacing: 16) {
                        progressHeader
                        stepCard
                        navigationButtons
                    }
                    .padding(.horizontal, 16)
                    .padding(.top, 8)
                    .padding(.bottom, 24)
                }
            }
            .navigationTitle("Configurar claves gratuitas")
            .navigationBarTitleDisplayMode(.inline)
            .toolbarBackground(.hidden, for: .navigationBar)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cerrar") { dismiss() }
                }
            }
        }
        .sheet(item: $safari) { destination in
            SafariView(url: destination.url)
                .ignoresSafeArea()
        }
    }

    // MARK: Piezas

    private var progressHeader: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                ForEach(providers.indices, id: \.self) { index in
                    Capsule()
                        .fill(index <= step ? Color.blue : Color.primary.opacity(0.15))
                        .frame(height: 5)
                }
            }
            Text("Paso \(step + 1) de \(providers.count)")
                .font(.footnote.weight(.semibold))
                .foregroundStyle(.secondary)
        }
        .padding(.horizontal, 4)
    }

    private var stepCard: some View {
        GlassCard(title: "\(provider.displayName) · \(provider.keyConsoleName)", icon: provider.symbol) {
            VStack(alignment: .leading, spacing: 8) {
                ForEach(Array(provider.keyGuideSteps.enumerated()), id: \.offset) { index, text in
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Text("\(index + 1).")
                            .font(.subheadline.weight(.semibold))
                            .monospacedDigit()
                            .foregroundStyle(.secondary)
                        Text(text)
                            .font(.subheadline)
                    }
                }
            }

            Button {
                safari = SafariDestination(url: provider.keyConsoleURL)
            } label: {
                actionLabel("Abrir \(provider.keyConsoleName)", systemImage: "safari")
            }
            .buttonStyle(.plain)

            Button {
                paste(for: provider)
            } label: {
                actionLabel("Pegar desde el portapapeles", systemImage: "doc.on.clipboard", tint: .blue)
            }
            .buttonStyle(.plain)

            if let result = results[provider] {
                Label(result.text, systemImage: result.isError ? "exclamationmark.triangle.fill" : "checkmark.circle.fill")
                    .font(.footnote)
                    .foregroundStyle(result.isError ? Color.orange : Color.green)
            }

            if let suffix = savedKeySuffix(for: provider) {
                Text("Clave guardada en el Llavero (termina en ••••\(suffix)). Pegar una nueva la reemplazará.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } else {
                Text("Todavía no hay clave guardada para \(provider.displayName).")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
    }

    private var navigationButtons: some View {
        HStack {
            if step > 0 {
                Button {
                    withAnimation { step -= 1 }
                } label: {
                    Label("Atrás", systemImage: "chevron.left")
                        .font(.subheadline.weight(.semibold))
                }
            }

            Spacer()

            if step < providers.count - 1 {
                Button {
                    withAnimation { step += 1 }
                } label: {
                    HStack(spacing: 6) {
                        Text(savedKeySuffix(for: provider) == nil ? "Omitir" : "Siguiente")
                        Image(systemName: "chevron.right")
                    }
                    .font(.subheadline.weight(.semibold))
                }
            } else {
                Button {
                    dismiss()
                } label: {
                    Text("Listo")
                        .font(.subheadline.weight(.semibold))
                }
            }
        }
        .padding(.horizontal, 6)
    }

    private func actionLabel(_ title: String, systemImage: String, tint: Color? = nil) -> some View {
        Label(title, systemImage: systemImage)
            .font(.subheadline.weight(.semibold))
            .frame(maxWidth: .infinity)
            .padding(.horizontal, 16)
            .padding(.vertical, 11)
            .glass(in: Capsule(), material: .regularMaterial, tint: tint)
    }

    // MARK: Lógica

    private func savedKeySuffix(for provider: AIProvider) -> String? {
        let key = settings.key(for: provider).trimmed
        guard !key.isEmpty else { return nil }
        return String(key.suffix(4))
    }

    private func paste(for provider: AIProvider) {
        guard UIPasteboard.general.hasStrings, let raw = UIPasteboard.general.string else {
            results[provider] = PasteResult(text: "El portapapeles está vacío. Copia primero tu clave.", isError: true)
            return
        }
        let key = raw.trimmed
        if let problem = provider.keyProblem(key) {
            results[provider] = PasteResult(text: problem, isError: true)
            return
        }
        settings.setKey(key, for: provider)
        results[provider] = PasteResult(text: "Clave de \(provider.displayName) guardada.", isError: false)
    }
}
