import SwiftUI

/// Difuminado progresivo transparente detrás de la cabecera:
/// evita el velo blancuzco de `.ultraThinMaterial` usando un degradado limpio que se funde
/// con el color del fondo hasta volverse totalmente transparente.
/// No intercepta toques: los mensajes y los botones de la cabecera siguen funcionando.
struct HeaderBlurBackdrop: View {
    @Environment(\.colorScheme) private var scheme

    /// Alto que cubre por debajo de la zona segura (cabecera ≈ 52 pt + degradado suave).
    private let extraHeight: CGFloat = 76

    private var baseColor: Color {
        scheme == .dark
            ? Color.black
            : Color(red: 0.96, green: 0.96, blue: 0.98)
    }

    var body: some View {
        GeometryReader { proxy in
            VStack(spacing: 0) {
                LinearGradient(
                    stops: [
                        .init(color: baseColor.opacity(0.92), location: 0.0),
                        .init(color: baseColor.opacity(0.68), location: 0.50),
                        .init(color: baseColor.opacity(0.22), location: 0.78),
                        .init(color: .clear, location: 1.0)
                    ],
                    startPoint: .top,
                    endPoint: .bottom
                )
                .frame(height: proxy.safeAreaInsets.top + extraHeight)

                Spacer(minLength: 0)
            }
            .ignoresSafeArea(edges: .top)
        }
        .allowsHitTesting(false)
    }
}
