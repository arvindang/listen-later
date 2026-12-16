import Foundation
import Observation

/// Lets AI assistants add articles and feeds. They leave requests in an inbox on Readio's server,
/// and this picks them up, applies them to the library and reports back. See docs/MCP.md.
@MainActor @Observable
final class Assistant {
    private(set) var isConnected = false
    private(set) var mcpUrl: String? = nil
    private(set) var busy = false
    var lastError: String? = nil
    @ObservationIgnored private let library: Library
    @ObservationIgnored private let client: AssistantClient?
    @ObservationIgnored private let keychain: any AssistantKeychain
    @ObservationIgnored private let follow: @MainActor (URL, Bool) async throws -> Void
    @ObservationIgnored private let fetch: Bool
    @ObservationIgnored private var credentials: AssistantCredentials?
    @ObservationIgnored private var syncing = false

    convenience init(library: Library, feeds: FeedManager, client: AssistantClient? = .standard,
                     keychain: any AssistantKeychain = ICloudKeychain()) {
        self.init(library: library, client: client, keychain: keychain, fetch: !LibrarySession.testing) { url, autoQueue in
            try await feeds.follow(url, autoQueue: autoQueue)
        }
    }

    /// - Parameters:
    ///   - fetch: whether saved articles start loading at once. Tests stay offline.
    ///   - follow: follows a feed. Tests replace it, since following needs the network.
    init(library: Library, client: AssistantClient?, keychain: any AssistantKeychain, fetch: Bool,
         follow: @escaping @MainActor (URL, Bool) async throws -> Void) {
        self.library = library
        self.client = client
        self.keychain = keychain
        self.fetch = fetch
        self.follow = follow
        reload()
    }

    /// Another device may have turned it on, off or got a new address. iCloud Keychain brings that here.
    func reload() {
        do { try show(keychain.read()) }
        catch {} // Locked or unavailable: keep what we have and try again later.
    }

    private func show(_ credentials: AssistantCredentials?) {
        self.credentials = credentials
        isConnected = credentials != nil
        mcpUrl = credentials?.mcpUrl
    }

    /// Forgets the connection, unless another device has already replaced it with a new one.
    private func forget(_ appKey: String) {
        let stored = try? keychain.read()
        if stored == nil || stored?.appKey == appKey { try? keychain.delete() }
        show(stored?.appKey == appKey ? nil : stored)
    }

    // MARK: - Settings

    func turnOn() async {
        guard !busy else { return }
        reload()
        guard credentials == nil else { return }
        guard let client else {
            lastError = AssistantError.unavailable.localizedDescription
            return
        }
        busy = true
        lastError = nil
        defer { busy = false }
        let created: AssistantCredentials
        do { created = try await client.createInbox() } catch {
            lastError = error.localizedDescription
            return
        }
        do {
            try keychain.save(created)
            show(created)
        } catch {
            // Without saved keys nobody could ever turn it off, so don't leave it on the server.
            try? await client.deleteInbox(key: created.appKey)
            lastError = error.localizedDescription
        }
    }

    /// A new address. The old one stops working at once.
    func rotate() async {
        guard !busy, let client, let credentials else { return }
        busy = true
        lastError = nil
        defer { busy = false }
        do {
            let rotation = try await client.rotate(key: credentials.appKey)
            var updated = credentials
            updated.mcpToken = rotation.mcpToken
            updated.mcpUrl = rotation.mcpUrl
            show(updated)
            try keychain.save(updated)
        } catch let error as AssistantError where error.isGone {
            forget(credentials.appKey)
            lastError = Self.goneMessage
        } catch {
            lastError = error.localizedDescription
        }
    }

    /// Deletes the inbox and everything in it from the server, then forgets it on all devices.
    func turnOff() async {
        guard !busy, let credentials else { return }
        guard let client else {
            forget(credentials.appKey)
            return
        }
        busy = true
        lastError = nil
        defer { busy = false }
        do {
            try await client.deleteInbox(key: credentials.appKey)
        } catch let error as AssistantError where error.isGone {
            // Already gone from the server, so there's nothing left to delete.
        } catch {
            lastError = error.localizedDescription
            return
        }
        forget(credentials.appKey)
    }

    static let goneMessage = "This connection was turned off, maybe on another device. Turn it on again to get a new address."

    // MARK: - Requests

    /// Takes waiting requests, applies them and reports what happened.
    /// If reporting fails, the server hands them out again later, and applying them twice is harmless.
    func sync() async {
        guard !syncing, let client else { return }
        reload()
        guard let credentials else { return }
        syncing = true
        defer { syncing = false }
        let requests: [AssistantRequest]
        do {
            requests = try await client.claim(key: credentials.appKey)
        } catch let error as AssistantError where error.isGone {
            forget(credentials.appKey)
            return
        } catch {
            return // Offline or the server is down. Next time.
        }
        var results: [AssistantResult] = []
        for request in requests {
            guard !Task.isCancelled else { break }
            if let result = await apply(request) { results.append(result) }
        }
        guard !results.isEmpty else { return }
        try? await client.report(results, key: credentials.appKey)
    }

    static let badAddress = "That isn’t a web address Readio can open."
    static let unknownKind = "This version of Readio can’t do that yet"

    /// - Returns: nil if it was interrupted, so the request stays waiting.
    func apply(_ request: AssistantRequest) async -> AssistantResult? {
        switch request.kind {
        case "add_article":
            guard let url = Self.webAddress(request.url) else { return .failed(request.id, Self.badAddress) }
            let title = request.title?.trimmingCharacters(in: .whitespacesAndNewlines)
            let article = library.save(url, title: title?.isEmpty == false ? title : nil,
                                       addToQueue: request.queue != "none", fetch: fetch)
            if request.queue == "next" { library.playNext(article) }
            return .done(request.id, title: article.title)
        case "add_feed":
            guard let url = FeedManager.address(request.url) else { return .failed(request.id, Self.badAddress) }
            do {
                try await follow(url, request.autoQueue)
                return .done(request.id)
            } catch FeedManager.Issue.duplicate {
                return .done(request.id, message: "Already following")
            } catch {
                if error is CancellationError || Task.isCancelled { return nil }
                return .failed(request.id, error.localizedDescription)
            }
        default:
            return .failed(request.id, Self.unknownKind)
        }
    }

    private static func webAddress(_ text: String) -> URL? {
        guard let url = URL(string: text.trimmingCharacters(in: .whitespacesAndNewlines)),
              ["https", "http"].contains(url.scheme?.lowercased()),
              let host = url.host(), !host.isEmpty else { return nil }
        return url
    }
}
