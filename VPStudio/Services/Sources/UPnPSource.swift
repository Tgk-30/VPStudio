import Foundation
import Network

/// The manually entered device description is sufficient. Neither URLBase,
/// ContentDirectory nor DIDL resources can expand the viewer's origin.
struct UPnPSource: Sendable {
    let http: SourceHTTP
    let description: URL

    init(address: String, configuration: URLSessionConfiguration = .ephemeral) throws {
        description = try SourceOrigin(address).base
        guard var components = URLComponents(url: description, resolvingAgainstBaseURL: false) else {
            throw SourceIssue.address
        }
        components.path = "/"
        guard let root = components.string else { throw SourceIssue.address }
        http = try SourceHTTP(origin: SourceOrigin(root), configuration: configuration)
    }

    private func resolve(_ text: String?, against base: URL) -> URL? {
        guard let text, !text.isEmpty, !text.contains("\\"),
              let url = URL(string: text, relativeTo: base)?.absoluteURL,
              (try? http.origin.validate(url)) != nil else { return nil }
        return url
    }

    func page(parent: String, offset: Int) async throws -> ServerPage {
        let response = try await http.send(URLRequest(url: description), maximum: 512 * 1024)
        let root = try SourceXML.read(response.data)
        let base = resolve(root.child("URLBase")?.text, against: description) ?? description
        let prefix = "urn:schemas-upnp-org:service:ContentDirectory:"
        guard let service = root.find("service", matching: { node in
            guard let name = node.child("serviceType")?.text, name.hasPrefix(prefix),
                  let version = Int(name.dropFirst(prefix.count)) else { return false }
            return (1...4).contains(version)
        }), let type = service.child("serviceType")?.text,
              let control = resolve(service.child("controlURL")?.text, against: base),
              offset >= 0, parent.utf8.count <= 1024 else { throw SourceIssue.invalidResponse }
        let object = parent.isEmpty ? "0" : parent
            .replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
        var request = URLRequest(url: control)
        request.httpMethod = "POST"
        request.setValue("text/xml; charset=utf-8", forHTTPHeaderField: "Content-Type")
        request.setValue("\"\(type)#Browse\"", forHTTPHeaderField: "SOAPAction")
        request.httpBody = Data("""
            <?xml version="1.0" encoding="utf-8"?>
            <s:Envelope xmlns:s="http://schemas.xmlsoap.org/soap/envelope/"
              s:encodingStyle="http://schemas.xmlsoap.org/soap/encoding/">
            <s:Body><u:Browse xmlns:u="\(type)">
            <ObjectID>\(object)</ObjectID><BrowseFlag>BrowseDirectChildren</BrowseFlag>
            <Filter>*</Filter><StartingIndex>\(offset)</StartingIndex>
            <RequestedCount>\(SourceListing.pageSize)</RequestedCount><SortCriteria/>
            </u:Browse></s:Body></s:Envelope>
            """.utf8)
        let soap = try await http.send(request, maximum: 4 * 1024 * 1024)
        let envelope = try SourceXML.read(soap.data)
        guard let result = envelope.child("Body")?.child("BrowseResponse"),
              let didl = result.child("Result")?.text,
              let count = result.child("NumberReturned").flatMap({ Int($0.text) }),
              let total = result.child("TotalMatches").flatMap({ Int($0.text) }),
              (0...1024).contains(count), offset <= Int.max - count else { throw SourceIssue.invalidResponse }
        if count == 0 { return ServerPage(rows: [], nextOffset: nil) }
        let directory = try SourceXML.read(Data(didl.utf8))
        guard directory.name == "DIDL-Lite" else { throw SourceIssue.invalidResponse }
        var seen = Set<String>()
        var items = [SourceItem]()
        for node in directory.children {
            guard let id = node.attributes["id"], !id.isEmpty, id.utf8.count <= 1024,
                  let title = node.child("title")?.text, !title.isEmpty, seen.insert(id).inserted else { continue }
            if node.name == "container" {
                items.append(SourceItem(id: id, name: String(title.prefix(256)), isFolder: true))
            } else if node.name == "item" {
                for res in node.children where res.name == "res" {
                    guard let info = res.attributes["protocolInfo"]?.lowercased(), info.hasPrefix("http-get:"),
                          info.contains(":video/"), let url = resolve(res.text, against: base) else { continue }
                    let ext: String
                    if !url.pathExtension.isEmpty { ext = url.pathExtension }
                    else if info.contains(":video/mp4:") { ext = "mp4" }
                    else if info.contains(":video/x-matroska:") { ext = "mkv" }
                    else if info.contains(":video/mpeg:") { ext = "mpeg" }
                    else { continue }
                    let name = String(title.prefix(256))
                    let label = name.lowercased().hasSuffix("." + ext.lowercased()) ? name : name + "." + ext
                    let item = SourceItem(id: id, name: label, isFolder: false, size: res.attributes["size"].flatMap(Int64.init),
                                          resource: url)
                    if item.playable { items.append(item); break }
                }
            }
        }
        return ServerPage(rows: items, nextOffset: offset + count < total ? offset + count : nil)
    }

