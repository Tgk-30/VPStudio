import Foundation
import Synchronization
import Testing
@testable import VPStudio

@Suite("Cloud source browsing and policy")
struct CloudSourceTests {
    @Test func driveListsOnlyAuthorizedBlobsAndPaginatesWithoutPersistingPageTokens() async throws {
        let cursor = UUID().uuidString + "+/"
        let pages = Mutex(0)
        let fixture = CloudFixture { request in
            let query = CloudFixture.query(request.url)
            guard request.url?.host == "www.googleapis.com", request.url?.path == "/drive/v3/files",
                  query["q"] == "trashed = false", request.value(forHTTPHeaderField: "Authorization") != nil else {
                throw SourceIssue.invalidResponse
            }
            pages.withLock { $0 += 1 }
            if query["pageToken"] == cursor {
                return try .json(["files": [
                    ["id": "second", "name": "A.mp4", "mimeType": "video/mp4", "size": "256", "version": "1"]
                ]])
            }
            return try .json(["nextPageToken": cursor, "files": [
                ["id": "movie", "name": "Z.mp4", "mimeType": "video/mp4", "size": "512", "version": "1"],
                ["id": "other", "name": "../unsafe.mp4", "mimeType": "video/mp4", "size": "1", "version": "1"],
                ["id": "shortcut", "name": "Linked.mp4", "mimeType": "application/vnd.google-apps.shortcut"],
                ["id": "caption", "name": "Z.en.srt", "mimeType": "text/plain", "size": "20", "version": "3"]
            ]])
        }
        defer { withExtendedLifetime(fixture) {} }
        let drive = try await fixture.source(.googleDrive)
        let browser = SourceBrowser(store: drive.store, cloudNetwork: fixture.network)
        let first = try await browser.listing(drive.source, path: "", order: .name, videosOnly: true, refresh: true)
        #expect(first.items.map(\.id) == ["movie"])
        let offset = try #require(first.nextOffset)
        let second = try await browser.listing(drive.source, path: "", order: .name, videosOnly: true,
                                               refresh: false, offset: offset)
        #expect(second.nextOffset == nil && second.items.map(\.id) == ["second", "movie"])
        let all = try await browser.listing(drive.source, path: "", order: .size, videosOnly: false, refresh: false)
        #expect(all.items.map(\.id) == ["movie", "second", "caption"])
        fixture.mode(.offline)
        await #expect(throws: SourceIssue.offline) {
            _ = try await browser.listing(drive.source, path: "", order: .name, videosOnly: true, refresh: false)
        }
        #expect(pages.withLock { $0 } == 2)
    }

    @Test func dropboxFolderIDsAndContinuationAreScopedAndCannotLoop() async throws {
        let cursor = UUID().uuidString
        let fixture = CloudFixture { request in
            guard let body = request.httpBody,
                  let json = try JSONSerialization.jsonObject(with: body) as? [String: Any],
                  request.httpMethod == "POST", request.url?.host == "api.dropboxapi.com" else {
                throw SourceIssue.invalidResponse
            }
            switch request.url?.path {
            case "/2/files/list_folder" where json["path"] as? String == "":
                return try .json(["entries": [[".tag": "folder", "name": "Films", "id": "id:folder"]],
                                  "cursor": cursor, "has_more": false])
            case "/2/files/list_folder" where json["path"] as? String == "id:folder":
                return try .json(["entries": [[".tag": "file", "name": "Film.mp4", "id": "id:clip",
                                              "size": 800, "rev": "1"]], "cursor": cursor, "has_more": true])
            case "/2/files/list_folder/continue" where json["cursor"] as? String == cursor:
                return try .json(["entries": [], "cursor": cursor, "has_more": true])
            default: throw SourceIssue.invalidResponse
            }
        }
        defer { withExtendedLifetime(fixture) {} }
        let drive = try await fixture.source(.dropbox)
        let root = try await drive.page(path: "")
        let folder = try #require(root.rows.first)
        #expect(folder.isFolder)
        let films = try await drive.page(path: folder.id)
        #expect(films.rows.map(\.name) == ["Film.mp4"])
        await #expect(throws: SourceIssue.invalidResponse) {
            _ = try await drive.page(path: folder.id, cursor: films.cloudCursor)
        }
    }

    @Test func graphRejectsRemoteItemsAndContinuationHostOrPathChanges() async throws {
        let calls = Mutex(0)
        let fixture = CloudFixture { request in
            guard request.url?.host == "graph.microsoft.com", request.url?.path == "/v1.0/me/drive/root/children"
            else { throw SourceIssue.address }
            calls.withLock { $0 += 1 }
            if CloudFixture.query(request.url)["$skiptoken"] != nil { return try .json(["value": []]) }
            return try .json(["@odata.nextLink": "https://graph.microsoft.com/v1.0/me/drive/root/children?$skiptoken=" + UUID().uuidString,
                              "value": [
                                ["id": "folder", "name": "Videos", "folder": [:]],
                                ["id": "outside", "name": "Remote", "folder": [:], "remoteItem": [:]]
                              ]])
        }
        defer { withExtendedLifetime(fixture) {} }
        let drive = try await fixture.source(.oneDrive)
        let first = try await drive.page(path: "")
        #expect(first.rows.map(\.id) == ["folder"])
        let next = try await drive.page(path: "", cursor: first.cloudCursor)
        #expect(next.nextOffset == nil)
        for path in ["https://127.0.0.1/v1.0/me/drive/root/children", "https://graph.microsoft.com/v1.0/me/messages",
                     "https://graph.microsoft.com.example.invalid/v1.0/me/drive/root/children"] {
            await #expect(throws: SourceIssue.invalidResponse) {
                _ = try await drive.page(path: "", cursor: .init(next: path + "?x=1", seen: []))
            }
        }
        #expect(calls.withLock { $0 } == 2)
    }

    @Test func noCloudLANAllowanceOrCredentialForwarding() async throws {
        let calls = Mutex(0)
        let fixture = CloudFixture(lookup: { _ in ["8.8.8.8", "10.0.0.1"] }) { _ in
            calls.withLock { $0 += 1 }
            return CloudReply(status: 500)
        }
        let drive = try await fixture.source(.oneDrive)
        await #expect(throws: SourceIssue.address) { _ = try await drive.page(path: "") }
        for address in ["https://tenant.sharepoint.com/movie", "https://tenant.sharepoint.com.example.invalid/file",
                        "http://cdn.files.1drv.com/video", "https://127.0.0.1/file"] {
            let request = try fixture.network.request(address)
            await #expect(throws: SourceIssue.address) { _ = try await drive.authorized(request, maximum: 8) }
            await #expect(throws: SourceIssue.address) { _ = try await fixture.network.send(request, maximum: 8) }
        }
        fixture.mode(.offline)
        let auth = try CloudAuthorization(kind: .dropbox, clientID: CloudFixture.client(.dropbox))
        await #expect(throws: SourceIssue.offline) {
            _ = try await auth.signIn(using: fixture.network) { _, _ in
                Issue.record("Presented sign-in while offline")
                throw CancellationError()
            }
        }
        #expect(calls.withLock { $0 } == 0)
    }

    /// A OneDrive download link is fetched without the account's token, so
    /// only Microsoft's own delivery hosts may receive one. Personal accounts
    /// are served from either of two of them.
    @Test func oneDriveDownloadLinksAreAcceptedOnlyOnMicrosoftDeliveryHosts() {
        for host in ["public.dm.files.1drv.com", "cdn.files.live.com", "tenant-my.sharepoint.com",
                     "tenant.sharepointonline.com", "my.microsoftpersonalcontent.com"] {
            #expect(CloudTransport.isDeliveryHost(host), "\(host)")
        }
        for host in ["my.microsoftpersonalcontent.com.example.invalid", "evil.my.microsoftpersonalcontent.com",
                     "notmy.microsoftpersonalcontent.com", "microsoftpersonalcontent.com", "files.1drv.com.example.invalid",
                     "sharepoint.com", ".sharepoint.com", "a..sharepoint.com", "MY.MICROSOFTPERSONALCONTENT.COM",
                     "graph.microsoft.com", "127.0.0.1", ""] {
            #expect(!CloudTransport.isDeliveryHost(host), "\(host)")
        }
    }

    @Test(arguments: [401, 403, 404, 429, 503])
    func retriesOnlyAnExpiredAccessTokenOnce(_ status: Int) async throws {
        let calls = Mutex(0)
        let refreshes = Mutex(0)
        let fixture = CloudFixture { request in
            if request.url?.path == "/oauth2/token" {
                refreshes.withLock { $0 += 1 }
                return try .json(["access_token": UUID().uuidString, "token_type": "bearer", "expires_in": 3600])
            }
            calls.withLock { $0 += 1 }
            return CloudReply(status: status)
        }
        defer { withExtendedLifetime(fixture) {} }
        let drive = try await fixture.source(.dropbox)
        let expected: SourceIssue = status == 404 ? .missing : (status == 401 || status == 403 ? .authentication : .unavailable)
        await #expect(throws: expected) { _ = try await drive.page(path: "") }
        #expect(calls.withLock { $0 } == (status == 401 ? 2 : 1))
        #expect(refreshes.withLock { $0 } == (status == 401 ? 1 : 0))
    }
}
