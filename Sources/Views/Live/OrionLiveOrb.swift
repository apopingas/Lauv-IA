import SwiftUI

/// Orbe minimalista y fluido al estilo ChatGPT Voice:
/// una esfera líquida de nubes sedosas que respira y se deforma suavemente con la voz,
/// sin anillos ni elementos distractores.
struct OrionLiveOrb: View {
    let state: GeminiLiveService.CallState
    let audioLevel: CGFloat
    let isMuted: Bool

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private let baseSize: CGFloat = 224

    private var energy: CGFloat {
        guard !isMuted, state != .failed else { return 0 }
        return min(max(audioLevel, 0), 1)
    }

    private var flowSpeed: Double {
        if reduceMotion { return 0.1 }
        if isMuted || state == .failed { return 0.18 }
        switch state {
        case .speaking: return 1.15
        case .listening: return 0.65
        case .connecting, .idle: return 0.45
        case .failed: return 0.15
        }
    }

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 60.0)) { timeline in
            let t = timeline.date.timeIntervalSinceReferenceDate * flowSpeed
            let level = Double(energy)
            let breathe = state == .connecting ? (1.0 + 0.035 * sin(t * 2.2)) : (1.0 + 0.015 * sin(t * 1.1))
            let scale = CGFloat(breathe + level * 0.13)
            let morphAmount = reduceMotion ? 0.0 : (0.012 + level * 0.055)

            ZStack {
                // Resplandor ambiental muy sutil detrás del orbe
                Circle()
                    .fill(
                        RadialGradient(
                            colors: [
                                LiveTheme.sky.opacity(0.24 + level * 0.18),
                                LiveTheme.violet.opacity(0.14 + level * 0.12),
                                .clear
                            ],
                            center: .center,
                            startRadius: 20,
                            endRadius: 155
                        )
                    )
                    .frame(width: 310, height: 310)
                    .scaleEffect(CGFloat(1.0 + level * 0.18))
                    .blur(radius: 18)

                // Esfera líquida de nubes sedosas
                fluidCloudSphere(t: t, level: level)
                    .frame(width: baseSize, height: baseSize)
                    .clipShape(OrganicOrbShape(phase: t, morph: morphAmount))
                    .overlay {
                        // Borde luminoso interno casi imperceptible para darle volumen
                        OrganicOrbShape(phase: t, morph: morphAmount)
                            .strokeBorder(
                                LinearGradient(
                                    colors: [
                                        Color.white.opacity(0.45),
                                        LiveTheme.sky.opacity(0.18),
                                        LiveTheme.violet.opacity(0.22),
                                        Color.white.opacity(0.12)
                                    ],
                                    startPoint: .topLeading,
                                    endPoint: .bottomTrailing
                                ),
                                lineWidth: 1.0
                            )
                    }
                    .scaleEffect(scale)
                    .shadow(color: LiveTheme.sky.opacity(0.22 + level * 0.25), radius: 28 + CGFloat(level) * 20)
                    .shadow(color: LiveTheme.violet.opacity(0.20 + level * 0.20), radius: 42)
            }
            .frame(width: 310, height: 310)
        }
        .animation(.easeOut(duration: 0.16), value: energy)
        .animation(.easeInOut(duration: 0.45), value: state)
        .saturation(isMuted ? 0.12 : (state == .failed ? 0.25 : 1.0))
        .opacity(state == .failed ? 0.45 : 1.0)
        .accessibilityHidden(true)
    }

    // MARK: - Nubes líquidas internas

    private func fluidCloudSphere(t: Double, level: Double) -> some View {
        Canvas { context, size in
            let w = Double(size.width)
            let h = Double(size.height)
            let rect = CGRect(origin: .zero, size: size)

            // Base azul-cielo suave y luminosa (sensación etérea tipo nube iluminada)
            context.fill(
                Path(rect),
                with: .radialGradient(
                    Gradient(colors: [
                        Color(red: 0.88, green: 0.94, blue: 1.0),
                        LiveTheme.sky.opacity(0.92),
                        LiveTheme.indigo.opacity(0.88),
                        Color(red: 0.14, green: 0.16, blue: 0.42)
                    ]),
                    center: CGPoint(x: size.width * 0.36, y: size.height * 0.30),
                    startRadius: 6,
                    endRadius: size.width * 0.68
                )
            )

            // Corrientes fluidas de nubes suaves
            context.drawLayer { layer in
                layer.addFilter(.blur(radius: 26))

                let clouds: [(color: Color, xAmp: Double, yAmp: Double, xFreq: Double, yFreq: Double, phase: Double, radius: Double, alpha: Double)] = [
                    // Nube blanca nacarada principal (arriba-izquierda)
                    (.white,             0.20, 0.18, 0.70, 0.55, 0.2, 0.62, 0.78),
                    // Corriente celeste luminosa
                    (LiveTheme.sky,      0.26, 0.22, -0.60, 0.85, 1.6, 0.68, 0.82),
                    // Corriente violeta suave
                    (LiveTheme.violet,   0.25, 0.26, 0.80, -0.65, 3.1, 0.66, 0.75),
                    // Profundidad índigo inferior
                    (LiveTheme.indigo,   0.22, 0.20, -0.50, -0.75, 4.4, 0.72, 0.85),
                    // Destello blanco sedoso reactivo a la voz
                    (.white,             0.16, 0.16, 1.05, 0.90, 2.3, 0.46 + level * 0.18, 0.55 + level * 0.35)
                ]

                for cloud in clouds {
                    let drift = 1.0 + level * 0.28
                    let cx = w * 0.5 + sin(t * cloud.xFreq + cloud.phase) * w * cloud.xAmp * drift
                    let cy = h * 0.5 + cos(t * cloud.yFreq + cloud.phase * 1.15) * h * cloud.yAmp * drift
                    let d = w * cloud.radius
                    let cloudRect = CGRect(x: cx - d / 2, y: cy - d / 2, width: d, height: d)

                    layer.fill(
                        Path(ellipseIn: cloudRect),
                        with: .radialGradient(
                            Gradient(colors: [
                                cloud.color.opacity(cloud.alpha),
                                cloud.color.opacity(cloud.alpha * 0.35),
                                .clear
                            ]),
                            center: CGPoint(x: cx, y: cy),
                            startRadius: 2,
                            endRadius: d / 2
                        )
                    )
                }
            }

            // Velo superior sutil de profundidad esférica
            context.fill(
                Path(rect),
                with: .radialGradient(
                    Gradient(colors: [
                        .clear,
                        Color(red: 0.08, green: 0.10, blue: 0.28).opacity(0.28)
                    ]),
                    center: CGPoint(x: size.width * 0.38, y: size.height * 0.32),
                    startRadius: size.width * 0.28,
                    endRadius: size.width * 0.58
                )
            )
        }
    }
}

