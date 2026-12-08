import SwiftUI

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
                        .glass(in: Capsule(), material: .regularMaterial, tint: .purple)
                }
                .buttonStyle(.plain)
            }
        }
        .frame(maxWidth: .infinity)
    }
}
