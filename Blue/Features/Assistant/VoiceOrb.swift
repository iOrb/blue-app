import SwiftUI

struct VoiceOrb: View {
    let phase: LiveVoiceService.Phase
    let level: Double
    let muted: Bool
    @Environment(Localizer.self) private var l
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.scenePhase) private var scenePhase
    @ScaledMetric(relativeTo: .body) private var diameter: CGFloat = 180

    @State private var origin = Date()

    private var status: String {
        switch phase {
        case .idle, .failed: "voice.start"
        case .connecting: "voice.connecting"
        case .listening: "voice.listening"
        case .speaking: "voice.speaking"
        case .working: "character.working"
        case .muted: "voice.muted"
        }
    }

    var body: some View {
        let quiet = (muted && phase != .speaking) || phase == .failed || phase == .idle
        let paused = reduceMotion || quiet || scenePhase != .active
        TimelineView(.animation(minimumInterval: 1 / 24, paused: paused)) { timeline in
            let time = paused ? 0 : timeline.date.timeIntervalSince(origin)
            let energy = paused ? 0 : min(1, max(0, level))
            Canvas { context, size in
                let side = min(size.width, size.height)
                context.translateBy(x: (size.width - side) / 2, y: (size.height - side) / 2)
                context.scaleBy(x: side / 200, y: side / 200)
                let bounds = CGRect(x: 6, y: 6, width: 188, height: 188)
                let sphere = Path(ellipseIn: bounds)
                context.clip(to: sphere)
                context.fill(
                    sphere,
                    with: .radialGradient(
                        Gradient(colors: [
                            Color(red: 0.24, green: 0.59, blue: 0.99), Color(red: 0.12, green: 0.26, blue: 0.68),
                            Color(red: 0.055, green: 0.075, blue: 0.23),
                        ]),
                        center: CGPoint(x: 74, y: 53), startRadius: 2, endRadius: 152))
                let t = time * 0.72
                let amplitude = (phase == .working ? 15 : 9) + 18 * energy
                func light(_ color: Color, x: Double, y: Double, radius: CGFloat) {
                    context.fill(
                        sphere,
                        with: .radialGradient(
                            Gradient(colors: [color, color.opacity(0)]), center: CGPoint(x: x, y: y),
                            startRadius: 0, endRadius: radius))
                }
                light(.indigo.opacity(0.96), x: 145 + 17 * cos(t), y: 83, radius: 110)
                light(.cyan.opacity(0.88), x: 48 + 24 * sin(t), y: 113, radius: 84)
                for layer in 0..<3 {
                    let phaseOffset = Double(layer) * 1.7
                    let wave = sin(t + phaseOffset) * amplitude
                    let sway = cos(t * 0.72 + phaseOffset) * amplitude
                    var ribbon = Path()
                    // Each fold enters and leaves the lens at a different angle.
                    switch layer {
                    case 0:
                        ribbon.move(to: CGPoint(x: -10, y: 64))
                        ribbon.addCurve(
                            to: CGPoint(x: 199, y: 39 + sway), control1: CGPoint(x: 24, y: 184 + wave),
                            control2: CGPoint(x: 117, y: 21 - sway))
                        ribbon.addCurve(
                            to: CGPoint(x: -10, y: 64), control1: CGPoint(x: 105, y: -25 + wave),
                            control2: CGPoint(x: 80, y: 242 + sway))
                    case 1:
                        ribbon.move(to: CGPoint(x: -8, y: 137))
                        ribbon.addCurve(
                            to: CGPoint(x: 193, y: 5), control1: CGPoint(x: 129 + sway, y: 237),
                            control2: CGPoint(x: 94 + wave, y: 35))
                        ribbon.addCurve(
                            to: CGPoint(x: -8, y: 137), control1: CGPoint(x: 88 + wave, y: 19),
                            control2: CGPoint(x: 139, y: 196 + sway))
                    default:
                        ribbon.move(to: CGPoint(x: 42, y: 199))
                        ribbon.addCurve(
                            to: CGPoint(x: 203, y: 84), control1: CGPoint(x: 172, y: 160 - wave),
                            control2: CGPoint(x: 104, y: 78 + sway))
                        ribbon.addCurve(
                            to: CGPoint(x: 42, y: 199), control1: CGPoint(x: 136, y: 53 + sway),
                            control2: CGPoint(x: 190, y: 181 - wave))
                    }
                    ribbon.closeSubpath()
                    let color: Color = layer == 0 ? .cyan : layer == 1 ? (phase == .working ? .purple : .indigo) : .mint
                    context.fill(
                        ribbon,
                        with: .linearGradient(
                            Gradient(stops: [
                                .init(color: color.opacity(0.20), location: 0),
                                .init(color: color.opacity(0.72), location: 0.29),
                                .init(color: .white.opacity(0.85), location: 0.55),
                                .init(color: color.opacity(0.22), location: 0.84),
                                .init(color: color.opacity(0.03), location: 1),
                            ]),
                            startPoint: CGPoint(x: 20, y: 174), endPoint: CGPoint(x: 174, y: 26)))
                }
                // Reflections remain fixed to the lens as the silk moves beneath them.
                context.fill(
                    sphere,
                    with: .radialGradient(
                        Gradient(stops: [
                            .init(color: .clear, location: 0.62), .init(color: .indigo.opacity(0.22), location: 0.86),
                            .init(color: .cyan.opacity(0.46), location: 0.97),
                            .init(color: .white.opacity(0.63), location: 1),
                        ]),
                        center: CGPoint(x: 100, y: 100), startRadius: 0, endRadius: 94))
                light(.white.opacity(0.52), x: 62, y: 38, radius: 41)
                context.stroke(
                    sphere,
                    with: .linearGradient(
                        Gradient(colors: [.white.opacity(0.76), .cyan.opacity(0.2), .indigo.opacity(0.55)]),
                        startPoint: .zero, endPoint: CGPoint(x: 170, y: 185)), lineWidth: 2.2)
            }
            .frame(width: min(214, diameter), height: min(214, diameter))
            .saturation(quiet ? 0.18 : 1)
            .scaleEffect(1 + 0.035 * energy)
            .animation(reduceMotion ? nil : .easeOut(duration: 0.1), value: energy)
        }
        .frame(maxWidth: .infinity)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(l(status))
        .accessibilityIdentifier("liveVoiceOrb")
    }
}