// MARK: - Silueta orgánica ultra-suave

private struct OrganicOrbShape: InsettableShape {
    var phase: Double
    var morph: Double
    var insetAmount: CGFloat = 0

    func inset(by amount: CGFloat) -> some InsettableShape {
        var copy = self
        copy.insetAmount += amount
        return copy
    }

    func path(in rect: CGRect) -> Path {
        let insetRect = rect.insetBy(dx: insetAmount, dy: insetAmount)
        let center = CGPoint(x: insetRect.midX, y: insetRect.midY)
        let baseRadius = Double(min(insetRect.width, insetRect.height) / 2)

        guard morph > 0.001 else {
            return Path(ellipseIn: insetRect)
        }

        let steps = 96
        var path = Path()
        for i in 0...steps {
            let theta = (Double(i) / Double(steps)) * .pi * 2.0
            let deform =
                sin(theta * 2.0 + phase * 1.4) * 0.55 +
                cos(theta * 3.0 - phase * 1.1) * 0.30 +
                sin(theta * 4.0 + phase * 0.8) * 0.15
            let r = baseRadius * (1.0 - morph + deform * morph)
            let point = CGPoint(
                x: center.x + CGFloat(cos(theta) * r),
                y: center.y + CGFloat(sin(theta) * r)
            )
            if i == 0 {
                path.move(to: point)
            } else {
                path.addLine(to: point)
            }
        }
        path.closeSubpath()
        return path
    }
}
