import Foundation
import SwiftData

/// Each installation writes its own row. An offline device can upload an older
/// position after another device has already moved on, without erasing that edit.
@Model
final class CloudReading {
    var id = UUID()
    var device = UUID()
    var article: SavedArticle?

    var positionChangedAt: Date?
    var segment = 0
    var time = 0.0
    var elapsed = 0.0
    var duration = 0.0
    var playedAt: Date?
    var finishedAt: Date?

    var queueChangedAt: Date?
    var queueOrder: Double?

    init(device: UUID) {
        self.device = device
    }

    @MainActor static let localDevice: UUID = {
        let key = "library.installationID"
        if let id = UserDefaults.standard.string(forKey: key).flatMap(UUID.init) { return id }
        let id = UUID()
        UserDefaults.standard.set(id.uuidString, forKey: key)
        return id
    }()
}

@MainActor
extension SavedArticle {
    private func reading(on device: UUID) -> CloudReading? {
        guard let modelContext, !isDeleted else { return nil }
        if let record = deviceReadings?.first(where: { $0.device == device }) { return record }
        let record = CloudReading(device: device)
        modelContext.insert(record)
        record.article = self
        return record
    }

    /// A backwards seek and marking a piece unplayed are edits too.
    func recordPositionChange(at date: Date = .now, on device: UUID = CloudReading.localDevice) {
        guard let record = reading(on: device) else { return }
        record.positionChangedAt = date
        record.segment = resumeSegment
        record.time = resumeTime
        record.elapsed = playedSeconds
        record.duration = duration
        record.playedAt = playedAt
        record.finishedAt = finishedAt
    }

    func recordQueueChange(at date: Date = .now, on device: UUID = CloudReading.localDevice) {
        guard let record = reading(on: device) else { return }
        record.queueChangedAt = date
        record.queueOrder = queueOrder
    }

    /// Materialize the winners for the existing reader, player and SwiftData queries.
    /// Never emit a new edit or dirty a matching row while processing an import.
    func applyReadings(_ readings: [CloudReading]) {
        func latest(_ field: KeyPath<CloudReading, Date?>) -> CloudReading? {
            readings.filter { $0[keyPath: field] != nil }.max {
                let lhs = $0[keyPath: field], rhs = $1[keyPath: field]
                return lhs == rhs ? $0.id.uuidString < $1.id.uuidString : (lhs ?? .distantPast) < (rhs ?? .distantPast)
            }
        }
        if let position = latest(\.positionChangedAt) {
            if resumeSegment != position.segment { resumeSegment = position.segment }
            if resumeTime != position.time { resumeTime = position.time }
            if playedSeconds != position.elapsed { playedSeconds = position.elapsed }
            if position.duration > 0, duration != position.duration { duration = position.duration }
            if playedAt != position.playedAt { playedAt = position.playedAt }
            if finishedAt != position.finishedAt { finishedAt = position.finishedAt }
        }
        if let queue = latest(\.queueChangedAt), queueOrder != queue.queueOrder {
            queueOrder = queue.queueOrder
        }
    }
}
