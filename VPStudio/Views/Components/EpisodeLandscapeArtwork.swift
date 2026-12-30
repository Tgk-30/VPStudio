import SwiftUI

enum LandscapeArtworkComposition: Equatable {
    case cover, fitLandscape, fitPortrait

    static func layout(for pixels: CGSize?) -> Self {
        guard let pixels, pixels.width.isFinite, pixels.height.isFinite,
              pixels.width > 0, pixels.height > 0 else { return .cover }
        if pixels.width <= pixels.height { return .fitPortrait }
        let sourceAspect = pixels.width / pixels.height
        let slotAspect: CGFloat = 16 / 9
        // Allow small delivery differences, but don't cut off more than
        // eight percent of either axis just to fill a widescreen card.
        let retainedFraction = min(sourceAspect / slotAspect, slotAspect / sourceAspect)
        return retainedFraction >= 0.92 ? .cover : .fitLandscape
    }
}

struct EpisodeLandscapeArtworkSources: Equatable {
    let still: URL?
    let backdrop: URL?
    let poster: URL?

    init(episodeStillURL: URL?, seriesBackdropURL: URL?, seriesPosterURL: URL? = nil) {
        let still = MediaArtworkURLPolicy.url(for: episodeStillURL?.absoluteString, legacyTMDBSizePath: "w500")
        let backdrop = MediaArtworkURLPolicy.url(for: seriesBackdropURL?.absoluteString, legacyTMDBSizePath: "w500")
        let poster = MediaArtworkURLPolicy.url(for: seriesPosterURL?.absoluteString, legacyTMDBSizePath: "w342")
        self.still = still == backdrop ? nil : still
        self.backdrop = backdrop
        self.poster = poster == still || poster == backdrop ? nil : poster
    }
}

/// A failed still should not hide valid show artwork. Keep a warm fallback
/// available, but don't fetch it ahead of a preferred image. Fit artwork
/// that would be heavily cropped, even if the catalog names it a backdrop.
struct EpisodeLandscapeArtwork<Placeholder: View>: View {
    let sources: EpisodeLandscapeArtworkSources
    let requestsEnabled: Bool
    let readsSavedPublicArtworkOnly: Bool
    let transaction: Transaction
    let placeholder: () -> Placeholder

    private let maximumPixelSize = MediaCardPresentation.continueWatching.maximumPixelSize

    init(episodeStillURL: URL?, seriesBackdropURL: URL?, seriesPosterURL: URL? = nil,
         @ViewBuilder placeholder: @escaping () -> Placeholder) {
        self.init(sources: .init(episodeStillURL: episodeStillURL, seriesBackdropURL: seriesBackdropURL,
                                 seriesPosterURL: seriesPosterURL), placeholder: placeholder)
    }

    init(sources: EpisodeLandscapeArtworkSources, requestsEnabled: Bool = true,
         readsSavedPublicArtworkOnly: Bool = false, transaction: Transaction = Transaction(),
         @ViewBuilder placeholder: @escaping () -> Placeholder) {
        self.sources = sources
        self.requestsEnabled = requestsEnabled
        self.readsSavedPublicArtworkOnly = readsSavedPublicArtworkOnly
        self.transaction = transaction
        self.placeholder = placeholder
    }

    var body: some View {
        Color.clear
            .overlay {
                if let still = sources.still {
                    SecureAsyncArtworkImage(url: still, transaction: transaction, maximumPixelSize: maximumPixelSize,
                                            cachedAlternateSizes: ArtworkDecodeReuse.landscapeAlternates,
                                            requestsEnabled: requestsEnabled,
                                            readsSavedPublicArtworkOnly: readsSavedPublicArtworkOnly) { phase, pixelSize in
                        if let image = phase.image {
                            stillOrBackdrop(image, pixelSize: pixelSize)
                        } else {
                            backdropArtwork(sources, requestsEnabled: requestsEnabled && mayRequestAlternate(after: phase))
                        }
                    }
                } else {
                    backdropArtwork(sources, requestsEnabled: requestsEnabled)
                }
            }
            .clipped()
            .accessibilityHidden(true)
    }

    @ViewBuilder
    private func backdropArtwork(_ sources: EpisodeLandscapeArtworkSources, requestsEnabled: Bool) -> some View {
        if let url = sources.backdrop {
            SecureAsyncArtworkImage(url: url, transaction: transaction, maximumPixelSize: maximumPixelSize,
                                    cachedAlternateSizes: ArtworkDecodeReuse.landscapeAlternates,
                                    requestsEnabled: requestsEnabled,
                                    readsSavedPublicArtworkOnly: readsSavedPublicArtworkOnly) { phase, pixelSize in
                if case .success(let image) = phase {
                    stillOrBackdrop(image, pixelSize: pixelSize)
                } else {
                    posterArtwork(sources.poster, requestsEnabled: requestsEnabled && mayRequestAlternate(after: phase))
                }
            }
        } else {
            posterArtwork(sources.poster, requestsEnabled: requestsEnabled)
        }
    }

    @ViewBuilder
    private func posterArtwork(_ url: URL?, requestsEnabled: Bool) -> some View {
        if let url {
            SecureAsyncArtworkImage(url: url, transaction: transaction, maximumPixelSize: MediaCardPresentation.poster.maximumPixelSize,
                                    cachedAlternateSizes: ArtworkDecodeReuse.fittedPortraitAlternates,
                                    requestsEnabled: requestsEnabled,
                                    readsSavedPublicArtworkOnly: readsSavedPublicArtworkOnly) { phase in
                if let image = phase.image {
                    fittedArtwork(image)
                } else {
                    placeholder()
                }
            }
        } else {
            placeholder()
        }
    }

    @ViewBuilder
    private func stillOrBackdrop(_ image: Image, pixelSize: CGSize?) -> some View {
        if LandscapeArtworkComposition.layout(for: pixelSize) == .cover {
            image.resizable().scaledToFill()
        } else {
            fittedArtwork(image)
        }
    }

    private func fittedArtwork(_ image: Image) -> some View {
        image.resizable()
            .scaledToFit()
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(VPColor.abyss)
    }

    private func mayRequestAlternate(after phase: AsyncImagePhase) -> Bool {
        // Keep the decoded fallback mounted, but only start a cold request
        // once the preferred still is known to be unavailable.
        if case .empty = phase { return false }
        return true
    }
}
