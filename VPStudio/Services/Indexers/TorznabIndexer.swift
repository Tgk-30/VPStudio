import Foundation

struct TorznabIndexer: TorrentIndexer {
    let name: String
    private let baseURL: String
    private let endpointPath: String
    private let apiKey: String?
    private let categoryFilter: String?
    private let apiKeyTransport: IndexerConfig.APIKeyTransport
    private let session: URLSession
    private static let requestLimiter = IndexerRequestLimiter()
    private static let maximumParsedResults = 500

    init(
        name: String,
        baseURL: String,
        endpointPath: String = "/api",
        apiKey: String? = nil,
        categoryFilter: String? = nil,
        apiKeyTransport: IndexerConfig.APIKeyTransport = .header,
        session: URLSession = IndexerHTTPSession.hardened
    ) {
        self.name = name
        self.baseURL = baseURL
        self.endpointPath = endpointPath
        self.apiKey = apiKey
        self.categoryFilter = categoryFilter
        self.apiKeyTransport = apiKeyTransport
        self.session = session
    }

    func search(imdbId: String, type: MediaType, season: Int?, episode: Int?) async throws -> [TorrentResult] {
        let request: URLRequest
        if isProwlarrEndpoint {
            request = try buildRequest(queryItems: [
                URLQueryItem(name: "type", value: prowlarrSearchType(for: type)),
                URLQueryItem(name: "query", value: prowlarrStructuredQuery(
                    imdbId: imdbId,
                    type: type,
                    season: season,
                    episode: episode
                )),
            ])
        } else {
            let isEpisodeSearch = type == .series && (season != nil || episode != nil)
            request = try buildRequest(queryItems: [
                URLQueryItem(name: "t", value: isEpisodeSearch ? "tvsearch" : "search"),
                URLQueryItem(name: "imdbid", value: imdbId),
                URLQueryItem(name: "season", value: season.map(String.init)),
                URLQueryItem(name: "ep", value: episode.map(String.init)),
            ])
        }
        let results = try await fetchResults(from: request)
        guard type == .series, let season, let episode else { return results }
        return results.filter { EpisodeTokenMatcher.matchesIfPresent(title: $0.title, season: season, episode: episode) }
    }

    func searchByQuery(query: String, type: MediaType) async throws -> [TorrentResult] {
        let episodeContext = type == .series ? EpisodeTokenMatcher.context(fromQuery: query) : nil
        let request: URLRequest
        if isProwlarrEndpoint {
            request = try buildRequest(queryItems: [
                URLQueryItem(name: "type", value: prowlarrSearchType(for: type)),
                URLQueryItem(name: "query", value: query),
            ])
        } else {
            request = try buildRequest(queryItems: [
                URLQueryItem(name: "t", value: "search"),
                URLQueryItem(name: "q", value: query),
            ])
        }
        let results = try await fetchResults(from: request)
        guard type == .series, let episodeContext else {
            return results
        }
        return results.filter {
            EpisodeTokenMatcher.matchesIfPresent(
                title: $0.title,
                season: episodeContext.season,
                episode: episodeContext.episode
            )
        }
    }

    internal var isProwlarrEndpoint: Bool {
        let baseSegments = Self.pathSegments(URLComponents(string: baseURL)?.path ?? "")
        let endpointSegments = Self.pathSegments(endpointPath)
        return Self.isProwlarrEndpointPath(baseSegments)
            || Self.isProwlarrEndpointPath(baseSegments + endpointSegments)
    }

    internal func prowlarrSearchType(for type: MediaType) -> String {
        switch type {
        case .movie:
            return "moviesearch"
        case .series:
            return "tvsearch"
        }
    }

    internal func prowlarrStructuredQuery(
        imdbId: String,
        type: MediaType,
        season: Int?,
        episode: Int?
    ) -> String {
        var tokens = ["{ImdbId:\(imdbId)}"]
        if type == .series {
            if let season {
                tokens.append("{Season:\(season)}")
            }
            if let episode {
                tokens.append("{Episode:\(episode)}")
            }
        }
        return tokens.joined(separator: " ")
    }

