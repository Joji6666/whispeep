import SwiftUI

// MARK: - Backdrop

/// Full-screen pastel wash. Static on purpose — only the orb moves, so the
/// recorder doesn't burn battery animating the whole screen.
struct AuraBackdrop: View {
    var body: some View {
        MeshGradient(
            width: 3,
            height: 3,
            points: [
                SIMD2<Float>(0, 0), SIMD2<Float>(0.5, 0), SIMD2<Float>(1, 0),
                SIMD2<Float>(0, 0.5), SIMD2<Float>(0.5, 0.52), SIMD2<Float>(1, 0.5),
                SIMD2<Float>(0, 1), SIMD2<Float>(0.5, 1), SIMD2<Float>(1, 1),
            ],
            colors: [
                Aura.lavender, Aura.rose, Aura.sky,
                Aura.rose, Aura.cream, Aura.lavender,
                Aura.sky, Aura.lavender, Aura.rose,
            ]
        )
        .saturation(0.88)
        .overlay(Aura.veil.opacity(0.46))
        .ignoresSafeArea()
    }
}

// MARK: - Listening orb

/// The bloom behind the chick. Everything here is driven by the microphone
/// level: the bloom grows and brightens, and the ripples speed up as the room
/// gets louder.
struct ListeningOrb: View {
    var level: Double
    var isActive: Bool

    private var amount: Double { min(max(level, 0), 1) }

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 30.0, paused: !isActive)) { timeline in
            let t = isActive ? timeline.date.timeIntervalSinceReferenceDate : 0
            ZStack {
                bloom(t: t)
                core
                ripples(t: t)
            }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    // MARK: Bloom

    private func bloom(t: Double) -> some View {
        let wobble = 0.10 + 0.07 * amount
        let points = Self.points(t: t, wobble: wobble)
        let colors: [Color] = [
            Aura.lavenderDeep.opacity(0.80), Aura.roseDeep.opacity(0.55), Aura.skyDeep.opacity(0.70),
            Aura.skyDeep.opacity(0.62), Color.white.opacity(0.55), Aura.lavenderDeep.opacity(0.70),
            Aura.roseDeep.opacity(0.62), Aura.lavenderDeep.opacity(0.75), Aura.skyDeep.opacity(0.55),
        ]
        return MeshGradient(width: 3, height: 3, points: points, colors: colors)
            .saturation(1.7)
            .brightness(0.03)
            .clipShape(Circle())
            .blur(radius: 32)
            .mask(
                RadialGradient(
                    colors: [.black, .black.opacity(0.72), .clear],
                    center: .center,
                    startRadius: 30,
                    endRadius: 156
                )
            )
            .scaleEffect(0.86 + 0.26 * amount)
            .opacity(isActive ? 0.78 + 0.22 * amount : 0.34)
    }

    /// Bright centre that swells with the voice — the clearest "it hears you" cue.
    private var core: some View {
        Circle()
            .fill(
                RadialGradient(
                    colors: [Color.white.opacity(0.90), Color.white.opacity(0.0)],
                    center: .center,
                    startRadius: 2,
                    endRadius: 96
                )
            )
            .frame(width: 196, height: 196)
            .blur(radius: 16)
            .scaleEffect(0.88 + 0.38 * amount)
            .opacity(isActive ? 0.52 + 0.36 * amount : 0.22)
    }

    // MARK: Ripples

    private func ripples(t: Double) -> some View {
        // Louder room → faster, stronger rings.
        let speed = 2.6 / (1 + amount * 1.6)
        let strength = 0.10 + 0.34 * amount

        return Canvas { context, size in
            guard isActive else { return }
            let center = CGPoint(x: size.width / 2, y: size.height / 2)
            let base = min(size.width, size.height) * 0.5
            for index in 0..<3 {
                let phase = (t / speed + Double(index) / 3.0)
                    .truncatingRemainder(dividingBy: 1)
                let radius = base * (0.34 + 0.64 * phase)
                let alpha = (1 - phase) * strength
                let rect = CGRect(
                    x: center.x - radius,
                    y: center.y - radius,
                    width: radius * 2,
                    height: radius * 2
                )
                context.stroke(
                    Path(ellipseIn: rect),
                    with: .color(Color.white.opacity(alpha)),
                    lineWidth: 1.6
                )
            }
        }
        .blendMode(.plusLighter)
    }

    /// Corner points stay pinned; the edge midpoints drift so the bloom breathes.
    private static func points(t: Double, wobble: Double) -> [SIMD2<Float>] {
        var points: [SIMD2<Float>] = []
        for row in 0..<3 {
            for column in 0..<3 {
                let dx = column == 1 ? sin(t * 0.55 + Double(row) * 1.7) * wobble : 0
                let dy = row == 1 ? cos(t * 0.43 + Double(column) * 1.3) * wobble : 0
                let x = Float(Double(column) / 2.0 + dx)
                let y = Float(Double(row) / 2.0 + dy)
                points.append(SIMD2<Float>(min(max(x, -0.2), 1.2), min(max(y, -0.2), 1.2)))
            }
        }
        return points
    }
}

