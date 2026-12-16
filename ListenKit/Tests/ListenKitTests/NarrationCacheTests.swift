import Foundation
import Testing
@testable import ListenKit

private struct AudioFixture {
    let root = URL.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
    let article = Article(pasted: "Short title\nThis is a test.")
    let id = UUID()
    let audio = RenderedAudio(samples: [Float](repeating: 0.125, count: 2_400), sampleRate: 24_000,
                              words: [SpokenWord(text: "Short", start: 0, end: 0.1)])
    func clean() { try? FileManager.default.removeItem(at: root) }
}

@Test func cacheRestoresFramesPausesAndWordsAfterRelaunch() async throws {
    let f = AudioFixture()
    defer { f.clean() }
    let cache = NarrationCache(root: f.root)
    let entry = cache.entry(id: f.id, article: f.article, voice: "Easton")
    _ = try await cache.save(f.audio, pause: 0.25, id: 1, in: entry, active: nil)

    let relaunched = NarrationCache(root: f.root)
    let restored = relaunched.entry(id: f.id, article: f.article, voice: "Easton")
    let metadata = await relaunched.restore(restored, count: 4)
    #expect(metadata.count == 1)
    #expect(metadata[1]?.duration == 0.35)
    #expect(metadata[1]?.words == f.audio.words)
    let expected = f.audio.samples + [Float](repeating: 0, count: 6_000)
    let bytes = expected.withUnsafeBytes { Data($0) }
    #expect(restored.pcm(1) == bytes)
    #expect(restored.pcm(0) == nil)
}

@Test func cacheSeparatesArticlesVoicesContentAndRevisions() async throws {
    let f = AudioFixture()
    defer { f.clean() }
    let cache = NarrationCache(root: f.root)
    let original = cache.entry(id: f.id, article: f.article, voice: "Easton")
    let other = cache.entry(id: UUID(), article: f.article, voice: "Easton")
    let changed = cache.entry(id: f.id, article: Article(pasted: "Short title\nChanged"), voice: "Easton")
    let voice = cache.entry(id: f.id, article: f.article, voice: "Harper")
    let pipeline = cache.entry(id: f.id, article: f.article, voice: "Easton", revision: "next")
    #expect(Set([original, other, changed, voice, pipeline]).count == 5)
    for entry in [original, other, voice] {
        _ = try await cache.save(f.audio, pause: 0, id: 0, in: entry, active: nil)
    }
    await NarrationCache(root: f.root).remove(article: f.id)
    #expect(original.pcm(0) == nil)
    #expect(voice.pcm(0) == nil)
    #expect(other.pcm(0) != nil)
}

@Test func cacheMissesOnTruncatedCorruptOrPurgedSentences() async throws {
    let f = AudioFixture()
    defer { f.clean() }
    let cache = NarrationCache(root: f.root)
    let entry = cache.entry(id: f.id, article: f.article, voice: "Easton")
    _ = try await cache.save(f.audio, pause: 0, id: 0, in: entry, active: nil)
    let urls = try FileManager.default.contentsOfDirectory(at: f.root, includingPropertiesForKeys: nil)
    let folder = try #require(urls.first)
    let file = folder.appending(path: "0.audio")
    var bytes = try Data(contentsOf: file)
    bytes[bytes.count - 1] ^= 1
    try bytes.write(to: file, options: .atomic)
    #expect(entry.pcm(0) == nil)
    try bytes.dropLast(4).write(to: file, options: .atomic)
    #expect(entry.pcm(0) == nil)
    #expect(await cache.restore(entry, count: 1).isEmpty)
    try FileManager.default.removeItem(at: file)
    #expect(entry.pcm(0) == nil)
    _ = try await cache.save(f.audio, pause: 0, id: 0, in: entry, active: entry)
    #expect(entry.pcm(0) != nil)
}

@Test func cacheEvictsOlderAudioAndProtectsPlayback() async throws {
    let f = AudioFixture()
    defer { f.clean() }
    let cache = NarrationCache(root: f.root, limit: 21_000)
    let playing = cache.entry(id: f.id, article: f.article, voice: "A")
    let old = cache.entry(id: f.id, article: f.article, voice: "B")
    let next = cache.entry(id: f.id, article: f.article, voice: "C")
    for entry in [playing, old] {
        _ = try await cache.save(f.audio, pause: 0, id: 0, in: entry, active: nil)
    }
    let relaunched = NarrationCache(root: f.root, limit: 21_000)
    _ = try await relaunched.save(f.audio, pause: 0, id: 0, in: next, active: playing)
    #expect(playing.pcm(0) != nil)
    #expect(old.pcm(0) == nil)
    #expect(next.pcm(0) != nil)
    let blocked = try await relaunched.save(f.audio, pause: 0, id: 1, in: next, active: playing)
    #expect(blocked == nil)
    #expect(next.pcm(1) == nil)
    _ = try await relaunched.save(f.audio, pause: 0.25, id: 1, in: playing, active: playing)
    #expect(playing.pcm(1) != nil)
    await relaunched.trim()
    #expect(playing.pcm(1) == nil)
}
