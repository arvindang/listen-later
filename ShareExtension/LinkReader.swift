import Foundation
import UniformTypeIdentifiers

struct SharedLink: Sendable {
    var url: URL
    var title: String?
    var site: String?
    var image: URL?
    var html: String?
}

/// Finds the link in whatever the other app handed over: Safari's page first, then a URL, then text.
enum LinkReader {
    @MainActor static func read(_ items: [NSExtensionItem]) async -> SharedLink? {
        let providers = items.flatMap { $0.attachments ?? [] }
        let captions = items.flatMap { [$0.attributedTitle?.string, $0.attributedContentText?.string] }.compactMap(\.self)

        for provider in providers where provider.hasItemConformingToTypeIdentifier(UTType.propertyList.identifier) {
            if var link = await load(provider, .propertyList, page) {
                link.title = link.title ?? captions.lazy.compactMap(title).first
                return link
            }
        }
        for provider in providers where provider.hasItemConformingToTypeIdentifier(UTType.url.identifier) {
            guard let url = await load(provider, .url, webURL) else { continue }
            var texts = captions
            if !texts.contains(where: { title($0) != nil }) { texts += await plainTexts(providers) }
            return SharedLink(url: url, title: texts.lazy.compactMap(title).first)
        }
        let texts = await plainTexts(providers) + captions
        guard let url = texts.lazy.compactMap(firstLink).first else { return nil }
        return SharedLink(url: url, title: (captions + texts).lazy.compactMap(title).first)
    }

    @MainActor private static func plainTexts(_ providers: [NSItemProvider]) async -> [String] {
        var texts: [String] = []
        for provider in providers where provider.hasItemConformingToTypeIdentifier(UTType.plainText.identifier) {
            if let text = await load(provider, .plainText, plainText) { texts.append(text) }
        }
        return texts
    }

    /// Gives up after a few seconds, so an app that never answers can't hang the sheet.
    @MainActor private static func load<T: Sendable>(_ provider: NSItemProvider, _ type: UTType, _ parse: @escaping @Sendable (Any) -> T?) async -> T? {
        let (stream, answer) = AsyncStream.makeStream(of: T.self)
        provider.loadItem(forTypeIdentifier: type.identifier) { @Sendable item, _ in
            if let item, let value = parse(item) { answer.yield(value) }
            answer.finish()
        }
        let timeout = Task {
            try await Task.sleep(for: .seconds(6))
            answer.finish()
        }
        defer { timeout.cancel() }
        for await value in stream { return value }
        return nil
    }

    @Sendable private static func page(_ item: Any) -> SharedLink? {
        guard let results = (item as? [String: Any])?[NSExtensionJavaScriptPreprocessingResultsKey] as? [String: Any],
              let url = (results["url"] as? String).flatMap(webURL) else { return nil }
        func text(_ key: String) -> String? { (results[key] as? String).flatMap { $0.isEmpty ? nil : $0 } }
        let html = text("html").flatMap { $0.utf8.count <= 3_500_000 ? $0 : nil }
        // Without the page itself, keep the exact address: a gift link's token is what lets us fetch it.
        let canonical = html == nil ? nil : text("canonical").flatMap(webURL)
        return SharedLink(url: canonical ?? url, title: text("title"), site: text("site"), image: text("image").flatMap(webURL), html: html)
    }

    @Sendable private static func webURL(_ item: Any) -> URL? {
        let url = switch item {
        case let url as URL: url
        case let text as String: URL(string: text.trimmingCharacters(in: .whitespacesAndNewlines))
        case let data as Data: URL(dataRepresentation: data, relativeTo: nil)
        default: nil as URL?
        }
        guard let url, ["http", "https"].contains(url.scheme?.lowercased()), url.host()?.isEmpty == false else { return nil }
        return url.absoluteURL
    }

    @Sendable private static func plainText(_ item: Any) -> String? {
        switch item {
        case let text as String: text
        case let text as NSAttributedString: text.string
        case let data as Data: String(data: data, encoding: .utf8)
        default: nil
        }
    }

    private static func links(in text: String) -> [NSTextCheckingResult] {
        let detector = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.link.rawValue)
        return detector?.matches(in: text, range: NSRange(text.startIndex..., in: text)) ?? []
    }

    static func firstLink(_ text: String) -> URL? {
        let text = String(text.prefix(20_000))
        let found = links(in: text).compactMap { match in
            match.url.flatMap(webURL).map { (url: $0, written: Range(match.range, in: text).map { text[$0].lowercased().hasPrefix("http") } ?? false) }
        }
        // "Seen on Medium.com: https://…" means the second one.
        return (found.first(where: \.written) ?? found.first)?.url
    }

    /// What is left of a caption once its links are gone, if it is short enough to be a title.
    static func title(_ text: String) -> String? {
        guard text.count <= 600 else { return nil }
        var rest = text
        for match in links(in: text).reversed() {
            if let range = Range(match.range, in: rest) { rest.removeSubrange(range) }
        }
        var words = rest.split(whereSeparator: \.isWhitespace)
        // Punctuation that only led up to the link.
        while let last = words.last, !last.contains(where: { $0.isLetter || $0.isNumber }) { words.removeLast() }
        let title = words.joined(separator: " ")
        return title.contains(where: \.isLetter) && title.count <= 300 ? title : nil
    }
}
