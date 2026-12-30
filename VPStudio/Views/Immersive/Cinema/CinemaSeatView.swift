#if os(visionOS)
import SwiftUI
import UIKit

extension EnvironmentValues {
    @Entry var cinemaSeatPreview = CinemaSeatPreview()
}

/// The stills contain only the room. The outline is projected into them
/// from the same physical wall as the player, never from a saved ratio.
struct CinemaSeatPreview {
    let bundle: Bundle
    let picture: CGSize
    let hasMovie: Bool

    init(videoSize: CGSize = .zero, bundle: Bundle = .main) {
        self.bundle = bundle
        let movie = AsterSeat.moviePicture(video: videoSize)
        picture = movie ?? AsterSeat.opening
        hasMovie = movie != nil
    }

    var explanation: String {
        hasMovie ? "The outline shows this movie from each seat."
            : "The outline shows the full screen area. Each movie keeps its own shape."
    }

    func image(for seat: AsterSeat) -> UIImage? {
        UIImage(named: "AsterSeat\(seat.row).jpg", in: bundle, compatibleWith: nil)
    }

    func angleDescription(from seat: AsterSeat) -> String {
        let center = AsterSeat.screenCenter - seat.eye
        let width = 2 * atan2(picture.width / 2, CGFloat(hypot(center.y, center.z)))
        let degrees = Int((width * 180 / .pi).rounded())
        return hasMovie ? "Movie spans \(degrees) degrees horizontally"
            : "Screen spans up to \(degrees) degrees horizontally"
    }

    /// Match preview.py --seat-views: 110° lens, aimed halfway between the
    /// top and bottom of the opening. The sensor, not the movie, is 16:9.
    func corners(from seat: AsterSeat) -> [CGPoint] {
        let center = CGFloat(AsterSeat.screenCenter.y - seat.eye.y)
        let depth = CGFloat(seat.distance)
        let halfHeight = AsterSeat.maximumHeight / 2
        let pitch = (atan2(center + halfHeight, depth) + atan2(center - halfHeight, depth)) / 2
        let (s, c) = (sin(pitch), cos(pitch))
        let focal = 0.5 / tan(CGFloat.pi * 55 / 180)
        func edge(_ y: CGFloat) -> (x: CGFloat, y: CGFloat) {
            let scale = focal / (depth * c + y * s)
            return (picture.width / 2 * scale, 0.5 - (y * c - depth * s) * scale * 16 / 9)
        }
        let top = edge(center + picture.height / 2)
        let bottom = edge(center - picture.height / 2)
        return [CGPoint(x: 0.5 - top.x, y: top.y), CGPoint(x: 0.5 + top.x, y: top.y),
                CGPoint(x: 0.5 + bottom.x, y: bottom.y), CGPoint(x: 0.5 - bottom.x, y: bottom.y)]
    }
}

struct CinemaSeatView: View {
    let seat: AsterSeat
    @Environment(\.cinemaSeatPreview) private var preview

    var body: some View {
        if let still = preview.image(for: seat) {
            let outline = Aperture(points: preview.corners(from: seat))
            Image(uiImage: still)
                .resizable()
                .scaledToFit()
                .overlay {
                    outline.fill(LinearGradient(colors: [.white.opacity(0.22), .cyan.opacity(0.12)],
                                                startPoint: .top, endPoint: .bottom))
                    outline.stroke(.white.opacity(0.85), style: StrokeStyle(lineWidth: 1, lineJoin: .round))
                }
                .accessibilityHidden(true)
        }
    }

    private struct Aperture: Shape {
        let points: [CGPoint]

        func path(in rect: CGRect) -> Path {
            var path = Path()
            path.addLines(points.map {
                CGPoint(x: rect.minX + $0.x * rect.width, y: rect.minY + $0.y * rect.height)
            })
            path.closeSubpath()
            return path
        }
    }
}

/// Keep the picker's short-lived row ID, not the seat's persistent ID,
/// for the action. Old rows can't move the viewer after a room change.
struct CinemaRoomSeatGrid: View {
    let rows: [ImmersiveTrackPicker.Row]
    let wide: Bool
    let onSelect: (UUID) -> Void
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.cinemaSeatPreview) private var preview

    var body: some View {
        let count = wide ? (typeSize.isAccessibilitySize ? 2 : 4)
            : (typeSize.isAccessibilitySize ? 1 : 2)
        VStack(alignment: .leading, spacing: 8) {
            Text(preview.explanation)
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 6), count: count), spacing: 6) {
                ForEach(rows) { row in
                    if let preset = row.cinemaSeat {
                        CinemaSeatCard(preset: preset, isSelected: row.isSelected, compact: !wide) { _ in
                            onSelect(row.id)
                        }
                    }
                }
            }
        }
    }
}
#endif
