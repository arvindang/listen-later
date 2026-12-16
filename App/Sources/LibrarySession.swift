import BackgroundTasks
import Combine
import CoreData
import OSLog
import SwiftData
import SwiftUI

/// One owner for the store, player and feed scheduler across all windows and widget launches.
@MainActor
final class LibrarySession {
    static let refreshID = "com.arvindang.readio.refresh-feeds"
    let store: CloudLibrary
    let library: Library
    let feeds: FeedManager
    let assistant: Assistant
    private var changes: AnyCancellable?
    private var syncEvents: AnyCancellable?
    private var refresh: Task<Void, Never>?
    private let isolated: Bool

    init() throws {
        let env = ProcessInfo.processInfo.environment
        isolated = env["LAB_ADD"] != nil || Self.testing
        store = try CloudLibrary.open(inMemory: isolated)
        let context = store.container.mainContext
        library = Library(context: context, lab: Lab(), cloudEnabled: store.isCloudEnabled)
        feeds = FeedManager(context: context, library: library)
        // Screenshot runs and tests never reach the server or the person's keychain.
        assistant = isolated ? Assistant(library: library, feeds: feeds, client: nil, keychain: MemoryKeychain())
            : Assistant(library: library, feeds: feeds)
        PlayIntent.perform = library.playFromWidget
        guard !isolated, store.isCloudEnabled else { return }
        syncEvents = NotificationCenter.default.publisher(for: NSPersistentCloudKitContainer.eventChangedNotification)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] notification in
                guard let event = notification.userInfo?[NSPersistentCloudKitContainer.eventNotificationUserInfoKey]
                        as? NSPersistentCloudKitContainer.Event, let end = event.endDate, let self else { return }
                if !event.succeeded {
                    library.syncIssue = event.error?.localizedDescription ?? "iCloud couldn’t update the library."
                    return
                }
                library.syncIssue = nil
                if event.type == .import { library.lastImport = end }
                if event.type == .export { library.lastExport = end }
            }
        // Imports can arrive in several batches. Wait until SwiftData has merged them.
        // The store's own change notification also fires for every local save.
        // CloudKit posts from its own queue, so hop to the main one before any closure runs.
        changes = NotificationCenter.default.publisher(for: NSPersistentCloudKitContainer.eventChangedNotification)
            .receive(on: DispatchQueue.main)
            .filter {
                let event = $0.userInfo?[NSPersistentCloudKitContainer.eventNotificationUserInfoKey] as? NSPersistentCloudKitContainer.Event
                return event?.type == .import && event?.endDate != nil && event?.succeeded == true
            }
            .map { _ in () }
            .debounce(for: .milliseconds(500), scheduler: DispatchQueue.main)
            .sink { [weak self] in
                Task { @MainActor in self?.library.reconcile() }
            }
    }

    static let testing = ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil ||
        NSClassFromString("XCTestCase") != nil

    func phaseChanged(_ phase: ScenePhase) {
        library.lab.phaseChanged(phase)
        guard !isolated else { return }
        switch phase {
        case .active:
            library.reconcile()
            library.refresh()
            Task {
                await firstImport()
                await assistant.sync()
            }
            if refresh == nil {
                refresh = Task {
                    await firstImport()
                    await feeds.refreshIfNeeded()
                    refresh = nil
                }
            }
        case .background:
            library.persist()
            scheduleRefresh()
        default: break
        }
    }

    func refreshInBackground() async {
        guard !isolated else { return }
        scheduleRefresh()
        await firstImport()
        await assistant.sync()
        await feeds.refreshIfNeeded()
    }

    /// Feeds shouldn't queue a story that another device already finished or deleted, so let iCloud go first.
    private func firstImport() async {
        guard store.isCloudEnabled else { return }
        for _ in 0..<20 where library.lastImport == nil && library.syncIssue == nil && !Task.isCancelled {
            try? await Task.sleep(for: .milliseconds(500))
        }
    }

    private func scheduleRefresh() {
        let scheduler = BGTaskScheduler.shared
        // Requests from an assistant arrive through the same refresh, even with no feeds.
        guard feeds.hasSubscriptions || assistant.isConnected else {
            scheduler.cancel(taskRequestWithIdentifier: Self.refreshID)
            return
        }
        let request = BGAppRefreshTaskRequest(identifier: Self.refreshID)
        request.earliestBeginDate = .now.addingTimeInterval(30 * 60)
        do { try scheduler.submit(request) }
        catch {
            Logger(subsystem: Bundle.main.bundleIdentifier ?? "Readio", category: "Feeds")
                .debug("Background refresh unavailable: \(error.localizedDescription)")
        }
    }
}
