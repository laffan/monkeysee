import SwiftUI
import UIKit

/// A strip of frames from the take with two yellow handles for the start
/// and end, like AVKit's trim bar on the Mac, and red parts for the cuts
/// left out of the middle. Tapping a red part picks it and shows white
/// handles on its edges. Dragging on the frames moves the white playhead.
struct TrimBar: View {
    /// The shortest cut, in seconds.
    static let minimumCut = 0.1

    let duration: Double
    @Binding var edit: ClipEdit
    @Binding var selectedCut: UUID?
    let thumbnails: [UIImage]
    /// Where the player is, in seconds.
    let playhead: Double
    /// The shortest clip the yellow handles allow, in seconds.
    var minimumLength: Double = 0.5
    var barHeight: CGFloat = 56
    var onScrub: (Double) -> Void

    private var handleWidth: CGFloat { 18 }
    private var cutHandleWidth: CGFloat { 14 }
    private var height: CGFloat { barHeight }

    var body: some View {
        GeometryReader { geo in
            let track = max(1, geo.size.width - handleWidth * 2)
            let x0 = x(for: edit.start, track: track)
            let x1 = x(for: edit.end, track: track)

            ZStack(alignment: .topLeading) {
                filmstrip(width: track)
                    .offset(x: handleWidth)
                    .gesture(DragGesture(minimumDistance: 0, coordinateSpace: .named("trim"))
                        .onChanged { value in
                            let t = time(for: value.location.x - handleWidth, track: track)
                            onScrub(min(max(0, t), duration))
                        }
                        .onEnded { _ in selectedCut = nil })

                // Dim what's trimmed off.
                Group {
                    Rectangle()
                        .fill(Color.black.opacity(0.55))
                        .frame(width: x0, height: height)
                        .offset(x: handleWidth)
                    Rectangle()
                        .fill(Color.black.opacity(0.55))
                        .frame(width: max(0, track - x1), height: height)
                        .offset(x: handleWidth + x1)
                }
                .allowsHitTesting(false)

                // The cuts, in red.
                ForEach(edit.cuts) { cut in
                    let a = x(for: cut.start, track: track)
                    let b = x(for: cut.end, track: track)
                    let selected = cut.id == selectedCut
                    Rectangle()
                        .fill(Color.red.opacity(selected ? 0.6 : 0.45))
                        .overlay(Rectangle().strokeBorder(Color.red, lineWidth: 2))
                        .overlay(Image(systemName: "scissors").font(.caption).foregroundStyle(.white))
                        .frame(width: max(4, b - a), height: height)
                        .offset(x: handleWidth + a)
                        .onTapGesture { selectedCut = cut.id }
                        .accessibilityElement()
                        .accessibilityLabel("Cut")
                        .accessibilityValue(String(format: "%.1f to %.1f seconds", cut.start, cut.end))
                        .accessibilityAddTraits(.isButton)
                }

                // The kept range, framed in yellow.
                RoundedRectangle(cornerRadius: 6)
                    .strokeBorder(Color.yellow, lineWidth: 3)
                    .frame(width: x1 - x0 + handleWidth * 2, height: height)
                    .offset(x: x0)
                    .allowsHitTesting(false)

                // The playhead.
                Rectangle()
                    .fill(Color.white)
                    .shadow(color: .black.opacity(0.6), radius: 1)
                    .frame(width: 2, height: height + 8)
                    .offset(x: handleWidth + x(for: min(max(0, playhead), duration), track: track) - 1, y: -4)
                    .allowsHitTesting(false)

                if let cut = edit.cuts.first(where: { $0.id == selectedCut }) {
                    let a = x(for: cut.start, track: track)
                    let b = x(for: cut.end, track: track)
                    cutHandle(systemImage: "chevron.compact.left")
                        .offset(x: handleWidth + a - cutHandleWidth)
                        .gesture(drag { location in
                            // The handle's inner edge marks the start of the cut.
                            let t = time(for: location - handleWidth + cutHandleWidth / 2, track: track)
                            moveCut(cut.id, start: t)
                        })
                    cutHandle(systemImage: "chevron.compact.right")
                        .offset(x: handleWidth + b)
                        .gesture(drag { location in
                            let t = time(for: location - handleWidth - cutHandleWidth / 2, track: track)
                            moveCut(cut.id, end: t)
                        })
                }

                handle(systemImage: "chevron.compact.left")
                    .offset(x: x0)
                    .gesture(drag { location in
                        // The handle's inner edge marks the start.
                        let t = time(for: location - handleWidth / 2, track: track)
                        edit.start = min(max(0, t), max(0, edit.end - minimumLength))
                        onScrub(edit.start)
                    })
                handle(systemImage: "chevron.compact.right")
                    .offset(x: handleWidth + x1)
                    .gesture(drag { location in
                        let t = time(for: location - handleWidth * 1.5, track: track)
                        edit.end = max(min(duration, t), min(duration, edit.start + minimumLength))
                        onScrub(edit.end)
                    })
            }
            .coordinateSpace(name: "trim")
        }
        .frame(height: height)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Trim")
        .accessibilityValue(String(format: "%.1f to %.1f seconds", edit.start, edit.end))
    }

    /// Moves one edge of a cut, keeping it inside the trim and at least
    /// `minimumCut` long, and shows that frame.
    private func moveCut(_ id: UUID, start: Double? = nil, end: Double? = nil) {
        guard let i = edit.cuts.firstIndex(where: { $0.id == id }) else { return }
        var cut = edit.cuts[i]
        if let start {
            cut.start = min(max(edit.start, start), cut.end - Self.minimumCut)
            onScrub(cut.start)
        }
        if let end {
            cut.end = max(min(edit.end, end), cut.start + Self.minimumCut)
            onScrub(cut.end)
        }
        edit.cuts[i] = cut
    }

    private func filmstrip(width: CGFloat) -> some View {
        let count = max(thumbnails.count, 1)
        return HStack(spacing: 0) {
            ForEach(thumbnails.indices, id: \.self) { i in
                Image(uiImage: thumbnails[i])
                    .resizable()
                    .scaledToFill()
                    .frame(width: width / CGFloat(count), height: height)
                    .clipped()
            }
        }
        .frame(width: width, height: height, alignment: .leading)
        .background(Color.secondary.opacity(0.25))
        .clipShape(RoundedRectangle(cornerRadius: 4))
        .contentShape(Rectangle())
    }

    private func handle(systemImage: String) -> some View {
        Rectangle()
            .fill(Color.yellow)
            .frame(width: handleWidth, height: height)
            .overlay(Image(systemName: systemImage).font(.headline).foregroundStyle(.black))
            .contentShape(Rectangle().inset(by: -10))
            .hoverEffect(.highlight)
    }

    private func cutHandle(systemImage: String) -> some View {
        Rectangle()
            .fill(Color.white)
            .frame(width: cutHandleWidth, height: height)
            .overlay(Image(systemName: systemImage).font(.subheadline).foregroundStyle(.red))
            .contentShape(Rectangle().inset(by: -8))
            .hoverEffect(.highlight)
    }

    private func drag(onChange: @escaping (CGFloat) -> Void) -> some Gesture {
        DragGesture(minimumDistance: 0, coordinateSpace: .named("trim"))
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
