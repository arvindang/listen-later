import Foundation
import Security

// MARK: - Credentials

/// What the app keeps to talk to its inbox. See docs/MCP.md, Keys.
struct AssistantCredentials: Codable, Sendable, Equatable {
    var inboxId: String
    var appKey: String
    var mcpToken: String
    var mcpUrl: String
}

/// Where the credentials live. The app uses iCloud Keychain; tests and screenshot runs use memory.
protocol AssistantKeychain {
    func read() throws -> AssistantCredentials?
    func save(_ credentials: AssistantCredentials) throws
    func delete() throws
}

/// One synchronizable item, so every device on the iCloud account shares the same connection.
struct ICloudKeychain: AssistantKeychain {
    static let service = "com.arvindang.readio.assistant"
    private static let account = "inbox"

    struct Failure: LocalizedError {
        let status: OSStatus
        var errorDescription: String? {
            (SecCopyErrorMessageString(status, nil) as String?) ?? "The keychain couldn’t be used (\(status))."
        }
    }

    private var query: [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: Self.service,
         kSecAttrAccount as String: Self.account,
         kSecAttrSynchronizable as String: true]
    }

    func read() throws -> AssistantCredentials? {
        var search = query
        search[kSecReturnData as String] = true
        search[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: CFTypeRef?
        let status = SecItemCopyMatching(search as CFDictionary, &result)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess, let data = result as? Data else { throw Failure(status: status) }
        return try JSONDecoder().decode(AssistantCredentials.self, from: data)
    }

    func save(_ credentials: AssistantCredentials) throws {
        // Background refresh can run while the device is locked, so allow reading after the first unlock.
        let values: [String: Any] = [kSecValueData as String: try JSONEncoder().encode(credentials),
                                     kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlock]
        var status = SecItemUpdate(query as CFDictionary, values as CFDictionary)
        if status == errSecItemNotFound {
            let item = query.merging(values) { $1 }
            status = SecItemAdd(item as CFDictionary, nil)
        }
        guard status == errSecSuccess else { throw Failure(status: status) }
    }

    func delete() throws {
        let status = SecItemDelete(query as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else { throw Failure(status: status) }
    }
}

/// For tests and screenshot runs, which must never touch the person's keychain.
final class MemoryKeychain: AssistantKeychain {
    var stored: AssistantCredentials?

    init(_ stored: AssistantCredentials? = nil) {
        self.stored = stored
    }

    func read() throws -> AssistantCredentials? { stored }
    func save(_ credentials: AssistantCredentials) throws { stored = credentials }
    func delete() throws { stored = nil }
}

// MARK: - Requests and results

/// Something an assistant asked for. Kinds and options are strings, so a newer server can't break decoding.
struct AssistantRequest: Decodable, Sendable, Identifiable {
    let id: String
    let kind: String
    let url: String
    let title: String?
    /// "none", "next" or "last". Only for add_article.
    let queue: String
    /// Only for add_feed.
    let autoQueue: Bool
    let createdAt: Date?

    init(id: String, kind: String, url: String, title: String? = nil, queue: String = "none", autoQueue: Bool = false,
         createdAt: Date? = nil) {
        self.id = id
        self.kind = kind
        self.url = url
        self.title = title
        self.queue = queue
        self.autoQueue = autoQueue
        self.createdAt = createdAt
    }

    private enum CodingKeys: String, CodingKey { case id, kind, url, title, queue, autoQueue, createdAt }

    init(from decoder: any Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        id = try values.decode(String.self, forKey: .id)
        kind = try values.decode(String.self, forKey: .kind)
        url = try values.decodeIfPresent(String.self, forKey: .url) ?? ""
        title = try? values.decodeIfPresent(String.self, forKey: .title)
        queue = (try? values.decodeIfPresent(String.self, forKey: .queue)) ?? "none"
        autoQueue = (try? values.decodeIfPresent(Bool.self, forKey: .autoQueue)) ?? false
        createdAt = (try? values.decodeIfPresent(String.self, forKey: .createdAt)).flatMap(Self.date)
    }

    /// JavaScript's toISOString adds milliseconds, so accept both forms.
    static func date(_ text: String) -> Date? {
        if let date = try? Date.ISO8601FormatStyle().parse(text) { return date }
        return try? Date.ISO8601FormatStyle(includingFractionalSeconds: true).parse(text)
    }
}

/// What happened to a request, for the assistant to read back.
struct AssistantResult: Codable, Sendable, Equatable {
    enum Status: String, Codable, Sendable { case done, failed }
    var id: String
    var status: Status
    var message: String?
    var title: String?

    static func done(_ id: String, title: String? = nil, message: String? = nil) -> AssistantResult {
        AssistantResult(id: id, status: .done, message: message, title: title)
    }

    static func failed(_ id: String, _ message: String) -> AssistantResult {
        AssistantResult(id: id, status: .failed, message: message, title: nil)
    }
}

struct AssistantRotation: Decodable, Sendable, Equatable {
    let mcpToken: String
    let mcpUrl: String
}

enum AssistantError: LocalizedError, Equatable {
    case unavailable
    case server(status: Int, code: String?, message: String?)

    /// The inbox no longer exists, or these keys no longer open it. Usually turned off on another device.
    var isGone: Bool {
        guard case .server(let status, _, _) = self else { return false }
        return status == 401 || status == 404
    }

    var errorDescription: String? {
        switch self {
        case .unavailable:
            return "This version of Readio can’t connect to assistants yet."
        case .server(let status, _, let message):
            if status == 429 { return "Too many tries. Wait a little while and try again." }
            if (400..<500).contains(status), let message, !message.isEmpty { return message }
            return "Readio’s server isn’t answering right now. Try again later."
        }
    }
}

// MARK: - Client

/// The app half of the inbox API in docs/MCP.md (`/v1`).
struct AssistantClient: Sendable {
    typealias Transport = @Sendable (URLRequest) async throws -> (Data, HTTPURLResponse)

    let server: URL
    let transport: Transport

    init(server: URL, transport: @escaping Transport = AssistantClient.network) {
        self.server = server
        self.transport = transport
    }

    /// The server named by `ReadioServerURL` in Info.plist, if any.
    static var standard: AssistantClient? {
        guard let text = Bundle.main.object(forInfoDictionaryKey: "ReadioServerURL") as? String,
              let url = URL(string: text.trimmingCharacters(in: .whitespacesAndNewlines)),
              ["https", "http"].contains(url.scheme?.lowercased()), url.host() != nil else { return nil }
        return AssistantClient(server: url)
    }

    static let network: Transport = { request in
        let (data, response) = try await URLSession.shared.data(for: request)
        guard let http = response as? HTTPURLResponse else { throw URLError(.badServerResponse) }
        return (data, http)
    }

    private struct Claim: Encodable { let limit: Int }
    private struct Claimed: Decodable { let requests: [AssistantRequest] }
    private struct Report: Encodable { let results: [AssistantResult] }
    private struct Problem: Decodable { let error: String?; let message: String? }
    private static let empty = Data("{}".utf8)

    func createInbox() async throws -> AssistantCredentials {
        let data = try await call("POST", "v1/inboxes", body: Self.empty)
        return try JSONDecoder().decode(AssistantCredentials.self, from: data)
    }

    func claim(key: String, limit: Int = 50) async throws -> [AssistantRequest] {
        let data = try await call("POST", "v1/inbox/claim", key: key, body: JSONEncoder().encode(Claim(limit: limit)))
        return try JSONDecoder().decode(Claimed.self, from: data).requests
    }

    func report(_ results: [AssistantResult], key: String) async throws {
        _ = try await call("POST", "v1/inbox/results", key: key, body: JSONEncoder().encode(Report(results: results)))
    }

    func rotate(key: String) async throws -> AssistantRotation {
        let data = try await call("POST", "v1/inbox/rotate", key: key, body: Self.empty)
        return try JSONDecoder().decode(AssistantRotation.self, from: data)
    }

    func deleteInbox(key: String) async throws {
        _ = try await call("DELETE", "v1/inbox", key: key)
    }

    private func call(_ method: String, _ path: String, key: String? = nil, body: Data? = nil) async throws -> Data {
        var request = URLRequest(url: server.appending(path: path))
        request.httpMethod = method
        request.timeoutInterval = 20
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        if let key { request.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization") }
        if let body {
            request.httpBody = body
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        }
        let (data, response) = try await transport(request)
        guard (200..<300).contains(response.statusCode) else {
            let problem = try? JSONDecoder().decode(Problem.self, from: data)
            throw AssistantError.server(status: response.statusCode, code: problem?.error, message: problem?.message)
        }
        return data
    }
}
