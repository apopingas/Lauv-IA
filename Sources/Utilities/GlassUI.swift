import SwiftUI
import UIKit

// MARK: - Liquid Glass helpers

private let glassStroke = LinearGradient(
    colors: [Color.white.opacity(0.75), Color.white.opacity(0.06), Color.white.opacity(0.30)],
    startPoint: .topLeading,
    endPoint: .bottomTrailing
)

#if compiler(>=6.2)
@available(iOS 26.0, *)
private func nativeGlass(tint: Color?, interactive: Bool) -> Glass {
    var glass = Glass.regular
    if let tint { glass = glass.tint(tint.opacity(0.55)) }
    if interactive { glass = glass.interactive() }
    return glass
}
#endif

extension View {
    /// Liquid Glass nativo en iOS 26+; en iOS 17–25 usa `.ultraThinMaterial` con borde especular.
    @ViewBuilder
    func glass<S: InsettableShape>(
        in shape: S,
        material: Material = .ultraThinMaterial,
        tint: Color? = nil,
        interactive: Bool = false
    ) -> some View {
        #if compiler(>=6.2)
        if #available(iOS 26.0, *) {
            self.glassEffect(nativeGlass(tint: tint, interactive: interactive), in: shape)
        } else {
            legacyGlass(in: shape, material: material, tint: tint)
        }
        #else
        legacyGlass(in: shape, material: material, tint: tint)
        #endif
    }

    fileprivate func legacyGlass<S: InsettableShape>(in shape: S, material: Material, tint: Color?) -> some View {
        background {
            ZStack {
                shape.fill(material)
                if let tint {
                    shape.fill(tint.opacity(0.30))
                }
            }
            .shadow(color: .black.opacity(0.14), radius: 12, x: 0, y: 6)
        }
        .overlay {
            shape.strokeBorder(glassStroke, lineWidth: 0.5)
        }
    }

    /// Fondo sutil para campos de texto dentro de tarjetas de cristal.
    func glassField() -> some View {
        let shape = RoundedRectangle(cornerRadius: 14, style: .continuous)
        return self
            .padding(.horizontal, 12)
            .padding(.vertical, 10)
            .background(Color.primary.opacity(0.07), in: shape)
            .overlay { shape.strokeBorder(Color.white.opacity(0.18), lineWidth: 0.5) }
    }
}

struct GlassIconButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 16, weight: .semibold))
            .frame(width: 40, height: 40)
            .contentShape(Circle())   // todo el círculo responde al toque, no solo el icono
            .glass(in: Circle())
            .scaleEffect(configuration.isPressed ? 0.92 : 1)
            .animation(.spring(response: 0.25, dampingFraction: 0.7), value: configuration.isPressed)
    }
}

struct GlassCard<Content: View>: View {
    let title: String
    let icon: String
    private let content: Content

    init(title: String, icon: String, @ViewBuilder content: () -> Content) {
        self.title = title
        self.icon = icon
        self.content = content()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Label(title, systemImage: icon)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(.secondary)
            content
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .glass(in: RoundedRectangle(cornerRadius: 24, style: .continuous), material: .regularMaterial)
    }
}

// MARK: - Tema dinámico por proveedor (NVIDIA verde, Orion azul, Groq blanco)

extension AIProvider {
    var accentColor: Color {
        switch self {
        case .nvidia: return Color(red: 118 / 255, green: 185 / 255, blue: 0 / 255)   // #76B900
        case .gemini: return Color(red: 59 / 255, green: 130 / 255, blue: 246 / 255)  // #3B82F6
        case .groq:   return Color.white
        }
    }

    var secondaryAccent: Color {
        switch self {
        case .nvidia: return Color(red: 34 / 255, green: 197 / 255, blue: 94 / 255)   // #22C55E
        case .gemini: return Color(red: 56 / 255, green: 189 / 255, blue: 248 / 255)  // #38BDF8
        case .groq:   return Color(white: 0.82)
        }
    }

    /// Color de icono/texto sobre botones rellenos con el color del proveedor.
    var buttonForeground: Color {
        switch self {
        case .groq: return .black
        case .nvidia, .gemini: return .white
        }
    }

    /// Manchas de color para el fondo animado al iniciar un chat nuevo.
    var welcomeBlobs: [Color] {
        switch self {
        case .nvidia:
            return [
                Color(red: 0.46, green: 0.73, blue: 0.00),
                Color(red: 0.13, green: 0.77, blue: 0.37),
                Color(red: 0.05, green: 0.45, blue: 0.22),
                Color(red: 0.56, green: 0.90, blue: 0.24)
            ]
        case .gemini:
            return [
                Color(red: 0.23, green: 0.51, blue: 0.96),
                Color(red: 0.22, green: 0.74, blue: 0.97),
                Color(red: 0.12, green: 0.26, blue: 0.72),
                Color(red: 0.46, green: 0.73, blue: 1.00)
            ]
        case .groq:
            return [
                Color.white,
                Color(white: 0.76),
                Color(white: 0.52),
                Color(white: 0.90)
            ]
        }
    }
}

// MARK: - Fondo

/// `calm == false`: manchas animadas con el color del proveedor activo (pantalla de bienvenida / nuevo chat).
/// `calm == true`: negro puro OLED en modo oscuro (chat activo y ajustes).
struct LiquidBackground: View {
    var calm = false
    var provider: AIProvider = .gemini
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        ZStack {
            calmBase
            if !calm {
                colorful.transition(.opacity)
            }
        }
        .animation(.easeInOut(duration: 0.7), value: calm)
        .animation(.easeInOut(duration: 0.55), value: provider)
    }

    private var calmBase: some View {
        scheme == .dark
            ? Color.black
            : Color(red: 0.96, green: 0.96, blue: 0.98)
    }

    private var colorful: some View {
        let colors = provider.welcomeBlobs
        return TimelineView(.animation(minimumInterval: 1.0 / 24.0)) { context in
            let t = reduceMotion ? 0 : context.date.timeIntervalSinceReferenceDate
            GeometryReader { geo in
                ZStack {
                    blob(colors[0], phase: 0.0, speed: 0.13, t: t, size: geo.size)
                    blob(colors[1], phase: 2.0, speed: 0.10, t: t, size: geo.size)
                    blob(colors[2], phase: 3.9, speed: 0.11, t: t, size: geo.size)
                    blob(colors[3], phase: 5.3, speed: 0.09, t: t, size: geo.size)
                }
                .drawingGroup()   // compone las manchas en una sola pasada de GPU
            }
        }
    }

    private func blob(_ color: Color, phase: Double, speed: Double, t: Double, size: CGSize) -> some View {
        let x = 0.5 + 0.36 * sin(t * speed + phase)
        let y = 0.5 + 0.36 * cos(t * speed * 0.9 + phase * 1.3)
        let baseOpacity: Double = provider == .groq ? (scheme == .dark ? 0.24 : 0.22) : (scheme == .dark ? 0.42 : 0.34)
        return Circle()
            .fill(color.opacity(baseOpacity))
            .frame(width: size.width * 0.85, height: size.width * 0.85)
            .blur(radius: 75)
            .position(x: size.width * x, y: size.height * y)
    }
}

/// Cierra el teclado desde cualquier vista.
func hideKeyboard() {
    UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
}
