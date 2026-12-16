import CryptoKit
import Foundation

/// Device-local, disposable audio. A sentence is one atomic file including the timings from that
/// exact take. Opening an article only touches the headers, not all the PCM pages.
public actor NarrationCache {
    public static let sampleRate = 24_000.0
    private nonisolated let root: URL
    private let limit: Int
    private struct Usage {
        var bytes: Int
        var touched: Date
    }
    private var inventory = [URL: Usage]()
    private var indexed = false
    private var total = 0

    public init(root: URL = URL.cachesDirectory.appending(path: "Narrations", directoryHint: .isDirectory),
                limit: Int = 512 * 1024 * 1024) {
        self.root = root
        self.limit = limit
    }

    public struct Entry: Hashable, Sendable {
        fileprivate let directory: URL
        fileprivate func file(_ id: Int) -> URL { directory.appending(path: "\(id).audio") }

        /// For synchronous playback. If the OS purged a file after indexing, the player requests it again.
        public func pcm(_ id: Int) -> Data? {
            guard let (data, offset, header) = read(id) else { return nil }
            let samples = data.dropFirst(offset)
            guard Data(SHA256.hash(data: samples)) == header.digest else { return nil }
            return samples
        }

        fileprivate func read(_ id: Int) -> (Data, Int, Header)? {
            guard let data = try? Data(contentsOf: file(id), options: .alwaysMapped), data.count > 4 else { return nil }
            let offset = 4 + Int(data.withUnsafeBytes { UInt32(littleEndian: $0.loadUnaligned(as: UInt32.self)) })
            guard offset < data.count, (data.count - offset).isMultiple(of: MemoryLayout<Float>.size),
                  let header = try? JSONDecoder().decode(Header.self, from: data[4..<offset]),
                  header.frames == (data.count - offset) / MemoryLayout<Float>.size else { return nil }
            return (data, offset, header)
        }
    }

    // Bump the revision when changing the model, text normalization, pauses, or audio processing.
    public nonisolated func entry(id: UUID, article: Article, voice: String,
                                  revision: String = "phonon-31m-en-0.9.0-pipeline-1") -> Entry {
        var hash = SHA256()
        func add(_ value: String) {
            let data = Data(value.utf8)
            withUnsafeBytes(of: UInt64(data.count).littleEndian) { hash.update(bufferPointer: $0) }
            hash.update(data: data)
        }
        add(revision)
        add(voice)
        add(article.title)
        for block in article.blocks { add(block.type.rawValue); add(block.text) }
        let key = hash.finalize().map { String(format: "%02x", $0) }.joined()
        return Entry(directory: root.appending(path: "\(id)-\(key)", directoryHint: .isDirectory))
    }

    fileprivate struct Header: Codable {
        struct Word: Codable {
            let text: String
            let start: Double
            let end: Double
        }
        let frames: Int
        let digest: Data
        let words: [Word]
    }

    public struct Metadata: Sendable {
        public let duration: Double
        public let words: [SpokenWord]
    }

    public func restore(_ entry: Entry, count: Int) -> [Int: Metadata] {
        var result = [Int: Metadata]()
        guard FileManager.default.fileExists(atPath: entry.directory.path) else { return result }
        for id in 0..<count {
            if Task.isCancelled { return [:] }
            guard let (_, _, header) = entry.read(id) else { continue }
            let words = header.words.map { SpokenWord(text: $0.text, start: $0.start, end: $0.end) }
            result[id] = Metadata(duration: Double(header.frames) / Self.sampleRate, words: words)
        }
        let now = Date.now
        inventory[entry.directory]?.touched = now
        try? FileManager.default.setAttributes([.modificationDate: now], ofItemAtPath: entry.directory.path)
        return result
    }

    /// Evict complete, least-recently-used articles. A single long active article may exceed the
    /// budget until it is closed. Speculative rendering never exceeds the budget.
    public func save(_ audio: RenderedAudio, pause: Double, id: Int, in entry: Entry,
                     active: Entry?, protecting: Set<Entry> = []) throws -> Metadata? {
        try Task.checkCancellation()
        guard audio.sampleRate == Self.sampleRate, !audio.samples.isEmpty, pause.isFinite, (0...60).contains(pause)
        else { throw CocoaError(.fileWriteUnknown) }
        let frames = audio.samples.count + Int(pause * Self.sampleRate)
        var pcm = audio.samples.withUnsafeBytes { Data($0) }
        pcm.append(Data(count: (frames - audio.samples.count) * MemoryLayout<Float>.size))
        let header = Header(frames: frames, digest: Data(SHA256.hash(data: pcm)),
                            words: audio.words.map { .init(text: $0.text, start: $0.start, end: $0.end) })
        let encoded = try JSONEncoder().encode(header)
        var data = withUnsafeBytes(of: UInt32(encoded.count).littleEndian) { Data($0) }
        data.append(encoded)
        data.append(pcm)

        indexIfNeeded()
        let url = entry.file(id)
        let old = (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
        let extra = data.count - old
        var keep = protecting
        keep.insert(entry)
        if let active { keep.insert(active) }
        trim(reserving: extra, keep: keep)
        guard total + extra <= limit || entry == active else { return nil }
        try Task.checkCancellation()
        try FileManager.default.createDirectory(at: entry.directory, withIntermediateDirectories: true)
        try data.write(to: url, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        total += extra
        inventory[entry.directory] = Usage(bytes: (inventory[entry.directory]?.bytes ?? 0) + extra, touched: .now)
        return Metadata(duration: Double(frames) / Self.sampleRate, words: audio.words)
    }

    public func remove(_ entry: Entry) {
        discard(entry.directory)
    }

    public func remove(article id: UUID) {
        indexIfNeeded()
        for directory in inventory.keys where directory.lastPathComponent.hasPrefix("\(id)-") { discard(directory) }
    }

    public func trim(reserving bytes: Int = 0, keep: Set<Entry> = []) {
        indexIfNeeded()
        guard total + bytes > limit else { return }
        let protected = Set(keep.map(\.directory))
        for (url, _) in inventory.sorted(by: { $0.value.touched < $1.value.touched }) where !protected.contains(url) {
            discard(url)
            if total + bytes <= limit { break }
        }
    }

    private func discard(_ directory: URL) {
        do { try FileManager.default.removeItem(at: directory) }
        catch where FileManager.default.fileExists(atPath: directory.path) { return }
        catch {}
        total -= inventory.removeValue(forKey: directory)?.bytes ?? 0
    }

    private func indexIfNeeded() {
        guard !indexed else { return }
        indexed = true
        let fm = FileManager.default
        let keys: Set<URLResourceKey> = [.isDirectoryKey, .contentModificationDateKey]
        for found in (try? fm.contentsOfDirectory(at: root, includingPropertiesForKeys: Array(keys))) ?? [] {
            guard let info = try? found.resourceValues(forKeys: keys), info.isDirectory == true else { continue }
            // Enumeration may return a relative URL. Use the same representation as entry() so
            // a protected, restored article still matches its inventory key after a relaunch.
            let directory = root.appending(path: found.lastPathComponent, directoryHint: .isDirectory)
            let files = (try? fm.contentsOfDirectory(at: directory, includingPropertiesForKeys: [.fileSizeKey])) ?? []
            let size = files.reduce(0) { $0 + ((try? $1.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0) }
            inventory[directory] = Usage(bytes: size, touched: info.contentModificationDate ?? .distantPast)
            total += size
        }
    }
}
