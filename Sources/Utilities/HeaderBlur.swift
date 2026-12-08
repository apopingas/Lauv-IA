import SwiftUI

/// Desenfoque progresivo detrás de la cabecera: opaco desde el borde superior de la pantalla hasta
/// el 55 % de su altura y transparente al final, justo debajo de la fila de modelo/personalidad.
/// No intercepta toques: los mensajes y los botones de la cabecera siguen funcionando.
struct HeaderBlurBackdrop: View {
    /// Alto que cubre por debajo de la zona segura (cabecera ≈ 56 pt + el degradado final).
    private let extraHeight: CGFloat = 78

    var body: some View {
        GeometryReader { proxy in
            VStack(spacing: 0) {
                Rectangle()
                    .fill(.ultraThinMaterial)
                    .frame(height: proxy.safeAreaInsets.top + extraHeight)
                    .mask(
                        LinearGradient(
                            stops: [
                                .init(color: Color.black.opacity(1.0), location: 0.0),
                                .init(color: Color.black.opacity(1.0), location: 0.55),
                                .init(color: Color.black.opacity(0.0), location: 1.0)
                            ],
                            startPoint: .top,
                            endPoint: .bottom
                        )
                    )
                Spacer(minLength: 0)
            }
            .ignoresSafeArea(edges: .top)
        }
        .allowsHitTesting(false)
    }
}