    private func fetchResults(from request: URLRequest) async throws -> [TorrentResult] {
        let (data, response) = try await Self.requestLimiter.data(for: request, session: session)
        guard let http = response as? HTTPURLResponse, (200...299).contains(http.statusCode) else {
            throw URLError(.badServerResponse)
        }

        if dataLooksLikeJSON(data) {
            return try parseProwlarrJSON(data)
        }

        do {
            return try parseTorznabXML(data)
        } catch let reply as TorznabErrorReply {
            // The server said no (often with HTTP 200): this indexer failed.
            throw reply
        } catch let error as IndexerParseError {
            if case .invalidPayload(_, let reason) = error,
               reason.localizedCaseInsensitiveContains("malformed xml") {
                return try parseProwlarrJSON(data)
            }
            throw error
        } catch {
            return try parseProwlarrJSON(data)
        }
    }

    internal func parseTorznabXML(_ data: Data) throws -> [TorrentResult] {
        let parser = XMLParser(data: data)
        let delegate = TorznabXMLParserDelegate(
            indexerName: name,
            maximumResults: Self.maximumParsedResults
        )
        parser.delegate = delegate
        parser.shouldProcessNamespaces = false
        parser.shouldResolveExternalEntities = false

        guard parser.parse() || delegate.didReachResultLimit else {
            let reason = parser.parserError.map { $0.localizedDescription } ?? "unknown XML parser error"
            throw IndexerParseError.invalidPayload(
                indexer: name,
                reason: "malformed XML payload (\(reason))"
            )
        }

        let results = delegate.results
        if results.isEmpty, let reply = TorznabErrorReply(data) {
            throw reply
        }
        let trimmed = delegate.rawText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if results.isEmpty,
           (trimmed.hasPrefix("<html") || trimmed.contains("<!doctype html")) {
            throw IndexerParseError.invalidPayload(
                indexer: name,
                reason: "expected Torznab XML but received HTML"
            )
        }

        return results
    }

    internal func parseProwlarrJSON(_ data: Data) throws -> [TorrentResult] {
        let object: Any
        do {
            object = try JSONSerialization.jsonObject(with: data)
        } catch {
            throw IndexerParseError.invalidPayload(
                indexer: name,
                reason: "malformed JSON payload"
            )
        }

        let items: [[String: Any]]
        if let array = object as? [[String: Any]] {
            items = array
        } else if let dict = object as? [String: Any],
                  let records = dict["results"] as? [[String: Any]] {
            items = records
        } else {
            throw IndexerParseError.invalidPayload(
                indexer: name,
                reason: "JSON payload missing a results array"
            )
        }

        let results: [TorrentResult] = items.prefix(Self.maximumParsedResults).compactMap { item in
            let title = (item["title"] as? String) ?? (item["name"] as? String) ?? "Unknown"
            let infoHash = (item["infoHash"] as? String)
                ?? (item["hash"] as? String)
                ?? JSONValueParsing.extractInfoHash(from: item["magnetUrl"] as? String)
            guard let infoHash, !infoHash.isEmpty else { return nil }

            let size = JSONValueParsing.parseInt64(item["size"]) ?? 0
            let seeders = JSONValueParsing.parseInt(item["seeders"]) ?? 0
            let peers = JSONValueParsing.parseInt(item["peers"]) ?? JSONValueParsing.parseInt(item["leechers"]) ?? 0
            let magnetURL = item["magnetUrl"] as? String

            return TorrentResult.fromSearch(
                infoHash: infoHash,
                title: title,
                sizeBytes: size,
                seeders: seeders,
                leechers: peers,
                indexerName: name,
                magnetURI: magnetURL
            )
        }

        if !items.isEmpty, results.isEmpty {
            throw IndexerParseError.invalidPayload(
                indexer: name,
                reason: "JSON payload did not include any usable torrent hashes"
            )
        }

        return results
    }

    internal func dataLooksLikeJSON(_ data: Data) -> Bool {
        let bytes = data.stripLeadingBOMAndWhitespace()
        guard let first = bytes.first else { return false }
        return first == UInt8(ascii: "{") || first == UInt8(ascii: "[")
    }

