import Foundation

public struct Article: Codable, Sendable, Hashable {
    public struct Block: Codable, Sendable, Hashable {
        public enum Kind: String, Codable, Sendable { case heading, para }
        public let type: Kind
        public let text: String

        public init(type: Kind, text: String) {
            self.type = type
            self.text = text
        }
    }

    public let title: String
    public let blocks: [Block]

    public init(title: String, blocks: [Block]) {
        self.title = title
        self.blocks = blocks
    }

    /// Plain text, one paragraph per line. The first line is the title when it is short.
    public init(pasted text: String) {
        var lines = text.split(whereSeparator: \.isNewline)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
        if let first = lines.first, lines.count > 1, first.count <= 120 {
            title = first
            lines.removeFirst()
        } else {
            title = "Pasted text"
        }
        blocks = lines.map { Block(type: .para, text: $0) }
    }
}
