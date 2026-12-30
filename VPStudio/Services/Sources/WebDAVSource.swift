import Foundation

struct WebDAVSource: Sendable {
    let http: SourceHTTP

    /// The video's own byte ranges, with its sibling subtitles read once each
    /// through the same bounded client (never more than the listed size).
    func open(_ item: SourceItem, siblings: [SourceItem]) async throws -> SourceRangeInput {
        let captions = try await SourceSiblingSubtitles.load(for: item, siblings: siblings, size: { $0.size }) { sibling, bytes in
            try await http.send(URLRequest(url: try http.origin.url(sibling.id)), maximum: bytes).data
        }
        let request = URLRequest(url: try http.origin.url(item.id))
        return try await SourceRangeInput.http(http, request: request, expectedSize: item.size, subtitles: captions)
    }

    func contents(path: String) async throws -> [SourceItem] {
        let folder = try http.origin.url(path, folder: true)
        var request = URLRequest(url: folder)
        request.httpMethod = "PROPFIND"
        request.setValue("1", forHTTPHeaderField: "Depth")
        request.setValue("application/xml; charset=utf-8", forHTTPHeaderField: "Content-Type")
        request.httpBody = Data("""
            <?xml version="1.0" encoding="utf-8"?>
            <d:propfind xmlns:d="DAV:"><d:prop>
            <d:resourcetype/><d:getcontentlength/><d:getlastmodified/>
            </d:prop></d:propfind>
            """.utf8)
        let response = try await http.send(request, maximum: 16 * 1024 * 1024, status: 207)
        try Task.checkCancellation()
        return try Directory(origin: http.origin, folder: folder, path: path).parse(response.data)
    }

    /// Only a direct DAV child with a successful propstat can become a row.
    /// Rebuild every subsequent request from the trusted base and decoded leaf.
    private final class Directory: NSObject, XMLParserDelegate {
        let origin: SourceOrigin
        let folder: URL
        let path: String
        var stack = [String]()
        var value = ""
        var href = ""
        var valid = false
        var status = ""
        var collection = false
        var size: Int64?
        var modified: Date?
        var result = [SourceItem]()
        var seen = Set<String>()
        var row: SourceItem?
        var multiStatus = false
        private let formatter = DateFormatter()

        init(origin: SourceOrigin, folder: URL, path: String) {
            self.origin = origin
            self.folder = folder
            self.path = path
            formatter.locale = Locale(identifier: "en_US_POSIX")
            formatter.timeZone = TimeZone(secondsFromGMT: 0)
            formatter.dateFormat = "EEE',' dd MMM yyyy HH':'mm':'ss z"
        }

        func parse(_ data: Data) throws -> [SourceItem] {
            guard let xml = String(data: data, encoding: .utf8), !xml.contains("<!DOCTYPE"),
                  !xml.contains("<!ENTITY"), !xml.utf8.contains(0) else { throw SourceIssue.invalidResponse }
            let parser = XMLParser(data: data)
            parser.shouldProcessNamespaces = true
            parser.shouldResolveExternalEntities = false
            parser.delegate = self
            guard parser.parse(), multiStatus else { throw SourceIssue.invalidResponse }
            return result
        }

        func parser(_ parser: XMLParser, didStartElement elementName: String, namespaceURI: String?,
                    qualifiedName qName: String?, attributes attributeDict: [String: String] = [:]) {
            guard stack.count < 32, !Task.isCancelled else { parser.abortParsing(); return }
            stack.append(namespaceURI == "DAV:" ? elementName : "")
            value = ""
            switch stack {
            case ["multistatus"]: multiStatus = true
            case ["multistatus", "response"]:
                href = ""
                row = nil
                valid = false
            case ["multistatus", "response", "propstat"]:
                status = ""
                size = nil
                modified = nil
                collection = false
            case ["multistatus", "response", "propstat", "prop", "resourcetype", "collection"]:
                collection = true
            default: break
            }
        }

        func parser(_ parser: XMLParser, foundCharacters string: String) {
            if value.utf8.count + string.utf8.count > 8192 { parser.abortParsing(); return }
            value += string
        }

        func parser(_ parser: XMLParser, didEndElement elementName: String, namespaceURI: String?, qualifiedName qName: String?) {
            defer { stack.removeLast(); value = "" }
            let text = value.trimmingCharacters(in: .whitespacesAndNewlines)
            switch stack {
            case ["multistatus", "response", "href"]: href = text
            case ["multistatus", "response", "propstat", "status"]: status = text
            case ["multistatus", "response", "propstat", "prop", "getcontentlength"]: size = Int64(text)
            case ["multistatus", "response", "propstat", "prop", "getlastmodified"]: modified = formatter.date(from: text)
            case ["multistatus", "response", "propstat"]:
                guard status.split(separator: " ").dropFirst().first == "200",
                      let leaf = origin.child(href, in: folder) else { return }
                let id = path.isEmpty ? leaf : path + "/" + leaf
                row = SourceItem(id: id, name: leaf, isFolder: collection || row?.isFolder == true,
                                 size: size ?? row?.size, modified: modified ?? row?.modified)
                valid = true
            case ["multistatus", "response"]:
                if valid, let row, seen.insert(row.id).inserted { result.append(row) }
            default: break
            }
        }
    }
}