    internal func buildRequest(queryItems: [URLQueryItem]) throws -> URLRequest {
        guard var components = URLComponents(string: baseURL) else {
            throw URLError(.badURL)
        }

        let baseSegments = Self.pathSegments(components.path)
        components.path = Self.path(from: baseSegments + endpointSegments(for: baseSegments))

        var merged: [URLQueryItem] = []
        for item in queryItems where item.value != nil {
            merged.append(item)
        }

        if let categoryFilter, !categoryFilter.isEmpty {
            merged.append(URLQueryItem(name: "cat", value: categoryFilter))
        }
        let normalizedAPIKey = apiKey?.trimmingCharacters(in: .whitespacesAndNewlines)
        if apiKeyTransport == .query,
           let normalizedAPIKey,
           !normalizedAPIKey.isEmpty {
            merged.append(URLQueryItem(name: "apikey", value: normalizedAPIKey))
        }
        components.queryItems = merged

        guard let url = components.url else {
            throw URLError(.badURL)
        }
        guard IndexerURLSecurityPolicy.permits(url: url) else {
            throw URLError(.unsupportedURL)
        }
        if let normalizedAPIKey,
           !normalizedAPIKey.isEmpty,
           !IndexerURLSecurityPolicy.permitsCredentialedTransport(url: url) {
            throw URLError(.unsupportedURL)
        }

        var request = URLRequest(url: url)
        request.timeoutInterval = 20
        if apiKeyTransport == .header,
           let normalizedAPIKey,
           !normalizedAPIKey.isEmpty {
            request.setValue(normalizedAPIKey, forHTTPHeaderField: "X-Api-Key")
        }
        return request
    }

    private func endpointSegments(for baseSegments: [String]) -> [String] {
        let endpointSegments = Self.pathSegments(endpointPath)
        guard !endpointSegments.isEmpty else { return [] }
        if baseSegments.suffix(endpointSegments.count) == ArraySlice(endpointSegments) {
            return []
        }
        if Self.isProwlarrEndpointPath(baseSegments), endpointSegments == ["api"] {
            return []
        }
        return endpointSegments
    }

    private static func pathSegments(_ path: String) -> [String] {
        path.split(separator: "/").map(String.init)
    }

    private static func path(from segments: [String]) -> String {
        segments.isEmpty ? "" : "/" + segments.joined(separator: "/")
    }

    private static func isProwlarrEndpointPath(_ segments: [String]) -> Bool {
        let suffix = segments.suffix(3).map { $0.lowercased() }
        return suffix.count == 3
            && suffix[0] == "api"
            && suffix[1] == "v1"
            && suffix[2] == "search"
    }

}

/// A Torznab `<error code="…" description="…"/>` reply. Servers send it with
/// HTTP 200, so it is a failure: never a passed connection test, never zero results.
struct TorznabErrorReply: LocalizedError, Equatable, Sendable {
    /// Torznab's credential codes (100–102) and "API disabled" (910).
    static let refusedKeyCodes: Set<Int> = [100, 101, 102, 910]
    private static let maximumDescriptionCharacters = 160

    let code: Int?
    /// The server's own words, single-line, redacted and bounded; nil if it gave none.
    let reason: String?

    init(code: Int?, reason: String?) {
        self.code = code
        self.reason = reason.flatMap(Self.cleaned)
    }

    /// Reads `data` as a Torznab reply whose root is `<error>`; nil for any other document.
    init?(_ data: Data) {
        let parser = XMLParser(data: data)
        let reader = RootReader()
        parser.delegate = reader
        parser.shouldProcessNamespaces = false
        parser.shouldResolveExternalEntities = false
        parser.parse()
        guard reader.root?.lowercased() == "error" else { return nil }
        let attributes = reader.attributes
        let code = (attributes["code"] ?? attributes["Code"]).flatMap { Int($0.trimmingCharacters(in: .whitespaces)) }
        let reason = attributes["description"] ?? attributes["Description"] ?? reader.text
        self.init(code: code, reason: reason)
    }