// MARK: - Shapes

/// Flat chick silhouette: a dome that ends in a torn, zig-zag edge.
struct ChickBodyShape: Shape {
    func path(in rect: CGRect) -> Path {
        func p(_ x: CGFloat, _ y: CGFloat) -> CGPoint {
            CGPoint(x: rect.minX + x * rect.width, y: rect.minY + y * rect.height)
        }

        var path = Path()
        path.move(to: p(0.03, 0.70))
        path.addCurve(to: p(0.50, 0.02), control1: p(0.03, 0.22), control2: p(0.22, 0.02))
        path.addCurve(to: p(0.97, 0.70), control1: p(0.78, 0.02), control2: p(0.97, 0.22))
        // Torn bottom edge, right to left.
        path.addLine(to: p(0.88, 0.84))
        path.addLine(to: p(0.80, 0.66))
        path.addLine(to: p(0.67, 0.92))
        path.addLine(to: p(0.56, 0.67))
        path.addLine(to: p(0.44, 0.96))
        path.addLine(to: p(0.33, 0.67))
        path.addLine(to: p(0.21, 0.91))
        path.addLine(to: p(0.12, 0.66))
        path.closeSubpath()
        return path
    }
}

/// Rounded triangle pointing down.
struct ChickBeakShape: Shape {
    func path(in rect: CGRect) -> Path {
        let w = rect.width
        let h = rect.height
        var path = Path()
        path.move(to: CGPoint(x: rect.minX + w * 0.10, y: rect.minY + h * 0.26))
        path.addQuadCurve(
            to: CGPoint(x: rect.maxX - w * 0.10, y: rect.minY + h * 0.26),
            control: CGPoint(x: rect.midX, y: rect.minY - h * 0.12)
        )
        path.addQuadCurve(
            to: CGPoint(x: rect.midX, y: rect.maxY),
            control: CGPoint(x: rect.maxX + w * 0.02, y: rect.maxY - h * 0.12)
        )
        path.addQuadCurve(
            to: CGPoint(x: rect.minX + w * 0.10, y: rect.minY + h * 0.26),
            control: CGPoint(x: rect.minX - w * 0.02, y: rect.maxY - h * 0.12)
        )
        path.closeSubpath()
        return path
    }
}

// MARK: - Chick

/// Flat, chubby chick wearing a headset. Shape-first drawing: solid fills, no
/// gradients, no shadows — the silhouette and the eyes do all the work.
struct ChickListener: View {
    var size: CGFloat = 200
    var level: Double = 0
    var isListening: Bool = true
    var isPaused: Bool = false

    @State private var breath: Double = 0
    @State private var blink: CGFloat = 1
    @State private var sway: Double = 0

    private var amount: CGFloat { CGFloat(min(max(level, 0), 1)) }

    var body: some View {
        ZStack {
            bodyShape
            face
            headset
            tuft
        }
        .frame(width: size, height: size)
        .scaleEffect(1 + breath * 0.012 + Double(amount) * 0.010)
        .rotationEffect(.degrees(sway))
        .onAppear(perform: startIdleMotion)
        .task { await blinkLoop() }
        .accessibilityLabel(isListening ? "듣고 있는 병아리" : "병아리")
    }

    // MARK: Body

    private var bodyShape: some View {
        let w = size * 0.82
        let h = size * 0.76
        let shade = LinearGradient(
            colors: [.clear, .clear, Ink.chickShade.opacity(0.55)],
            startPoint: .top,
            endPoint: .bottom
        )

        return ChickBodyShape()
            .fill(Ink.chick)
            .frame(width: w, height: h)
            .overlay(
                ChickBodyShape()
                    .fill(shade)
                    .frame(width: w, height: h)
            )
            .offset(y: size * 0.02)
    }

