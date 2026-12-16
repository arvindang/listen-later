import Foundation
import SwiftData
import Testing
@testable import Readio

/// Answers like the inbox server in docs/MCP.md and remembers what it was asked.
private final class FakeServer: @unchecked Sendable {
    private struct Reply { var status: Int; var body: String }
    private let lock = NSLock()
    private var replies: [String: Reply] = [:]
    private var received: [URLRequest] = []

    /// - Parameter route: method and path, like "POST /v1/inbox/claim".
    func reply(_ route: String, _ status: Int = 200, _ body: String = "{}") {
        lock.withLock { replies[route] = Reply(status: status, body: body) }
    }

    var requests: [URLRequest] { lock.withLock { received } }

    var transport: AssistantClient.Transport {
        { [self] request in
            let route = "\(request.httpMethod ?? "GET") \(request.url?.path() ?? "")"
            let known: Reply? = lock.withLock {
                received.append(request)
                return replies[route]
            }
            let reply = known ?? Reply(status: 500, body: #"{"error":"unexpected"}"#)
            let url = request.url ?? URL(filePath: "/")
            guard let response = HTTPURLResponse(url: url, statusCode: reply.status, httpVersion: nil, headerFields: nil) else {
                throw URLError(.badServerResponse)
            }
            return (Data(reply.body.utf8), response)
        }
    }
}

/// Hands out one connection, then another, as if iCloud Keychain synced a change mid-request.
private final class SwappingKeychain: AssistantKeychain {
    var stored: AssistantCredentials?
    private let replacement: AssistantCredentials?
    private var reads = 0
    private let swapAfter: Int

    init(_ stored: AssistantCredentials?, then replacement: AssistantCredentials?, afterReads: Int) {
        self.stored = stored
        self.replacement = replacement
        swapAfter = afterReads
    }

    func read() throws -> AssistantCredentials? {
        reads += 1
        if reads > swapAfter { stored = replacement }
        return stored
    }

    func save(_ credentials: AssistantCredentials) throws { stored = credentials }
    func delete() throws { stored = nil }
}

/// What the feed seam was asked to do.
@MainActor
private final class FollowLog {
    var followed: [(url: URL, autoQueue: Bool)] = []
    var failure: (any Error)?
}

private struct Reported: Decodable { let results: [AssistantResult] }
private struct Limit: Decodable { let limit: Int }

@MainActor
struct AssistantTests {
    private let keys = AssistantCredentials(inboxId: "inb_1", appKey: "ra_app", mcpToken: "rk_old",
                                            mcpUrl: "https://inbox.test/mcp/rk_old")
    private let server = FakeServer()

    private struct Setup {
        let store: CloudLibrary
        let library: Library
        let assistant: Assistant
        let keychain: MemoryKeychain
    }

