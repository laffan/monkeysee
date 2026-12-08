import SwiftUI
import UIKit

/// A strip of frames from the take with two yellow handles, like AVKit's
/// trim bar on the Mac. Dragging a handle moves the start or end of the
/// clip and shows that frame in the player.
struct TrimBar: View {
    let duration: Double
    @Binding var start: Double
    @Binding var end: Double
    let thumbnails: [UIImage]
    /// The shortest clip the handles allow, in seconds.
    var minimumLength: Double = 0.5
    var onScrub: (Double) -> Void

    private var handleWidth: CGFloat { 18 }
    private var height: CGFloat { 56 }

    var body: some View {
        GeometryReader { geo in
            let track = max(1, geo.size.width - handleWidth * 2)
            let x0 = x(for: start, track: track)
            let x1 = x(for: end, track: track)

            ZStack(alignment: .topLeading) {
                filmstrip(width: track)
                    .offset(x: handleWidth)

                // Dim what's cut off.
                Rectangle()
                    .fill(Color.black.opacity(0.55))
                    .frame(width: x0, height: height)
                    .offset(x: handleWidth)
                Rectangle()
                    .fill(Color.black.opacity(0.55))
                    .frame(width: max(0, track - x1), height: height)
                    .offset(x: handleWidth + x1)

                // The kept range, framed in yellow.
                RoundedRectangle(cornerRadius: 6)
                    .strokeBorder(Color.yellow, lineWidth: 3)
                    .frame(width: x1 - x0 + handleWidth * 2, height: height)
                    .offset(x: x0)

                handle(systemImage: "chevron.compact.left")
                    .offset(x: x0)
                    .gesture(drag { location in
                        // The handle's inner edge marks the start.
                        let t = time(for: location - handleWidth / 2, track: track)
                        start = min(max(0, t), max(0, end - minimumLength))
                        onScrub(start)
                    })
                handle(systemImage: "chevron.compact.right")
                    .offset(x: handleWidth + x1)
                    .gesture(drag { location in
                        let t = time(for: location - handleWidth * 1.5, track: track)
                        end = max(min(duration, t), min(duration, start + minimumLength))
                        onScrub(end)
                    })
            }
            .coordinateSpace(name: "trim")
        }
        .frame(height: height)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Trim")
        .accessibilityValue(String(format: "%.1f to %.1f seconds", start, end))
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
    }

    private func handle(systemImage: String) -> some View {
        Rectangle()
            .fill(Color.yellow)
            .frame(width: handleWidth, height: height)
            .overlay(Image(systemName: systemImage).font(.headline).foregroundStyle(.black))
            .contentShape(Rectangle().inset(by: -10))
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