    var refusesKey: Bool { code.map(Self.refusedKeyCodes.contains) ?? false }

    /// "<code> <reason>", whichever are present.
    var detail: String {
        let parts = [code.map { String($0) }, reason].compactMap { $0 }
        return parts.isEmpty ? "no reason given" : parts.joined(separator: " ")
    }

    var errorDescription: String? {
        refusesKey
            ? "The indexer refused the API key: \(reason ?? "no reason given")"
            : "The indexer answered with an error: \(detail)"
    }

    private static func cleaned(_ value: String) -> String? {
        let words = value.split(whereSeparator: { $0.isWhitespace || $0.isNewline }).joined(separator: " ")
        let filtered = String(words.unicodeScalars.filter { !CharacterSet.controlCharacters.contains($0) })
        let redacted = IndexerLogSanitizer.displayText(filtered)
        let bounded = redacted.count > maximumDescriptionCharacters
            ? String(redacted.prefix(maximumDescriptionCharacters)) + "…" : redacted
        let trimmed = bounded.trimmingCharacters(in: CharacterSet(charactersIn: " ."))
        return trimmed.isEmpty ? nil : trimmed
    }

    private final class RootReader: NSObject, XMLParserDelegate {
        var root: String?
        var attributes: [String: String] = [:]
        var text = ""
        private var depth = 0

        func parser(_ parser: XMLParser, didStartElement elementName: String, namespaceURI: String?,
                    qualifiedName: String?, attributes attributeDict: [String: String] = [:]) {
            depth += 1
            guard root == nil else { return }
            root = elementName
            attributes = attributeDict
            if elementName.lowercased() != "error" { parser.abortParsing() }
        }

        func parser(_ parser: XMLParser, didEndElement elementName: String, namespaceURI: String?, qualifiedName: String?) {
            depth -= 1
        }

        func parser(_ parser: XMLParser, foundCharacters string: String) {
            guard depth == 1, text.count < 1024 else { return }
            text += string
        }
    }
}

private final class TorznabXMLParserDelegate: NSObject, XMLParserDelegate {
    private static let maximumRetainedTextCharacters = 16 * 1024
    private static let maximumRawTextSampleCharacters = 8 * 1024
    struct ParsedItem {
        var title: String?
        var infoHash: String?
        var magnetURI: String?
        var link: String?
        var guid: String?
        var enclosureURL: String?
        var size: Int64 = 0
        var seeders: Int = 0
        var leechers: Int = 0
    }

    private static let textElements: Set<String> = ["title", "link", "guid"]

    let indexerName: String
    let maximumResults: Int
    private(set) var results: [TorrentResult] = []
    private(set) var rawText = ""
    private(set) var didReachResultLimit = false
    private var rawTextCharacterCount = 0

    private var currentItem: ParsedItem?
    private var currentElement: String?
    private var currentCharacters = ""
    private var currentCharactersCount = 0

    init(indexerName: String, maximumResults: Int) {
        self.indexerName = indexerName
        self.maximumResults = max(1, maximumResults)
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) {
        appendBounded(string, to: &rawText, count: &rawTextCharacterCount, limit: Self.maximumRawTextSampleCharacters)
        guard let currentElement,
              currentItem != nil,
              Self.textElements.contains(currentElement) else { return }
        appendBounded(string, to: &currentCharacters, count: &currentCharactersCount, limit: Self.maximumRetainedTextCharacters)
    }

    // Many Torznab/Jackett trackers CDATA-wrap <title>/<link>. Foundation delivers CDATA via
    // this separate callback; without it a CDATA <title> leaves currentCharacters empty and the
    // whole <item> is dropped. (CDATA and foundCharacters are mutually exclusive per text node,
    // so this never double-appends.)
    func parser(_ parser: XMLParser, foundCDATABlock CDATABlock: Data) {
        guard let string = String(data: CDATABlock, encoding: .utf8) else { return }
        appendBounded(string, to: &rawText, count: &rawTextCharacterCount, limit: Self.maximumRawTextSampleCharacters)
        guard let currentElement,
              currentItem != nil,
              Self.textElements.contains(currentElement) else { return }
        appendBounded(string, to: &currentCharacters, count: &currentCharactersCount, limit: Self.maximumRetainedTextCharacters)
    }