    private func setUp(_ stored: AssistantCredentials? = nil,
                       follow: @escaping @MainActor (URL, Bool) async throws -> Void = { _, _ in }) throws -> Setup {
        let store = try CloudLibrary.open(inMemory: true)
        let library = Library(context: store.container.mainContext, lab: Lab())
        let keychain = MemoryKeychain(stored)
        let client = AssistantClient(server: try #require(URL(string: "https://inbox.test")), transport: server.transport)
        let assistant = Assistant(library: library, client: client, keychain: keychain, fetch: false, follow: follow)
        return Setup(store: store, library: library, assistant: assistant, keychain: keychain)
    }

    private func body<T: Decodable>(_ request: URLRequest, as type: T.Type) throws -> T {
        try JSONDecoder().decode(type, from: #require(request.httpBody))
    }

    // MARK: - Decoding

    @Test func claimDecodesUnknownFieldsAndMissingOptionals() async throws {
        server.reply("POST /v1/inbox/claim", 200, """
        {"requests": [
          {"id": "req_1", "kind": "add_article", "url": "https://example.org/a", "title": "A", "queue": "next",
           "createdAt": "2026-12-16T21:30:00Z", "source": "claude", "extra": {"nested": [1, 2]}},
          {"id": "req_2", "kind": "add_feed", "url": "example.org", "autoQueue": true,
           "createdAt": "2026-12-16T21:30:00.123Z"},
          {"id": "req_3", "kind": "add_article", "url": "https://example.org/b"},
          {"id": "req_4", "kind": "reorder_queue"}
        ], "more": false}
        """)
        let client = AssistantClient(server: try #require(URL(string: "https://inbox.test")), transport: server.transport)
        let requests = try await client.claim(key: "ra_app")
        #expect(requests.map(\.id) == ["req_1", "req_2", "req_3", "req_4"])
        #expect(requests[0].title == "A")
        #expect(requests[0].queue == "next")
        #expect(requests[0].createdAt == Date(timeIntervalSince1970: 1_797_456_600))
        #expect(requests[1].autoQueue)
        #expect(requests[1].queue == "none")
        #expect(requests[1].createdAt != nil)
        #expect(requests[2].title == nil)
        #expect(requests[2].queue == "none")
        #expect(!requests[2].autoQueue)
        #expect(requests[2].createdAt == nil)
        #expect(requests[3].url.isEmpty)

        let sent = try #require(server.requests.first)
        #expect(sent.httpMethod == "POST")
        #expect(sent.url?.host() == "inbox.test")
        #expect(sent.url?.path() == "/v1/inbox/claim")
        #expect(sent.value(forHTTPHeaderField: "Authorization") == "Bearer ra_app")
        #expect(try body(sent, as: Limit.self).limit == 50)
    }

    @Test func resultsLeaveOutMissingFields() throws {
        let results: [AssistantResult] = [.failed("req_1", "Nope"), .done("req_2", title: "T")]
        let data = try JSONEncoder().encode(results)
        let json = try #require(JSONSerialization.jsonObject(with: data) as? [[String: String]])
        #expect(json == [["id": "req_1", "status": "failed", "message": "Nope"], ["id": "req_2", "status": "done", "title": "T"]])
    }

    // MARK: - Applying

    @Test func articlesGoToTheQueueAsAsked() async throws {
        let setup = try setUp()
        let library = setup.library
        let queued = library.save(try #require(URL(string: "https://example.org/queued")), addToQueue: true, fetch: false)
        #expect(queued.queueOrder != nil)

        let none = await setup.assistant.apply(AssistantRequest(id: "r1", kind: "add_article", url: "https://example.org/none",
                                                                title: "  Kept Out  ", queue: "none"))
        let last = await setup.assistant.apply(AssistantRequest(id: "r2", kind: "add_article", url: "https://www.example.org/last",
                                                                queue: "last"))
        let next = await setup.assistant.apply(AssistantRequest(id: "r3", kind: "add_article", url: "https://example.org/next",
                                                                title: "Next", queue: "next"))

        #expect(none == AssistantResult.done("r1", title: "Kept Out"))
        #expect(last == AssistantResult.done("r2", title: "example.org"))
        #expect(next == AssistantResult.done("r3", title: "Next"))
        #expect(library.queue().map(\.link) == ["https://example.org/next", queued.link, "https://www.example.org/last"])
        let all = try setup.store.container.mainContext.fetch(FetchDescriptor<SavedArticle>())
        #expect(all.count == 4)
        #expect(all.first { $0.link == "https://example.org/none" }?.queueOrder == nil)

        // The same link again is merged, not added twice.
        let again = await setup.assistant.apply(AssistantRequest(id: "r4", kind: "add_article", url: "https://example.org/none"))
        #expect(again?.status == .done)
        #expect(try setup.store.container.mainContext.fetchCount(FetchDescriptor<SavedArticle>()) == 4)
    }

    @Test func badAddressesAndUnknownKindsFail() async throws {
        let setup = try setUp()
        let article = await setup.assistant.apply(AssistantRequest(id: "r1", kind: "add_article", url: "ftp://example.org/file"))
        let blank = await setup.assistant.apply(AssistantRequest(id: "r2", kind: "add_article", url: ""))
        let feed = await setup.assistant.apply(AssistantRequest(id: "r3", kind: "add_feed", url: "not a url"))
        let unknown = await setup.assistant.apply(AssistantRequest(id: "r4", kind: "reorder_queue", url: ""))
        #expect(article == AssistantResult.failed("r1", Assistant.badAddress))
        #expect(blank == AssistantResult.failed("r2", Assistant.badAddress))
        #expect(feed == AssistantResult.failed("r3", Assistant.badAddress))
        #expect(unknown == AssistantResult.failed("r4", Assistant.unknownKind))
        #expect(try setup.store.container.mainContext.fetchCount(FetchDescriptor<SavedArticle>()) == 0)
    }

    @Test func feedsReportDuplicatesAsDoneAndOtherErrorsAsFailed() async throws {
        let log = FollowLog()
        let setup = try setUp { url, autoQueue in
            log.followed.append((url, autoQueue))
            if let failure = log.failure { throw failure }
        }
        let added = await setup.assistant.apply(AssistantRequest(id: "r1", kind: "add_feed", url: "example.org/feed", autoQueue: true))
        log.failure = FeedManager.Issue.duplicate
        let duplicate = await setup.assistant.apply(AssistantRequest(id: "r2", kind: "add_feed", url: "https://example.org/feed"))
        log.failure = FeedManager.Issue.missing
        let missing = await setup.assistant.apply(AssistantRequest(id: "r3", kind: "add_feed", url: "https://example.org/gone"))
        log.failure = CancellationError()
        let cancelled = await setup.assistant.apply(AssistantRequest(id: "r4", kind: "add_feed", url: "https://example.org/slow"))

        #expect(added == AssistantResult.done("r1"))
        #expect(duplicate == AssistantResult.done("r2", message: "Already following"))
        #expect(missing == AssistantResult.failed("r3", FeedManager.Issue.missing.localizedDescription))
        #expect(cancelled == nil)
        #expect(log.followed.map { $0.url.absoluteString } == ["https://example.org/feed", "https://example.org/feed",
                                                              "https://example.org/gone", "https://example.org/slow"])
        #expect(log.followed.map { $0.autoQueue } == [true, false, false, false])
    }

    // MARK: - Settings

    @Test func turningOnSavesTheKeys() async throws {
        server.reply("POST /v1/inboxes", 201, """
        {"inboxId": "inb_1", "appKey": "ra_app", "mcpToken": "rk_old", "mcpUrl": "https://inbox.test/mcp/rk_old", "ignored": 1}
        """)
        let setup = try setUp()
        #expect(!setup.assistant.isConnected)
        await setup.assistant.turnOn()
        #expect(setup.assistant.isConnected)
        #expect(setup.assistant.mcpUrl == keys.mcpUrl)
        #expect(setup.assistant.lastError == nil)
        #expect(!setup.assistant.busy)
        #expect(setup.keychain.stored == keys)

        let sent = try #require(server.requests.first)
        #expect(server.requests.count == 1)
        #expect(sent.httpMethod == "POST")
        #expect(sent.url?.path() == "/v1/inboxes")
        #expect(sent.value(forHTTPHeaderField: "Authorization") == nil)
        #expect(sent.value(forHTTPHeaderField: "Content-Type") == "application/json")
        #expect(sent.httpBody == Data("{}".utf8))
    }

    @Test func turningOnShowsServerErrors() async throws {
        server.reply("POST /v1/inboxes", 429, #"{"error": "rate_limited", "message": "Slow down"}"#)
        let setup = try setUp()
        await setup.assistant.turnOn()
        #expect(!setup.assistant.isConnected)
        #expect(setup.assistant.lastError == AssistantError.server(status: 429, code: nil, message: nil).localizedDescription)
        #expect(setup.keychain.stored == nil)
    }

    @Test func rotatingKeepsTheAppKeyAndReplacesTheAddress() async throws {
        server.reply("POST /v1/inbox/rotate", 200, #"{"mcpToken": "rk_new", "mcpUrl": "https://inbox.test/mcp/rk_new"}"#)
        let setup = try setUp(keys)
        #expect(setup.assistant.isConnected)
        await setup.assistant.rotate()
        #expect(setup.assistant.mcpUrl == "https://inbox.test/mcp/rk_new")
        #expect(setup.keychain.stored?.appKey == "ra_app")
        #expect(setup.keychain.stored?.inboxId == "inb_1")
        #expect(setup.keychain.stored?.mcpToken == "rk_new")

        let sent = try #require(server.requests.first)
        #expect(sent.httpMethod == "POST")
        #expect(sent.url?.path() == "/v1/inbox/rotate")
        #expect(sent.value(forHTTPHeaderField: "Authorization") == "Bearer ra_app")
        #expect(sent.httpBody == Data("{}".utf8))
    }

    @Test func turningOffDeletesTheInboxThenTheKeys() async throws {
        server.reply("DELETE /v1/inbox", 204, "")
        let setup = try setUp(keys)
        await setup.assistant.turnOff()
        #expect(!setup.assistant.isConnected)
        #expect(setup.assistant.mcpUrl == nil)
        #expect(setup.keychain.stored == nil)
        let sent = try #require(server.requests.first)
        #expect(sent.httpMethod == "DELETE")
        #expect(sent.url?.path() == "/v1/inbox")
        #expect(sent.value(forHTTPHeaderField: "Authorization") == "Bearer ra_app")
        #expect(sent.httpBody == nil)
    }

    @Test func turningOffKeepsTheKeysIfTheServerCantBeReached() async throws {
        server.reply("DELETE /v1/inbox", 503, "")
        let setup = try setUp(keys)
        await setup.assistant.turnOff()
        #expect(setup.assistant.isConnected)
        #expect(setup.assistant.lastError != nil)
        #expect(setup.keychain.stored == keys)

        // Already deleted elsewhere: forget it here too.
        server.reply("DELETE /v1/inbox", 404, #"{"error": "not_found", "message": "No such inbox"}"#)
        await setup.assistant.turnOff()
        #expect(!setup.assistant.isConnected)
        #expect(setup.assistant.lastError == nil)
        #expect(setup.keychain.stored == nil)
    }

    // MARK: - Sync

    @Test func syncAppliesRequestsAndReportsThemTogether() async throws {
        server.reply("POST /v1/inbox/claim", 200, """
        {"requests": [
          {"id": "req_1", "kind": "add_article", "url": "https://example.org/a", "title": "A", "queue": "last"},
          {"id": "req_2", "kind": "add_feed", "url": "https://example.org/feed"},
          {"id": "req_3", "kind": "summon_dragon", "url": "https://example.org"}
        ]}
        """)
        server.reply("POST /v1/inbox/results", 200, #"{"updated": 3}"#)
        let setup = try setUp(keys) { _, _ in throw FeedManager.Issue.duplicate }
        await setup.assistant.sync()

        #expect(setup.library.queue().map(\.title) == ["A"])
        let sent = server.requests
        #expect(sent.map { "\($0.httpMethod ?? "") \($0.url?.path() ?? "")" } == ["POST /v1/inbox/claim", "POST /v1/inbox/results"])
        #expect(sent.allSatisfy { $0.value(forHTTPHeaderField: "Authorization") == "Bearer ra_app" })
        let reported = try body(sent[1], as: Reported.self).results
        let expected: [AssistantResult] = [.done("req_1", title: "A"), .done("req_2", message: "Already following"),
                                           .failed("req_3", Assistant.unknownKind)]
        #expect(reported == expected)
        #expect(setup.keychain.stored == keys)
    }

    @Test func syncWithNothingWaitingReportsNothing() async throws {
        server.reply("POST /v1/inbox/claim", 200, #"{"requests": []}"#)
        let setup = try setUp(keys)
        await setup.assistant.sync()
        #expect(server.requests.count == 1)
        #expect(setup.assistant.isConnected)
    }

    @Test func syncDoesNothingWhenOff() async throws {
        let setup = try setUp()
        await setup.assistant.sync()
        #expect(server.requests.isEmpty)
    }

    @Test func syncForgetsAnInboxThatIsGone() async throws {
        server.reply("POST /v1/inbox/claim", 404, #"{"error": "not_found", "message": "No such inbox"}"#)
        let setup = try setUp(keys)
        await setup.assistant.sync()
        #expect(!setup.assistant.isConnected)
        #expect(setup.keychain.stored == nil)
        #expect(server.requests.count == 1)
    }

    @Test func syncKeepsANewerConnectionFromAnotherDevice() async throws {
        server.reply("POST /v1/inbox/claim", 401, #"{"error": "unauthorized", "message": "Bad key"}"#)
        let store = try CloudLibrary.open(inMemory: true)
        let library = Library(context: store.container.mainContext, lab: Lab())
        // The server rejects the old key just as iCloud Keychain brings a new connection from another device.
        let newer = AssistantCredentials(inboxId: "inb_2", appKey: "ra_new", mcpToken: "rk_2", mcpUrl: "https://inbox.test/mcp/rk_2")
        let keychain = SwappingKeychain(keys, then: newer, afterReads: 2)
        let client = AssistantClient(server: try #require(URL(string: "https://inbox.test")), transport: server.transport)
        let assistant = Assistant(library: library, client: client, keychain: keychain, fetch: false) { _, _ in }
        await assistant.sync()
        #expect(keychain.stored == newer)
        #expect(assistant.isConnected)
        #expect(assistant.mcpUrl == newer.mcpUrl)
    }

    @Test func syncKeepsRequestsWhenOffline() async throws {
        let setup = try setUp(keys)
        await setup.assistant.sync() // The fake answers 500 to anything it doesn't know.
        #expect(setup.assistant.isConnected)
        #expect(setup.keychain.stored == keys)
    }
}
