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

// MARK: - Fondo

/// `calm == false`: manchas de color animadas (pantalla de bienvenida).
/// `calm == true`: fondo casi negro y estático.
struct LiquidBackground: View {
    var calm = false
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        ZStack {
            calmBase
            if !calm {
                colorful.transition(.opacity)
            }
        }
        .animation(.easeInOut(duration: 1.2), value: calm)
    }

    private var calmBase: some View {
        ZStack {
            scheme == .dark
                ? Color(red: 0.015, green: 0.015, blue: 0.025)
                : Color(red: 0.95, green: 0.95, blue: 0.97)
            RadialGradient(
                colors: [Color.indigo.opacity(scheme == .dark ? 0.16 : 0.10), Color.clear],
                center: .top,
                startRadius: 0,
                endRadius: 420
            )
        }
    }

    private var colorful: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 24.0)) { context in
            let t = reduceMotion ? 0 : context.date.timeIntervalSinceReferenceDate
            GeometryReader { geo in
                ZStack {
                    blob(.indigo, phase: 0.0, speed: 0.13, t: t, size: geo.size)
                    blob(.cyan, phase: 2.1, speed: 0.10, t: t, size: geo.size)
                    blob(.purple, phase: 4.2, speed: 0.12, t: t, size: geo.size)
                    blob(.pink, phase: 5.4, speed: 0.09, t: t, size: geo.size)
                }
                .drawingGroup()   // compone las manchas en una sola pasada de GPU
            }
        }
    }

    private func blob(_ color: Color, phase: Double, speed: Double, t: Double, size: CGSize) -> some View {
        let x = 0.5 + 0.38 * sin(t * speed + phase)
        let y = 0.5 + 0.38 * cos(t * speed * 0.9 + phase * 1.3)
        return Circle()
            .fill(color.opacity(scheme == .dark ? 0.50 : 0.40))
            .frame(width: size.width * 0.85, height: size.width * 0.85)
            .blur(radius: 70)
            .position(x: size.width * x, y: size.height * y)
    }
}

/// Cierra el teclado desde cualquier vista.
func hideKeyboard() {
    UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
}