    func parser(_ parser: XMLParser, didStartElement elementName: String, namespaceURI: String?, qualifiedName: String?, attributes attributeDict: [String : String] = [:]) {
        appendBounded("<\(elementName)>", to: &rawText, count: &rawTextCharacterCount, limit: Self.maximumRawTextSampleCharacters)
        let lower = elementName.lowercased()
        currentElement = lower

        if lower == "item" {
            currentItem = ParsedItem()
            currentCharacters = ""
            currentCharactersCount = 0
            return
        }

        guard currentItem != nil else { return }

        if lower == "enclosure",
           let url = attributeDict["url"]?.trimmingCharacters(in: .whitespacesAndNewlines),
           !url.isEmpty {
            let decodedURL = decodeCommonEntities(in: String(url.prefix(Self.maximumRetainedTextCharacters)))
            guard var item = currentItem else { return }
            item.enclosureURL = decodedURL
            if item.infoHash == nil {
                item.infoHash = resolvedInfoHash(from: decodedURL)
            }
            if item.magnetURI == nil, decodedURL.lowercased().hasPrefix("magnet:") {
                item.magnetURI = decodedURL
            }
            currentItem = item
            return
        }

        guard lower.hasSuffix(":attr") || lower == "attr" else { return }
        guard let name = attributeDict["name"]?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
              let value = attributeDict["value"]?.trimmingCharacters(in: .whitespacesAndNewlines) else { return }

        let decodedValue = decodeCommonEntities(in: String(value.prefix(Self.maximumRetainedTextCharacters)))
        guard var item = currentItem else { return }
        switch name {
        case "infohash":
            item.infoHash = decodedValue
        case "magneturl", "magneturi":
            item.magnetURI = decodedValue
            if item.infoHash == nil {
                item.infoHash = resolvedInfoHash(from: decodedValue)
            }
        case "downloadurl":
            if item.infoHash == nil {
                item.infoHash = resolvedInfoHash(from: decodedValue)
            }
            if item.magnetURI == nil, decodedValue.lowercased().hasPrefix("magnet:") {
                item.magnetURI = decodedValue
            }
        case "size":
            item.size = Int64(decodedValue) ?? 0
        case "seeders":
            item.seeders = Int(decodedValue) ?? 0
        case "peers", "leechers":
            item.leechers = Int(decodedValue) ?? 0
        default:
            break
        }
        currentItem = item
    }

    func parser(_ parser: XMLParser, didEndElement elementName: String, namespaceURI: String?, qualifiedName: String?) {
        appendBounded("</\(elementName)>", to: &rawText, count: &rawTextCharacterCount, limit: Self.maximumRawTextSampleCharacters)
        let lower = elementName.lowercased()

        if lower == "title" {
            currentItem?.title = decodeCommonEntities(in: currentCharacters)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            currentCharacters = ""
            currentCharactersCount = 0
        } else if lower == "link" {
            currentItem?.link = decodeCommonEntities(in: currentCharacters)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            currentCharacters = ""
            currentCharactersCount = 0
        } else if lower == "guid" {
            currentItem?.guid = decodeCommonEntities(in: currentCharacters)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            currentCharacters = ""
            currentCharactersCount = 0
        } else if lower == "item" {
            if results.count >= maximumResults {
                didReachResultLimit = true
                parser.abortParsing()
            } else if let item = currentItem,
               let title = item.title, !title.isEmpty,
               let infoHash = resolvedInfoHash(for: item), !infoHash.isEmpty {
                results.append(TorrentResult.fromSearch(
                    infoHash: infoHash,
                    title: title,
                    sizeBytes: item.size,
                    seeders: item.seeders,
                    leechers: item.leechers,
                    indexerName: indexerName,
                    magnetURI: preferredMagnetURI(for: item)
                ))
            }
            currentItem = nil
            currentCharacters = ""
            currentCharactersCount = 0
        }

        if currentElement == lower {
            currentElement = nil
        }
    }