    private var tuft: some View {
        ZStack {
            Ellipse()
                .fill(Ink.chick)
                .frame(width: size * 0.050, height: size * 0.120)
                .rotationEffect(.degrees(-26))
                .offset(x: -size * 0.030, y: -size * 0.402)

            Ellipse()
                .fill(Ink.chick)
                .frame(width: size * 0.044, height: size * 0.102)
                .rotationEffect(.degrees(24))
                .offset(x: size * 0.032, y: -size * 0.408)
        }
    }

    // MARK: Face

    private var face: some View {
        ZStack {
            eyes
            beak
        }
    }

    private var eyes: some View {
        HStack(spacing: size * 0.215) {
            eye
            eye
        }
        .offset(y: -size * 0.045)
    }

    private var eye: some View {
        Circle()
            .fill(Ink.chickEye)
            .frame(width: size * 0.083, height: size * 0.083)
            .scaleEffect(x: 1, y: blink, anchor: .center)
    }

    private var beak: some View {
        ChickBeakShape()
            .fill(Ink.chickBeak)
            .frame(width: size * 0.150, height: size * 0.128)
            .scaleEffect(x: 1, y: 1 + amount * 0.22, anchor: .top)
            .offset(y: size * 0.052)
    }

    // MARK: Headset

    private var headset: some View {
        ZStack {
            band
            cup(side: -1)
            cup(side: 1)
        }
    }

    private var band: some View {
        let stroke = StrokeStyle(lineWidth: size * 0.052, lineCap: .round)
        let center = CGPoint(x: size * 0.5, y: size * 0.5 + size * 0.02)

        return Path { path in
            path.addArc(
                center: center,
                radius: size * 0.372,
                startAngle: .degrees(200),
                endAngle: .degrees(340),
                clockwise: false
            )
        }
        .stroke(Ink.headset, style: stroke)
    }

    private func cup(side: CGFloat) -> some View {
        let w = size * 0.135
        let h = size * 0.195
        let radius = size * 0.062

        let shell = RoundedRectangle(cornerRadius: radius, style: .continuous)
            .fill(Ink.headset)
            .frame(width: w, height: h)

        let glow = RoundedRectangle(cornerRadius: radius * 0.62, style: .continuous)
            .fill(Ink.chickBeak)
            .frame(width: w * 0.42, height: h * 0.52)
            .opacity(isPaused ? 0.30 : 0.45 + Double(amount) * 0.55)

        return shell
            .overlay(glow)
            .offset(x: side * size * 0.378, y: size * 0.02)
    }

    // MARK: Motion

    private func startIdleMotion() {
        guard isListening else { return }
        withAnimation(.easeInOut(duration: 2.9).repeatForever(autoreverses: true)) {
            breath = 1
        }
        withAnimation(.easeInOut(duration: 4.6).repeatForever(autoreverses: true)) {
            sway = isPaused ? 0 : 1.2
        }
    }

    private func blinkLoop() async {
        while !Task.isCancelled {
            let pause = Double.random(in: 2.8...5.6)
            try? await Task.sleep(for: .seconds(pause))
            guard !Task.isCancelled else { return }
            withAnimation(.easeInOut(duration: 0.09)) { blink = 0.08 }
            try? await Task.sleep(for: .seconds(0.10))
            withAnimation(.easeInOut(duration: 0.14)) { blink = 1 }
        }
    }
}

// MARK: - Stage

/// Bloom + chick, sized as one unit so the layout stays stable across states.
struct ListeningStage: View {
    var level: Double
    var isListening: Bool
    var isPaused: Bool

    var body: some View {
        ZStack {
            ListeningOrb(level: level, isActive: isListening && !isPaused)
                .frame(width: 322, height: 322)

            ChickListener(
                size: 196,
                level: level,
                isListening: isListening,
                isPaused: isPaused
            )
        }
        .frame(width: 322, height: 322)
    }
}

#Preview("Listening") {
    ZStack {
        AuraBackdrop()
        ListeningStage(level: 0.55, isListening: true, isPaused: false)
    }
}
