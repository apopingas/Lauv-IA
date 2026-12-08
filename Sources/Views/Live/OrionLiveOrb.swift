import SwiftUI

/// Orbe reactivo de Orión para la llamada de voz en tiempo real.
/// Combina aura atmosférica, anillos acústicos orgánicos, plasma líquido interno,
/// reflejos de cristal 3D y partículas orbitales con profundidad.
struct OrionLiveOrb: View {
    let state: GeminiLiveService.CallState
    let audioLevel: CGFloat
    let isMuted: Bool

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private let sphereSize: CGFloat = 204
    private let canvasSize: CGFloat = 360

    private var energy: CGFloat {
        guard !isMuted, state != .failed else { return 0 }
        return min(max(audioLevel, 0), 1)
    }

    private var speedMultiplier: Double {
        if reduceMotion { return 0.12 }
        if isMuted || state == .failed { return 0.25 }
        switch state {
        case .speaking: return 1.55
        case .listening: return 1.0
        case .connecting, .idle: return 0.75
        case .failed: return 0.2
        }
    }

    private var accentColor: Color {
        switch state {
        case .speaking: return LiveTheme.magenta
        case .listening: return LiveTheme.cyan
        case .connecting, .idle: return LiveTheme.violet
        case .failed: return Color.red.opacity(0.75)
        }
    }

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 60.0)) { timeline in
            let rawTime = timeline.date.timeIntervalSinceReferenceDate
            let t = rawTime * speedMultiplier

            ZStack {
                ambientAura(t: t)
                orbitalParticles(t: t, inFront: false)
                acousticRings(t: t)
                plasmaSphere(t: t)
                    .scaleEffect(1.0 + energy * 0.14)
                orbitalParticles(t: t, inFront: true)
            }
            .frame(width: canvasSize, height: canvasSize)
        }
        .animation(.easeOut(duration: 0.14), value: energy)
        .animation(.easeInOut(duration: 0.45), value: state)
        .saturation(isMuted ? 0.22 : (state == .failed ? 0.35 : 1.0))
        .opacity(state == .failed ? 0.5 : 1.0)
        .accessibilityHidden(true)
    }

    // MARK: - Aura atmosférica

    private func ambientAura(t: Double) -> some View {
        let pulse = CGFloat(1.0 + 0.05 * sin(t * 1.4)) + energy * 0.22
        return ZStack {
            Circle()
                .fill(RadialGradient(
                    colors: [
                        LiveTheme.violet.opacity(0.38 + Double(energy) * 0.24),
                        LiveTheme.indigo.opacity(0.18),
                        .clear
                    ],
                    center: .center,
                    startRadius: 30,
                    endRadius: 175
                ))
                .frame(width: 350, height: 350)
                .scaleEffect(pulse)

            Circle()
                .fill(RadialGradient(
                    colors: [
                        accentColor.opacity(0.28 + Double(energy) * 0.28),
                        .clear
                    ],
                    center: .center,
                    startRadius: 10,
                    endRadius: 135
                ))
                .frame(width: 270, height: 270)
                .offset(
                    x: CGFloat(cos(t * 0.7)) * 14,
                    y: CGFloat(sin(t * 0.9)) * 14
                )
                .blur(radius: 18)
        }
    }

    // MARK: - Anillos acústicos orgánicos

    private func acousticRings(t: Double) -> some View {
        Canvas { context, size in
            let center = CGPoint(x: size.width / 2, y: size.height / 2)
            let baseRadius = Double(sphereSize / 2) + 10.0
            let level = Double(energy)

            // Tres ondas fluidas concéntricas que se deforman con la voz
            let ringConfigs: [(offset: Double, amp: Double, freqA: Double, freqB: Double, phase: Double, opacity: Double, width: CGFloat, color: Color)] = [
                (8,  5.0 + level * 22.0, 3, 5,  t * 1.4,       0.55 + level * 0.35, 1.8, LiveTheme.lavender),
                (18, 4.0 + level * 28.0, 4, 7, -t * 1.1 + 1.2, 0.36 + level * 0.30, 1.3, accentColor),
                (30, 3.0 + level * 32.0, 2, 6,  t * 0.8 + 2.5, 0.22 + level * 0.25, 1.0, LiveTheme.violet)
            ]

            for ring in ringConfigs {
                let path = organicRingPath(
                    center: center,
                    radius: baseRadius + ring.offset + level * 14.0,
                    amplitude: ring.amp,
                    freqA: ring.freqA,
                    freqB: ring.freqB,
                    phase: ring.phase
                )

                // Halo suave del anillo
                context.drawLayer { layer in
                    layer.blendMode = .plusLighter
                    layer.addFilter(.blur(radius: 5))
                    layer.stroke(
                        path,
                        with: .color(ring.color.opacity(ring.opacity * 0.65)),
                        lineWidth: ring.width * 2.4
                    )
                }

                // Trazo fino nítido
                context.drawLayer { layer in
                    layer.blendMode = .plusLighter
                    layer.stroke(
                        path,
                        with: .color(ring.color.opacity(ring.opacity)),
                        lineWidth: ring.width
                    )
                }
            }

            // Arco giratorio sutil mientras se conecta
            if state == .connecting || state == .idle {
                let orbitRadius = CGFloat(baseRadius + 14.0)
                let startAngle = Angle.radians(t * 2.4)
                let endAngle = Angle.radians(t * 2.4 + .pi * 0.72)

                var arc = Path()
                arc.addArc(
                    center: center,
                    radius: orbitRadius,
                    startAngle: startAngle,
                    endAngle: endAngle,
                    clockwise: false
                )

                context.drawLayer { layer in
                    layer.blendMode = .plusLighter
                    layer.addFilter(.blur(radius: 3))
                    layer.stroke(
                        arc,
                        with: .color(LiveTheme.cyan.opacity(0.75)),
                        style: StrokeStyle(lineWidth: 2.5, lineCap: .round)
                    )
                }
            }
        }
        .frame(width: canvasSize, height: canvasSize)
    }

    private func organicRingPath(
        center: CGPoint,
        radius: Double,
        amplitude: Double,
        freqA: Double,
        freqB: Double,
        phase: Double
    ) -> Path {
        let steps = 96
        var path = Path()
        for i in 0...steps {
            let theta = (Double(i) / Double(steps)) * .pi * 2
            let wave = sin(theta * freqA + phase) * 0.65
                     + cos(theta * freqB - phase * 1.3) * 0.35
            let r = radius + wave * amplitude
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

    // MARK: - Esfera de plasma y cristal

    private func plasmaSphere(t: Double) -> some View {
        let level = Double(energy)
        let rimRotation = Angle.radians(t * 0.55)

        return ZStack {
            // 1. Fondo profundo del núcleo
            Circle()
                .fill(RadialGradient(
                    colors: [
                        Color(red: 0.16, green: 0.06, blue: 0.38),
                        Color(red: 0.07, green: 0.03, blue: 0.18),
                        Color(red: 0.03, green: 0.01, blue: 0.09)
                    ],
                    center: .init(x: 0.42, y: 0.38),
                    startRadius: 8,
                    endRadius: sphereSize * 0.62
                ))

            // 2. Plasma fluido interno en Canvas (acelerado por GPU)
            Canvas { context, size in
                let wf = Double(size.width)
                let hf = Double(size.height)
                let cx = size.width / 2
                let cy = size.height / 2

                context.drawLayer { layer in
                    layer.blendMode = .plusLighter
                    layer.addFilter(.blur(radius: 22))

                    let blobs: [(color: Color, rx: Double, ry: Double, sx: Double, sy: Double, phase: Double, size: Double)] = [
                        (LiveTheme.purple,   0.26, 0.24, 0.9,  1.1, 0.0, 0.66),
                        (LiveTheme.violet,   0.28, 0.22, 1.2, -0.8, 1.7, 0.62),
                        (LiveTheme.cyan,     0.30, 0.28, -0.8, 1.3, 3.1, 0.52),
                        (LiveTheme.magenta,  0.24, 0.30, 1.1,  0.9, 4.6, 0.54),
                        (LiveTheme.lavender, 0.18, 0.18, -1.4, -1.1, 2.2, 0.44)
                    ]

                    for blob in blobs {
                        let reach = 1.0 + level * 0.35
                        let x = cx + CGFloat(sin(t * blob.sx + blob.phase) * wf * blob.rx * reach)
                        let y = cy + CGFloat(cos(t * blob.sy + blob.phase * 1.2) * hf * blob.ry * reach)
                        let d = CGFloat(wf * blob.size * (0.95 + level * 0.28))
                        let rect = CGRect(x: x - d / 2, y: y - d / 2, width: d, height: d)

                        layer.fill(
                            Path(ellipseIn: rect),
                            with: .radialGradient(
                                Gradient(colors: [
                                    blob.color.opacity(0.85),
                                    blob.color.opacity(0.25),
                                    .clear
                                ]),
                                center: CGPoint(x: x, y: y),
                                startRadius: 2,
                                endRadius: d / 2
                            )
                        )
                    }

                    // Núcleo incandescente central que brilla al hablar
                    let coreSize = CGFloat(wf * (0.34 + level * 0.24))
                    let coreX = cx + CGFloat(cos(t * 0.6) * 6.0)
                    let coreY = cy + CGFloat(sin(t * 0.8) * 6.0)
                    let coreRect = CGRect(x: coreX - coreSize / 2, y: coreY - coreSize / 2, width: coreSize, height: coreSize)
                    layer.fill(
                        Path(ellipseIn: coreRect),
                        with: .radialGradient(
                            Gradient(colors: [
                                Color.white.opacity(0.75 + level * 0.25),
                                LiveTheme.lavender.opacity(0.55),
                                .clear
                            ]),
                            center: CGPoint(x: coreX, y: coreY),
                            startRadius: 1,
                            endRadius: coreSize / 2
                        )
                    )
                }

                // Filamentos internos de energía (cáusticas suaves)
                context.drawLayer { layer in
                    layer.blendMode = .plusLighter
                    layer.addFilter(.blur(radius: 2.5))

                    for i in 0..<2 {
                        let shift = Double(i) * .pi
                        var ribbon = Path()
                        let steps = 40
                        for s in 0...steps {
                            let u = Double(s) / Double(steps)
                            let angle = u * .pi * 1.4 + t * (0.9 + Double(i) * 0.35) + shift
                            let r = (wf * 0.24) + sin(u * .pi * 3.0 + t * 2.2) * (10.0 + level * 14.0)
                            let pt = CGPoint(
                                x: cx + CGFloat(cos(angle) * r),
                                y: cy + CGFloat(sin(angle * 1.15) * r * 0.85)
                            )
                            if s == 0 { ribbon.move(to: pt) } else { ribbon.addLine(to: pt) }
                        }
                        layer.stroke(
                            ribbon,
                            with: .color(Color.white.opacity(0.28 + level * 0.32)),
                            style: StrokeStyle(lineWidth: 2.0, lineCap: .round)
                        )
                    }
                }
            }
            .clipShape(Circle())

            // 3. Viñeta interior para sensación de volumen esférico
            Circle()
                .fill(RadialGradient(
                    colors: [
                        .clear,
                        Color.black.opacity(0.18),
                        Color.black.opacity(0.52)
                    ],
                    center: .init(x: 0.36, y: 0.32),
                    startRadius: sphereSize * 0.28,
                    endRadius: sphereSize * 0.56
                ))

            // 4. Reflejo especular de cristal (superior izquierdo)
            Ellipse()
                .fill(LinearGradient(
                    colors: [Color.white.opacity(0.52), Color.white.opacity(0.06), .clear],
                    startPoint: .top,
                    endPoint: .bottom
                ))
                .frame(width: sphereSize * 0.54, height: sphereSize * 0.26)
                .rotationEffect(.degrees(-28))
                .offset(x: -sphereSize * 0.14, y: -sphereSize * 0.27)
                .blur(radius: 3)

            // 5. Rebote luminoso inferior derecho (subsurface glow)
            Ellipse()
                .fill(RadialGradient(
                    colors: [accentColor.opacity(0.45 + level * 0.3), .clear],
                    center: .center,
                    startRadius: 2,
                    endRadius: sphereSize * 0.26
                ))
                .frame(width: sphereSize * 0.48, height: sphereSize * 0.24)
                .rotationEffect(.degrees(-25))
                .offset(x: sphereSize * 0.18, y: sphereSize * 0.29)
                .blur(radius: 6)

            // 6. Borde Fresnel iridiscente giratorio
            Circle()
                .strokeBorder(
                    AngularGradient(
                        colors: [
                            Color.white.opacity(0.65),
                            LiveTheme.cyan.opacity(0.55),
                            LiveTheme.violet.opacity(0.25),
                            LiveTheme.magenta.opacity(0.65),
                            LiveTheme.lavender.opacity(0.45),
                            Color.white.opacity(0.65)
                        ],
                        center: .center,
                        angle: rimRotation
                    ),
                    lineWidth: 1.5
                )
        }
        .frame(width: sphereSize, height: sphereSize)
        .shadow(color: LiveTheme.purple.opacity(0.48 + level * 0.42), radius: 26 + CGFloat(level) * 32)
        .shadow(color: accentColor.opacity(0.25 + level * 0.35), radius: 12 + CGFloat(level) * 18)
    }

    // MARK: - Partículas orbitales 3D

    private func orbitalParticles(t: Double, inFront: Bool) -> some View {
        Canvas { context, size in
            let center = CGPoint(x: size.width / 2, y: size.height / 2)
            let count = 14
            let level = Double(energy)

            for i in 0..<count {
                let seed = Double(i)
                let orbitSpeed = (0.35 + (seed.truncatingRemainder(dividingBy: 5)) * 0.11) * (i % 2 == 0 ? 1 : -1)
                let angle = t * orbitSpeed + seed * 1.37
                let z = sin(angle) // -1 atrás, +1 adelante
                if inFront ? (z < 0) : (z >= 0) { continue }

                let tilt = (seed - Double(count) / 2) * 0.26
                let radiusX = (Double(sphereSize) * 0.62) + (seed.truncatingRemainder(dividingBy: 4)) * 13.0 + level * 16.0
                let radiusY = radiusX * (0.32 + (seed.truncatingRemainder(dividingBy: 3)) * 0.14)

                let localX = cos(angle) * radiusX
                let localY = sin(angle) * radiusY

                // Rotación del plano orbital
                let rotX = localX * cos(tilt) - localY * sin(tilt)
                let rotY = localX * sin(tilt) + localY * cos(tilt)

                let depthScale = 0.65 + (z + 1) * 0.32
                let dotSize = CGFloat((2.2 + (seed.truncatingRemainder(dividingBy: 3)) * 1.1) * depthScale * (1 + level * 0.35))
                let alpha = (0.28 + (z + 1) * 0.32) * (0.8 + level * 0.2)

                let point = CGPoint(x: center.x + CGFloat(rotX), y: center.y + CGFloat(rotY))
                let rect = CGRect(x: point.x - dotSize / 2, y: point.y - dotSize / 2, width: dotSize, height: dotSize)
                let particleColor: Color = (i % 3 == 0) ? LiveTheme.cyan : (i % 3 == 1 ? .white : LiveTheme.lavender)

                context.drawLayer { layer in
                    layer.blendMode = .plusLighter
                    layer.addFilter(.blur(radius: 1.5))
                    layer.fill(Path(ellipseIn: rect.insetBy(dx: -1.5, dy: -1.5)), with: .color(particleColor.opacity(alpha * 0.55)))
                }
                context.fill(Path(ellipseIn: rect), with: .color(particleColor.opacity(alpha)))
            }
        }
        .frame(width: canvasSize, height: canvasSize)
    }
}