    private func resolvedInfoHash(for item: ParsedItem) -> String? {
        if let infoHash = item.infoHash?.trimmingCharacters(in: .whitespacesAndNewlines), !infoHash.isEmpty {
            return infoHash
        }

        let candidates = [item.magnetURI, item.enclosureURL, item.link, item.guid]
        for candidate in candidates {
            if let resolved = resolvedInfoHash(from: candidate) {
                return resolved
            }
        }
        return nil
    }

    private func preferredMagnetURI(for item: ParsedItem) -> String? {
        let candidates = [item.magnetURI, item.enclosureURL, item.link, item.guid]
        return candidates.first { candidate in
            guard let candidate else { return false }
            return candidate.lowercased().hasPrefix("magnet:")
        } ?? nil
    }

    private func resolvedInfoHash(from value: String?) -> String? {
        guard let value = value?.trimmingCharacters(in: .whitespacesAndNewlines),
              !value.isEmpty else {
            return nil
        }

        if isExactInfoHash(value) {
            return value.lowercased()
        }

        return JSONValueParsing.extractInfoHash(from: value)
    }

    private func isExactInfoHash(_ value: String) -> Bool {
        guard value.count == 40 else { return false }
        return value.unicodeScalars.allSatisfy { scalar in
            switch scalar.value {
            case 48...57, 65...70, 97...102:
                return true
            default:
                return false
            }
        }
    }

    private func appendBounded(
        _ value: String,
        to target: inout String,
        count: inout Int,
        limit: Int
    ) {
        guard count < limit else { return }
        let addition = value.prefix(limit - count)
        target.append(contentsOf: addition)
        count += addition.count
    }
}

private func decodeCommonEntities(in value: String) -> String {
    var decoded = value
    let replacements: [(String, String)] = [
        ("&amp;", "&"),
        ("&lt;", "<"),
        ("&gt;", ">"),
        ("&quot;", "\""),
        ("&apos;", "'"),
        ("&nbsp;", " "),
        ("&#39;", "'"),
        ("&#x27;", "'"),
    ]
    for (source, target) in replacements {
        decoded = decoded.replacingOccurrences(of: source, with: target)
    }

    let pattern = #"&#(x?[0-9A-Fa-f]+);"#
    guard let regex = try? NSRegularExpression(pattern: pattern) else { return decoded }

    let range = NSRange(decoded.startIndex..., in: decoded)
    let matches = regex.matches(in: decoded, options: [], range: range)
    guard !matches.isEmpty else { return decoded }

    var result = decoded
    for match in matches.reversed() {
        guard let fullRange = Range(match.range, in: result),
              let captureRange = Range(match.range(at: 1), in: result) else { continue }
        let token = String(result[captureRange])
        let scalar: UInt32?
        if token.lowercased().hasPrefix("x") {
            scalar = UInt32(token.dropFirst(), radix: 16)
        } else {
            scalar = UInt32(token, radix: 10)
        }
        guard let scalar, let unicodeScalar = UnicodeScalar(scalar) else { continue }
        result.replaceSubrange(fullRange, with: String(unicodeScalar))
    }
    return result
}

private extension Data {
    func stripLeadingBOMAndWhitespace() -> SubSequence {
        var index = startIndex
        if count >= 3,
           self[index] == 0xEF,
           self[self.index(index, offsetBy: 1)] == 0xBB,
           self[self.index(index, offsetBy: 2)] == 0xBF {
            index = self.index(index, offsetBy: 3)
        } else if count >= 2 {
            let second = self.index(after: index)
            if (self[index] == 0xFE && self[second] == 0xFF)
                || (self[index] == 0xFF && self[second] == 0xFE) {
                index = self.index(index, offsetBy: 2)
            }
        }

        while index < endIndex {
            let byte = self[index]
            guard byte == 0x20 || byte == 0x09 || byte == 0x0A || byte == 0x0D else { break }
            index = self.index(after: index)
        }
        return self[index...]
    }
}
