import SwiftUI

/// The key captions as their own track under the trim bar, lined up with
/// it. Tap a caption to pick it; drag it to move it, and drag the white
/// handles of the picked one to change when it starts and ends.
struct CaptionTrack: View {
    /// The shortest caption, in seconds.
    static let minimumLength = 0.2

    let duration: Double
    @Binding var captions: [KeyCaption]
    @Binding var selected: UUID?
    var trackHeight: CGFloat = 34
    var onScrub: (Double) -> Void

    /// The caption being dragged, as it was when the drag began.
    @State private var dragBase: KeyCaption?

    /// The same inset as the trim bar's handles, so times line up.
    private var inset: CGFloat { 18 }
    private var handleWidth: CGFloat { 12 }
    private var height: CGFloat { trackHeight }

    var body: some View {
        GeometryReader { geo in
            let track = max(1, geo.size.width - inset * 2)

            ZStack(alignment: .topLeading) {
                RoundedRectangle(cornerRadius: 6)
                    .fill(Color.secondary.opacity(0.15))
                    .overlay(alignment: .leading) {
                        if captions.isEmpty {
                            Label("Keys", systemImage: "keyboard")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .padding(.leading, 8)
                        }
                    }
                    .frame(width: track, height: height)
                    .offset(x: inset)
                    .onTapGesture { selected = nil }

                ForEach(captions) { caption in
                    let a = x(for: caption.start, track: track)
                    let b = x(for: caption.end, track: track)
                    let isSelected = caption.id == selected
                    RoundedRectangle(cornerRadius: 6)
                        .fill(isSelected ? Color.accentColor : Color.indigo.opacity(0.8))
                        .overlay(alignment: .leading) {
                            Text(caption.label)
                                .font(.caption2.weight(.semibold))
                                .foregroundStyle(.white)
                                .lineLimit(1)
                                .padding(.horizontal, 5)
                        }
                        .clipShape(RoundedRectangle(cornerRadius: 6))
                        .frame(width: max(8, b - a), height: height)
                        .contentShape(RoundedRectangle(cornerRadius: 6))
                        .hoverEffect(.lift)
                        .offset(x: inset + a)
                        .onTapGesture {
                            selected = caption.id
                            onScrub(caption.start)
                        }
                        .gesture(move(caption, track: track))
                        .accessibilityElement()
                        .accessibilityLabel("Keys \(caption.label)")
                        .accessibilityValue(String(format: "%.1f to %.1f seconds", caption.start, caption.end))
                        .accessibilityAddTraits(.isButton)
                }

                if let caption = captions.first(where: { $0.id == selected }) {
                    let a = x(for: caption.start, track: track)
                    let b = x(for: caption.end, track: track)
                    edgeHandle(systemImage: "chevron.compact.left")
                        .offset(x: inset + a - handleWidth)
                        .gesture(drag { location in
                            let t = time(for: location - inset + handleWidth / 2, track: track)
                            update(caption.id) { c in
                                c.start = min(max(0, t), c.end - Self.minimumLength)
                                onScrub(c.start)
                            }
                        })
                    edgeHandle(systemImage: "chevron.compact.right")
                        .offset(x: inset + b)
                        .gesture(drag { location in
                            let t = time(for: location - inset - handleWidth / 2, track: track)
                            update(caption.id) { c in
                                c.end = max(min(duration, t), c.start + Self.minimumLength)
                                onScrub(c.end)
                            }
                        })
                }
            }
            .coordinateSpace(name: "keys")
        }
        .frame(height: height)
    }

    /// Moves a whole caption, keeping its length.
    private func move(_ caption: KeyCaption, track: CGFloat) -> some Gesture {
        DragGesture(minimumDistance: 6, coordinateSpace: .named("keys"))
            .onChanged { value in
                if dragBase?.id != caption.id {
                    dragBase = caption
                    selected = caption.id
                }
                guard let base = dragBase else { return }
                let length = base.end - base.start
                let shift = Double(value.translation.width / track) * duration
                let start = min(max(0, base.start + shift), max(0, duration - length))
                update(base.id) { c in
                    c.start = start
                    c.end = start + length
                }
                onScrub(start)
            }
            .onEnded { _ in dragBase = nil }
    }

    private func update(_ id: UUID, _ change: (inout KeyCaption) -> Void) {
        guard let i = captions.firstIndex(where: { $0.id == id }) else { return }
        var caption = captions[i]
        change(&caption)
        captions[i] = caption
    }

    private func edgeHandle(systemImage: String) -> some View {
        Rectangle()
            .fill(Color.white)
            .frame(width: handleWidth, height: height)
            .overlay(Image(systemName: systemImage).font(.subheadline).foregroundStyle(Color.accentColor))
            .shadow(color: .black.opacity(0.3), radius: 1)
            .contentShape(Rectangle().inset(by: -8))
            .hoverEffect(.highlight)
    }

    private func drag(onChange: @escaping (CGFloat) -> Void) -> some Gesture {
        DragGesture(minimumDistance: 0, coordinateSpace: .named("keys"))
            .onChanged { value in onChange(value.location.x) }
    }

    private func x(for time: Double, track: CGFloat) -> CGFloat {
        guard duration > 0 else { return 0 }
        return CGFloat(time / duration) * track
    }

    private func time(for x: CGFloat, track: CGFloat) -> Double {
        Double(x / track) * duration
    }
}
