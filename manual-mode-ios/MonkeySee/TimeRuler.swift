import SwiftUI

/// Seconds along the top of the timeline, lined up with the trim bar.
/// Dragging on it moves the playhead.
struct TimeRuler: View {
    let duration: Double
    var onScrub: (Double) -> Void

    /// The same inset as the trim bar's handles, so times line up.
    private var inset: CGFloat { 18 }

    var body: some View {
        GeometryReader { geo in
            let track = max(1, geo.size.width - inset * 2)
            let step = Self.step(for: duration, width: track)
            Canvas { context, size in
                guard duration > 0 else { return }
                let minor = step / (step >= 1 && step.truncatingRemainder(dividingBy: 5) == 0 ? 5 : 2)
                var t = 0.0
                var index = 0
                while t <= duration + 0.0001 {
                    let x = inset + CGFloat(t / duration) * track
                    let major = abs((t / step).rounded() * step - t) < 0.0001
                    var tick = Path()
                    tick.move(to: CGPoint(x: x, y: size.height - (major ? 7 : 3)))
                    tick.addLine(to: CGPoint(x: x, y: size.height))
                    context.stroke(tick, with: .color(.secondary.opacity(major ? 0.8 : 0.4)), lineWidth: 1)
                    if major, x + 34 < size.width {
                        let label = Text(Self.label(t, step: step))
                            .font(.caption2.monospacedDigit())
                            .foregroundColor(.secondary)
                        context.draw(label, at: CGPoint(x: x + 3, y: 0), anchor: .topLeading)
                    }
                    index += 1
                    t = Double(index) * minor
                }
            }
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0).onChanged { value in
                let t = Double((value.location.x - inset) / track) * duration
                onScrub(t.clamped(0, duration))
            })
        }
        .frame(height: 20)
        .accessibilityHidden(true)
    }

    /// A tidy spacing between labelled ticks, at least 60 points apart.
    static func step(for duration: Double, width: CGFloat) -> Double {
        let steps = [0.1, 0.2, 0.5, 1, 2, 5, 10, 15, 30, 60, 120, 300, 600]
        guard duration > 0 else { return 1 }
        for step in steps where width / CGFloat(duration / step) >= 60 {
            return step
        }
        return steps.last!
    }

    static func label(_ t: Double, step: Double) -> String {
        let whole = Int(t + 0.0001)
        if step < 1 {
            let tenths = Int(((t - Double(whole)) * 10).rounded()) % 10
            return String(format: "%d:%02d.%d", whole / 60, whole % 60, tenths)
        }
        return String(format: "%d:%02d", whole / 60, whole % 60)
    }
}
