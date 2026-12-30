import Foundation

enum LibraryGridPolicy {
    static let cardMinWidth: CGFloat = 180
    static let gridSpacing: CGFloat = 16
    static let horizontalPadding: CGFloat = VPSpace.roomy
    static let topContentPadding: CGFloat = 8
    static let bottomContentPadding: CGFloat = 132

    static func cardMinWidth(posterSize: VPInterfacePosterSize, accessibilitySize: Bool) -> CGFloat {
        posterSize.width(accessibilitySize: accessibilitySize) + 10
    }

    static func gridSpacing(density: VPInterfaceDensity) -> CGFloat { density.spacing }

    static func columns(containerWidth: CGFloat) -> Int {
        guard containerWidth > 0 else { return 1 }
        let available = containerWidth - (2 * horizontalPadding) + gridSpacing
        let count = Int(available / (cardMinWidth + gridSpacing))
        return max(1, count)
    }
}