    func open(_ item: SourceItem) async throws -> SourceRangeInput {
        guard let url = item.resource, item.playable else { throw SourceIssue.unsupported }
        return try await SourceRangeInput.http(http, request: URLRequest(url: url), expectedSize: item.size)
    }
}

private final class SourceXML: NSObject, XMLParserDelegate {
    final class Node {
        let name: String
        let attributes: [String: String]
        var children = [Node]()
        var value = ""
        var text: String { value.trimmingCharacters(in: .whitespacesAndNewlines) }
        init(name: String, attributes: [String: String]) {
            self.name = name
            self.attributes = attributes
        }
        func child(_ name: String) -> Node? { children.first { $0.name == name } }
        func find(_ name: String, matching test: (Node) -> Bool) -> Node? {
            if self.name == name, test(self) { return self }
            for child in children {
                if let result = child.find(name, matching: test) { return result }
            }
            return nil
        }
    }

    private var stack = [Node]()
    private var root: Node?
    private var count = 0

    static func read(_ data: Data) throws -> Node {
        guard let text = String(data: data, encoding: .utf8), !text.contains("<!DOCTYPE"),
              !text.contains("<!ENTITY"), !data.contains(0) else { throw SourceIssue.invalidResponse }
        let parser = XMLParser(data: data)
        let delegate = SourceXML()
        parser.shouldProcessNamespaces = true
        parser.shouldResolveExternalEntities = false
        parser.delegate = delegate
        guard parser.parse(), let root = delegate.root else { throw SourceIssue.invalidResponse }
        return root
    }

    func parser(_ parser: XMLParser, didStartElement elementName: String, namespaceURI: String?,
                qualifiedName qName: String?, attributes attributeDict: [String: String] = [:]) {
        guard stack.count < 32, count < 30_000, !Task.isCancelled else { parser.abortParsing(); return }
        count += 1
        let node = Node(name: elementName, attributes: attributeDict)
        if let parent = stack.last { parent.children.append(node) }
        else { root = node }
        stack.append(node)
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) { stack.last?.value += string }
    func parser(_ parser: XMLParser, foundCDATA CDATABlock: Data) { stack.last?.value += String(decoding: CDATABlock, as: UTF8.self) }
    func parser(_ parser: XMLParser, didEndElement elementName: String, namespaceURI: String?, qualifiedName qName: String?) {
        _ = stack.popLast()
    }
}

enum SourceDiscovery {
    /// Enable only on a build whose shipping profile has the approved
    /// multicast entitlement. No private entitlement-inspection API.
    static var available: Bool {
        #if VPSTUDIO_MULTICAST
        true
        #else
        false
        #endif
    }

    static func suggestion(_ data: Data) -> String? {
        guard data.count <= 8192, let response = String(data: data, encoding: .utf8),
              response.hasPrefix("HTTP/1.1 200 "), response.contains("urn:schemas-upnp-org:device:MediaServer:"),
              let location = response.split(whereSeparator: \.isNewline).first(where: { $0.lowercased().hasPrefix("location:") })
        else { return nil }
        let text = String(location.dropFirst(9)).trimmingCharacters(in: .whitespaces)
        guard let origin = try? SourceOrigin(text), NetworkModePolicy.isLocal(origin.base.host) else { return nil }
        return text
    }

    static func search() async throws -> [String] {
        guard available else { throw SourceIssue.permission }
        let descriptor = try NWMulticastGroup(for: [.hostPort(host: "239.255.255.250", port: 1900)])
        let group = NWConnectionGroup(with: descriptor, using: .udp)
        let results = AsyncStream<String>.makeStream(bufferingPolicy: .bufferingOldest(32))
        group.setReceiveHandler(maximumMessageSize: 8192) { _, data, complete in
            if complete, let data, let address = suggestion(data) { results.continuation.yield(address) }
        }
        group.stateUpdateHandler = { [weak group] state in
            if case .ready = state {
                let request = ["M-SEARCH * HTTP/1.1", "HOST: 239.255.255.250:1900", "MAN: \"ssdp:discover\"",
                               "MX: 2", "ST: urn:schemas-upnp-org:device:MediaServer:1", "", ""].joined(separator: "\r\n")
                group?.send(content: Data(request.utf8)) { _ in }
            }
        }
        group.start(queue: DispatchQueue(label: "VPStudio.source.discovery"))
        defer { group.cancel() }
        try await Task.sleep(for: .seconds(3))
        results.continuation.finish()
        var addresses = Set<String>()
        for await address in results.stream { addresses.insert(address) }
        return addresses.sorted()
    }
}
