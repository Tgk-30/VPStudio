import Foundation

struct APIBayIndexer: TorrentIndexer {
    let name = "APiBay"
    private static let requestLimiter = IndexerRequestLimiter()
    private static let defaultSession: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        _ = configuration.gated(.indexers)
        configuration.timeoutIntervalForRequest = 20
        configuration.timeoutIntervalForResource = 60
        return URLSession(configuration: configuration)
    }()

    private let baseURL: String
    private let session: URLSession

    init(baseURL: String? = nil, session: URLSession? = nil) {
        self.baseURL = baseURL ?? "https://apibay.org"
        self.session = session ?? Self.defaultSession
    }

    func search(imdbId: String, type: MediaType, season: Int?, episode: Int?) async throws -> [TorrentResult] {
        var query = imdbId
        if let season, let episode {
            query += " S\(String(format: "%02d", season))E\(String(format: "%02d", episode))"
            return try await fetchResults(query: query, type: type, season: season, episode: episode)
        }
        return try await fetchResults(query: query, type: type, season: nil, episode: nil)
    }

    func searchByQuery(query: String, type: MediaType) async throws -> [TorrentResult] {
        let context = type == .series ? EpisodeTokenMatcher.context(fromQuery: query) : nil
        return try await fetchResults(
            query: query,
            type: type,
            season: context?.season,
            episode: context?.episode
        )
    }

    private func fetchResults(query: String, type: MediaType, season: Int?, episode: Int?) async throws -> [TorrentResult] {
        let url = try buildSearchURL(query: query)

        let (data, response) = try await Self.requestLimiter.data(from: url, session: session)
        guard let httpResponse = response as? HTTPURLResponse, (200...299).contains(httpResponse.statusCode) else {
            throw URLError(.badServerResponse)
        }

        let torrents = try JSONDecoder().decode([APIBayTorrent].self, from: data)
        guard !torrents.isEmpty, torrents.first?.name != "No results returned" else {
            return []
        }

        let zeroHash = String(repeating: "0", count: 40)
        return torrents.compactMap { torrent -> TorrentResult? in
            guard torrent.id != "0",
                  !torrent.infoHash.isEmpty,
                  torrent.infoHash != zeroHash else { return nil }
            if let season, let episode {
                guard EpisodeTokenMatcher.matches(title: torrent.name, season: season, episode: episode) else { return nil }
            }
            return TorrentResult.fromSearch(
                infoHash: torrent.infoHash,
                title: torrent.name,
                sizeBytes: Int64(torrent.size) ?? 0,
                seeders: Int(torrent.seeders) ?? 0,
                leechers: Int(torrent.leechers) ?? 0,
                indexerName: name
            )
        }
    }

    private func buildSearchURL(query: String) throws -> URL {
        try buildURL(path: "q.php", queryItems: [
            URLQueryItem(name: "q", value: query),
            URLQueryItem(name: "cat", value: "0"),
        ])
    }

    private func buildURL(path: String, queryItems: [URLQueryItem]) throws -> URL {
        guard var components = URLComponents(string: baseURL) else {
            throw URLError(.badURL)
        }

        let normalizedBasePath = components.path.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        let normalizedPath = path.trimmingCharacters(in: CharacterSet(charactersIn: "/"))

        switch (normalizedBasePath.isEmpty, normalizedPath.isEmpty) {
        case (true, false):
            components.path = "/\(normalizedPath)"
        case (false, true):
            components.path = "/\(normalizedBasePath)"
        case (false, false):
            components.path = "/\(normalizedBasePath)/\(normalizedPath)"
        default:
            components.path = ""
        }

        components.queryItems = queryItems
        guard let url = components.url,
              IndexerURLSecurityPolicy.permits(url: url) else {
            throw URLError(.unsupportedURL)
        }
        return url
    }
}

private struct APIBayTorrent: Decodable {
    let id: String
    let name: String
    let infoHash: String
    let size: String
    let seeders: String
    let leechers: String

    enum CodingKeys: String, CodingKey {
        case id, name
        case infoHash = "info_hash"
        case size, seeders, leechers
    }
}
