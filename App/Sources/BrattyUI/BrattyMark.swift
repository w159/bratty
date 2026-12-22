import BrattyTokens
import SwiftUI

// The mark (a face of terminal parts), drawn from the paths of the brand master on its 624 x 680
// box. Static by default. `animated` plays one blink and one tongue pop, then nothing runs.

/// The one-shot animation: a task that ends by itself. No timer, no display link.
@MainActor @Observable
final class MarkPlayer {
    private(set) var eyeOpen = true
    /// Tongue offset in artboard units: 0 at rest, negative is tucked in.
    private(set) var tongue: CGFloat = 0
    private(set) var running = false
    @ObservationIgnored private var task: Task<Void, Never>?

    var atRest: Bool { eyeOpen && tongue == 0 }

    func play(reduceMotion: Bool, lowPower: Bool) {
        stop()
        guard !reduceMotion, !lowPower else { return }
        running = true
        task = Task { [weak self] in
            func pause(_ ms: Int) async -> Bool { (try? await Task.sleep(for: .milliseconds(ms))) != nil }
            self?.tongue = -150
            guard await pause(350) else { return }
            self?.eyeOpen = false
            guard await pause(130) else { return }
            self?.eyeOpen = true
            guard await pause(220) else { return }
            withAnimation(.easeOut(duration: 0.18)) { self?.tongue = 12 }
            guard await pause(180) else { return }
            withAnimation(.easeInOut(duration: 0.12)) { self?.tongue = 0 }
            guard await pause(130) else { return }
            self?.running = false
        }
    }

    func stop() {
        task?.cancel()
        task = nil
        eyeOpen = true
        tongue = 0
        running = false
    }
}

struct BrattyMark: View {
    var animated = false
    @State private var player = MarkPlayer()
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    static let aspect: CGFloat = 624.0 / 680.0

    var body: some View {
        if animated {
            drawing
                .contentShape(Rectangle())
                .onTapGesture { play() }
                .onAppear { play() }
                .onDisappear { player.stop() }
        } else {
            drawing
        }
    }

    private func play() {
        player.play(reduceMotion: reduceMotion, lowPower: ProcessInfo.processInfo.isLowPowerModeEnabled)
    }

    private var drawing: some View {
        GeometryReader { geo in
            let s = geo.size.width / 624
            let line = BrattyTokens.Brand.line.color
            ZStack {
                ZStack {
                    MarkShape.tongue.fill(BrattyTokens.Brand.raspberry.color)
                    MarkShape.fold.stroke(BrattyTokens.Brand.fold.color, style: StrokeStyle(lineWidth: 16 * s, lineCap: .round))
                }
                .offset(y: player.tongue * s)
                .clipShape(MarkShape.mouth)
                MarkShape.prompt.stroke(line, style: StrokeStyle(lineWidth: 76 * s, lineCap: .round, lineJoin: .round))
                MarkShape.eye.fill(line).opacity(player.eyeOpen ? 1 : 0)
                MarkShape.smirk.stroke(line, style: StrokeStyle(lineWidth: 64 * s, lineCap: .round))
            }
        }
        .aspectRatio(Self.aspect, contentMode: .fit)
        .accessibilityElement()
        .accessibilityLabel("Bratty")
        .accessibilityAddTraits(.isImage)
    }
}

/// One part of the mark, in artboard coordinates (origin 200, 200).
private struct MarkShape: Shape {
    let draw: @Sendable (inout Path) -> Void

    func path(in rect: CGRect) -> Path {
        var p = Path()
        draw(&p)
        let s = rect.width / 624
        return p.applying(CGAffineTransform(a: s, b: 0, c: 0, d: s, tx: rect.minX - 200 * s, ty: rect.minY - 200 * s))
    }

    static let prompt = MarkShape { p in
        p.move(to: CGPoint(x: 308, y: 312))
        p.addLine(to: CGPoint(x: 436, y: 412))
        p.addLine(to: CGPoint(x: 308, y: 512))
    }
    static let eye = MarkShape { p in
        p.addRoundedRect(in: CGRect(x: 606, y: 292, width: 104, height: 240), cornerSize: CGSize(width: 26, height: 26),
                         style: .circular)
    }
    static let smirk = MarkShape { p in
        p.move(to: CGPoint(x: 308, y: 652))
        p.addQuadCurve(to: CGPoint(x: 716, y: 628), control: CGPoint(x: 512, y: 772))
    }
    static let tongue = MarkShape { p in
        p.move(to: CGPoint(x: 520, y: 640))
        p.addLine(to: CGPoint(x: 664, y: 640))
        p.addLine(to: CGPoint(x: 664, y: 764))
        p.addArc(center: CGPoint(x: 592, y: 764), radius: 72, startAngle: .degrees(0), endAngle: .degrees(180), clockwise: false)
        p.closeSubpath()
    }
    static let fold = MarkShape { p in
        p.move(to: CGPoint(x: 592, y: 700))
        p.addLine(to: CGPoint(x: 592, y: 768))
    }
    /// The tongue shows only below the smirk.
    static let mouth = MarkShape { p in
        p.move(to: CGPoint(x: 300, y: 652))
        p.addQuadCurve(to: CGPoint(x: 724, y: 628), control: CGPoint(x: 512, y: 772))
        p.addLine(to: CGPoint(x: 724, y: 900))
        p.addLine(to: CGPoint(x: 300, y: 900))
        p.closeSubpath()
    }
}
