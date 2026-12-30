import Foundation
import Synchronization
import Testing
@testable import VPStudio

@Suite("Manual UPnP content directory")
struct UPnPSourceTests {
    @Test func manualDescriptionBrowsesWithoutDiscoveryAndPinsTheOriginal() async throws {
        let paths = Mutex<[String]>([])
        let fixture = URLProtocolHarness.makeSession { request in
            guard let url = request.url, url.host == "127.0.0.1", url.port == 8080 else { throw SourceIssue.address }
            paths.withLock { $0.append(url.path) }
            let body: String
            var status = 200
            var headers = [String: String]()
            switch url.path {
            case "/device/description.xml":
                body = """
                <root><device><serviceList><service>
                  <serviceType>urn:schemas-upnp-org:service:ContentDirectory:1</serviceType>
                  <controlURL>/control</controlURL>
                </service></serviceList></device></root>
                """
            case "/control":
                guard request.httpMethod == "POST", request.value(forHTTPHeaderField: "SOAPAction")?.contains("#Browse") == true
                else { throw SourceIssue.invalidResponse }
                body = """
                <s:Envelope xmlns:s="urn:soap"><s:Body><u:BrowseResponse xmlns:u="urn:directory">
                  <Result><![CDATA[<DIDL-Lite xmlns:dc="urn:titles">
                    <container id="collection"><dc:title>Shows</dc:title></container>
                    <item id="local"><dc:title>Harbor</dc:title>
                      <res protocolInfo="http-get:*:video/mp4:*" size="1">/media/film</res></item>
                    <item id="other"><dc:title>Foreign</dc:title>
                      <res protocolInfo="http-get:*:video/mp4:*">https://127.0.0.2:8080/media/other</res></item>
                  </DIDL-Lite>]]></Result><NumberReturned>3</NumberReturned><TotalMatches>4</TotalMatches>
                </u:BrowseResponse></s:Body></s:Envelope>
                """
            case "/media/film":
                body = "x"
                status = 206
                headers = ["ETag": "\"one\"", "Content-Range": "bytes 0-0/1"]
            default: throw SourceIssue.address
            }
            let reply = try #require(HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: headers))
            return (reply, Data(body.utf8))
        }
        defer { fixture.invalidateAndCancel() }
        let client = try UPnPSource(address: "https://127.0.0.1:8080/device/description.xml", configuration: fixture.configuration)
        let page = try await client.page(parent: "", offset: 0)
        #expect(page.rows.map(\.name) == ["Shows", "Harbor.mp4"] && page.nextOffset == 3)
        let movie = try #require(page.rows.last)
        let input = try await client.open(movie)
        #expect(input.length == 1)
        #expect(paths.withLock { $0 } == ["/device/description.xml", "/control", "/media/film"])
    }

    @Test func foreignControlRefusedBeforePost() async throws {
        let calls = Mutex(0)
        let fixture = URLProtocolHarness.makeSession { request in
            calls.withLock { $0 += 1 }
            let url = try #require(request.url)
            let response = try #require(HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil))
            return (response, Data("""
                <root><service><serviceType>urn:schemas-upnp-org:service:ContentDirectory:1</serviceType>
                <controlURL>https://127.0.0.2/control</controlURL></service></root>
                """.utf8))
        }
        defer { fixture.invalidateAndCancel() }
        let source = try UPnPSource(address: "https://127.0.0.1/device", configuration: fixture.configuration)
        await #expect(throws: SourceIssue.invalidResponse) { try await source.page(parent: "", offset: 0) }
        #expect(calls.withLock { $0 } == 1)
    }

    @Test func discoveryOnlySuggestsAndNeverRunsWithoutCapability() async {
        let prefix = "HTTP/1.1 200 OK\r\nST: urn:schemas-upnp-org:device:MediaServer:1\r\nLOCATION: "
        let address = "http://127.0.0.1:8080/description.xml"
        #expect(SourceDiscovery.suggestion(Data((prefix + address).utf8)) == address)
        #expect(SourceDiscovery.suggestion(Data((prefix + "https://example.invalid/description.xml").utf8)) == nil)
        if !SourceDiscovery.available {
            await #expect(throws: SourceIssue.permission) { try await SourceDiscovery.search() }
        }
    }
}
