import SwiftUI
import WebKit

/// The title page's Trailer action. It is shown only once TMDB has a YouTube
/// trailer for the title, as in YAWF Stream.
struct DetailTrailerButton: View {
    let trailer: TitleTrailer
    let title: String
    @State private var isPresented = false

    var body: some View {
        Button { isPresented = true } label: {
            Label("Trailer", systemImage: "play.rectangle")
        }
        .buttonStyle(VPButtonStyle(kind: .secondary))
        .accessibilityLabel("Watch trailer")
        .accessibilityHint("Opens the trailer for \(title).")
        .accessibilityIdentifier("detail.trailer")
        .sheet(isPresented: $isPresented) {
            DetailTrailerSheet(trailer: trailer, title: title)
        }
    }
}

/// YAWF Stream's trailer dialog: the title, a close button, and the trailer
/// in YouTube's privacy-enhanced embed. A privacy mode other than Standard
/// shows YAWF's notice instead of loading YouTube.
struct DetailTrailerSheet: View {
    let trailer: TitleTrailer
    let title: String
    var networkMode: NetworkMode = NetworkModeState.shared.mode
    /// Renders keep the web view out (it can't be captured offscreen).
    var showsPlayer = true
    @Environment(\.dismiss) private var dismiss
    @Environment(\.openURL) private var openURL

    var body: some View {
        VStack(alignment: .leading, spacing: VPSpace.normal) {
            HStack(alignment: .firstTextBaseline, spacing: VPSpace.normal) {
                Text(DetailTrailerSheet.heading(title: title))
                    .font(.title3.weight(.semibold))
                    .lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityAddTraits(.isHeader)
                Spacer(minLength: VPSpace.normal)
                Button { dismiss() } label: {
                    Image(systemName: "xmark")
                }
                .buttonStyle(VPButtonStyle(kind: .icon))
                .accessibilityLabel("Close trailer")
                .accessibilityIdentifier("detail.trailer.close")
            }
            if TitleTrailerLookup.isAllowed(in: networkMode) {
                Group {
                    if showsPlayer {
                        DetailTrailerPlayer(trailer: trailer, title: title)
                    } else {
                        Rectangle().fill(.black)
                    }
                }
                .aspectRatio(16 / 9, contentMode: .fit)
                .clipShape(RoundedRectangle(cornerRadius: VPRadius.control, style: .continuous))
                .accessibilityLabel("\(title) trailer")
                Button("Open in YouTube", systemImage: "arrow.up.forward.app") { openURL(trailer.watchURL) }
                    .buttonStyle(VPButtonStyle(kind: .secondary))
                    .accessibilityHint("Opens the trailer in the YouTube app, or in Safari.")
                    .accessibilityIdentifier("detail.trailer.openYouTube")
            } else {
                Text(TitleTrailerLookup.blockedMessage)
                    .font(.body)
                    .foregroundStyle(VPColor.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("detail.trailer.blocked")
            }
        }
        .padding(VPSpace.roomy)
        .frame(minWidth: 640, idealWidth: 960, maxWidth: 1200)
    }

    static func heading(title: String) -> String { "\(title) – Trailer" }
}

/// The embed, loaded inside a small page so YouTube receives a referrer (it
/// refuses embeds without one). Nothing persists between trailers.
struct DetailTrailerPlayer: View {
    let trailer: TitleTrailer
    let title: String
    @State private var page: WebPage = {
        var configuration = WebPage.Configuration()
        configuration.websiteDataStore = .nonPersistent()
        configuration.mediaPlaybackBehavior = .allowsInlinePlayback
        return WebPage(configuration: configuration, navigationDecider: DetailTrailerNavigationDecider())
    }()

    var body: some View {
        WebView(page)
            .task(id: trailer.youTubeKey) {
                do {
                    for try await _ in page.load(html: Self.html(for: trailer, title: title), baseURL: Self.baseURL) {}
                } catch {}
            }
            .onDisappear { page.stopLoading() }
    }

    static let baseURL = URL(string: "https://www.youtube-nocookie.com/")!

    static func html(for trailer: TitleTrailer, title: String) -> String {
        """
        <!doctype html><html><head><meta name="viewport" content="width=device-width,initial-scale=1">\
        <style>html,body{margin:0;height:100%;background:#000}iframe{border:0;width:100%;height:100%}</style>\
        </head><body><iframe src="\(trailer.embedURL.absoluteString)" title="\(escaped(title)) trailer" \
        allow="autoplay; encrypted-media; picture-in-picture; fullscreen" allowfullscreen \
        referrerpolicy="strict-origin-when-cross-origin"></iframe></body></html>
        """
    }

    static func escaped(_ text: String) -> String {
        text.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;").replacingOccurrences(of: "\"", with: "&quot;")
            .replacingOccurrences(of: "'", with: "&#39;")
    }
}

/// The trailer page stays on YouTube's privacy-enhanced embed host: links,
/// redirects and new windows elsewhere are refused ("Open in YouTube" is the
/// way out, through the system).
enum DetailTrailerNavigationPolicy {
    static let host = "www.youtube-nocookie.com"

    static func allows(_ url: URL?, opensNewWindow: Bool) -> Bool {
        guard !opensNewWindow, let url, let scheme = url.scheme?.lowercased() else { return false }
        // Blank and inline frames carry nothing from another site.
        if scheme == "about" { return ["about:blank", "about:srcdoc"].contains(url.absoluteString.lowercased()) }
        return isAllowedHost(url)
    }

    static func allowsResponse(from url: URL?) -> Bool {
        guard let url else { return false }
        if url.scheme?.lowercased() == "about" { return allows(url, opensNewWindow: false) }
        return isAllowedHost(url)
    }

    private static func isAllowedHost(_ url: URL) -> Bool {
        guard url.scheme?.lowercased() == "https", url.user == nil, url.password == nil,
              url.port == nil || url.port == 443 else { return false }
        return url.host()?.lowercased() == host
    }
}

struct DetailTrailerNavigationDecider: WebPage.NavigationDeciding {
    func decidePolicy(for action: WebPage.NavigationAction,
                      preferences: inout WebPage.NavigationPreferences) async -> WKNavigationActionPolicy {
        // A nil target is a new window (target=_blank or window.open).
        DetailTrailerNavigationPolicy.allows(action.request.url, opensNewWindow: action.target == nil) ? .allow : .cancel
    }

    func decidePolicy(for response: WebPage.NavigationResponse) async -> WKNavigationResponsePolicy {
        DetailTrailerNavigationPolicy.allowsResponse(from: response.response.url) ? .allow : .cancel
    }
}
