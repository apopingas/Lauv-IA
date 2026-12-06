import SwiftUI
import UIKit

// MARK: - Planes

/// Plan elegido por el usuario. Se guarda en UserDefaults con la clave `userSubscriptionPlan`
/// ("free", "pro" o "ultra"); las vistas lo leen con `@AppStorage("userSubscriptionPlan")`.
enum SubscriptionPlan: String, CaseIterable, Identifiable {
    case free
    case pro
    case ultra

    var id: String { rawValue }

    static let storageKey = "userSubscriptionPlan"

    /// Plan guardado ahora mismo (para código que no es una vista, como el servicio de imágenes).
    static var current: SubscriptionPlan {
        SubscriptionPlan(rawValue: UserDefaults.standard.string(forKey: storageKey) ?? "free") ?? .free
    }

    var title: String {
        switch self {
        case .free: return "Gratis"
        case .pro: return "Pro"
        case .ultra: return "Ultra"
        }
    }

    var price: String {
        switch self {
        case .free: return "$0 COP / mes"
        case .pro: return "$100.000 COP / mes"
        case .ultra: return "$250.000 COP / mes"
        }
    }

    var symbol: String {
        switch self {
        case .free: return "sparkle"
        case .pro: return "bolt.fill"
        case .ultra: return "crown.fill"
        }
    }

    var features: [String] {
        switch self {
        case .free:
            return [
                "Acceso a Groq (respuestas ultrarrápidas) y Orión (Gemini) básico",
                "Generación de imágenes estándar gratuita (vía Pollinations AI)",
                "Funciones esenciales de chat con límites estándar"
            ]
        case .pro:
            return [
                "Desbloquea Claude (uso estándar para razonamiento y redacción)",
                "Generación de imágenes en alta calidad directamente con Gemini",
                "Lectura avanzada de enlaces web, YouTube y documentos"
            ]
        case .ultra:
            return [
                "Todo lo incluido en Pro en su máximo esplendor",
                "Acceso completo a todos los modelos de Claude (Opus, Sonnet y Haiku) con límite alto",
                "Prioridad máxima, generación de imágenes con Gemini y herramientas avanzadas sin restricciones"
            ]
        }
    }

    var buttonTitle: String {
        switch self {
        case .free: return "Continuar con Plan Gratis"
        case .pro: return "Activar Plan Pro — $100.000 COP"
        case .ultra: return "Activar Plan Ultra — $250.000 COP"
        }
    }
}

// MARK: - Vista de planes

struct PaywallView: View {
    @Environment(\.dismiss) private var dismiss
    @AppStorage("userSubscriptionPlan") private var subscriptionPlan: String = "free"
    @State private var selected: SubscriptionPlan = SubscriptionPlan.current

    private var activePlan: SubscriptionPlan {
        SubscriptionPlan(rawValue: subscriptionPlan) ?? .free
    }

    var body: some View {
        ZStack {
            LiquidBackground(calm: true).ignoresSafeArea()

            ScrollView {
                VStack(spacing: 14) {
                    VStack(spacing: 6) {
                        Text("Elige tu plan")
                            .font(.title.weight(.bold))
                        Text("Puedes cambiar de plan cuando quieras.")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }
                    .padding(.top, 56)
                    .padding(.bottom, 6)

                    ForEach(SubscriptionPlan.allCases) { plan in
                        planCard(plan)
                    }
                }
                .padding(.horizontal, 16)
                .padding(.bottom, 24)
            }
        }
        .overlay(alignment: .topTrailing) {
            Button {
                dismiss()
            } label: {
                Image(systemName: "xmark")
            }
            .buttonStyle(GlassIconButtonStyle())
            .accessibilityLabel("Cerrar")
            .padding(.trailing, 16)
            .padding(.top, 12)
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            confirmButton
        }
    }

    // MARK: Tarjeta de plan

    private func planCard(_ plan: SubscriptionPlan) -> some View {
        let isSelected = selected == plan
        let isActive = activePlan == plan
        let shape = RoundedRectangle(cornerRadius: 24, style: .continuous)

        return Button {
            withAnimation(.spring(response: 0.3, dampingFraction: 0.8)) {
                selected = plan
            }
            UISelectionFeedbackGenerator().selectionChanged()
        } label: {
            VStack(alignment: .leading, spacing: 12) {
                HStack(alignment: .center, spacing: 8) {
                    Image(systemName: plan.symbol)
                        .font(.title3)
                        .foregroundStyle(isSelected ? Color.indigo : Color.secondary)
                    Text(plan.title)
                        .font(.title3.weight(.bold))
                    if plan == .pro {
                        badge("Popular", tint: .indigo)
                    }
                    if isActive {
                        badge("Plan actual", tint: .green)
                    }
                    Spacer(minLength: 0)
                    Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                        .font(.title3)
                        .foregroundStyle(isSelected ? Color.indigo : Color.secondary)
                }

                Text(plan.price)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.secondary)

                VStack(alignment: .leading, spacing: 8) {
                    ForEach(plan.features, id: \.self) { feature in
                        HStack(alignment: .top, spacing: 8) {
                            Image(systemName: "checkmark")
                                .font(.caption.weight(.bold))
                                .foregroundStyle(.secondary)
                                .padding(.top, 3)
                            Text(feature)
                                .font(.footnote)
                                .foregroundStyle(.primary)
                                .multilineTextAlignment(.leading)
                        }
                    }
                }
            }
            .padding(16)
            .frame(maxWidth: .infinity, alignment: .leading)
            .glass(in: shape, material: .regularMaterial, tint: isSelected ? .indigo : nil)
            .overlay {
                shape.strokeBorder(isSelected ? Color.indigo : Color.clear, lineWidth: 2)
            }
            .contentShape(shape)
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Plan \(plan.title), \(plan.price)")
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }

    private func badge(_ text: String, tint: Color) -> some View {
        Text(text)
            .font(.caption2.weight(.bold))
            .foregroundStyle(tint)
            .padding(.horizontal, 8)
            .padding(.vertical, 3)
            .background(tint.opacity(0.22), in: Capsule())
    }

    // MARK: Botón inferior

    private var confirmButton: some View {
        Button {
            subscriptionPlan = selected.rawValue
            UINotificationFeedbackGenerator().notificationOccurred(.success)
            dismiss()
        } label: {
            Text(selected.buttonTitle)
                .font(.headline)
                .foregroundStyle(.white)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 16)
                .background(
                    Capsule().fill(LinearGradient(colors: [.blue, .indigo], startPoint: .leading, endPoint: .trailing))
                )
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .background(.ultraThinMaterial)
    }
}
