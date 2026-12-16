import SwiftUI
import UIKit

@MainActor @Observable
final class ShareModel {
    enum Status: Equatable {
        case saving, saved, queued, noLink
        case failed(title: String, reason: String)
    }

    private(set) var status = Status.saving
    private(set) var title = ""
    private(set) var site = ""
    private(set) var source = ""
    private(set) var artwork: UIImage?
    private(set) var closing = false

    @ObservationIgnored var onClose: () -> Void = {}
    @ObservationIgnored private var item: SharedItem?
    @ObservationIgnored private var work: Task<Void, Never>?
    @ObservationIgnored private var polish: Task<Void, Never>?
    @ObservationIgnored private var timer: Task<Void, Never>?
    @ObservationIgnored private var queueing = false

    func start(_ items: [NSExtensionItem]) {
        work = Task {
            guard let link = await LinkReader.read(items) else {
                status = .noLink
                announce("No link found")
                return
            }
            let item = SharedItem(url: link.url, title: link.title, html: link.html)
            do {
                try await Self.save(item)
            } catch {
                return fail("Couldn't save", error)
            }
            self.item = item
            show(link)
            succeed(.saved, "Saved to Library")
            decorate(link)
        }
    }

    func addToQueue() {
        guard status == .saved, !queueing, var item else { return }
        queueing = true
        item.addToQueue = true
        work = Task { [item] in
            let result = await Result { try await Self.save(item) }
            queueing = false
            switch result {
            case .success: succeed(.queued, "Added to Queue")
            case .failure(let error): fail("Couldn't add to queue", error, note: " The link is still in your library.")
            }
        }
    }

    func close() {
        guard !closing else { return }
        timer?.cancel()
        closing = true
        Task {
            try? await Task.sleep(for: .milliseconds(220))
            onClose()
        }
    }

    /// Waits for a save in progress, so leaving early doesn't lose the link.
    func settle() async {
        timer?.cancel()
        polish?.cancel()
        await work?.value
        timer?.cancel()
        polish?.cancel()
    }

    @concurrent private static func save(_ item: SharedItem) async throws { try Inbox.save(item) }

    private func show(_ link: SharedLink) {
        let host = link.url.host()?.replacing(/^(www|m|mobile)\./, with: "") ?? link.url.absoluteString
        let path = link.url.path().removingPercentEncoding ?? link.url.path()
        source = link.site ?? host
        title = link.title ?? host
        site = link.title != nil ? link.site ?? host : path.count > 1 ? path : ""
    }

    private func decorate(_ link: SharedLink) {
        polish = Task {
            if let image = link.image, let picture = await LinkPreview.image(at: image) {
                artwork = picture
            }
            guard link.html == nil, artwork == nil, !Task.isCancelled else { return }
            for await found in LinkPreview.details(for: link.url) {
                if link.title == nil, let better = found.title, !better.isEmpty {
                    show(SharedLink(url: link.url, title: better))
                }
                if let picture = found.image { artwork = picture }
            }
        }
    }

    private func succeed(_ new: Status, _ message: String) {
        status = new
        UINotificationFeedbackGenerator().notificationOccurred(.success)
        announce(message)
        if new == .queued { closeSoon() }
    }

    private func fail(_ title: String, _ error: any Error, note: String = "") {
        timer?.cancel()
        let reason = switch (error as? CocoaError)?.code {
        case .fileNoSuchFile?, .fileWriteNoPermission?: "Listen Lab's storage isn't available. Try reinstalling the app."
        case .fileWriteOutOfSpace?: "There's no space left on this device."
        default: error.localizedDescription
        }
        status = .failed(title: title, reason: reason + note)
        UINotificationFeedbackGenerator().notificationOccurred(.error)
        announce(title)
    }

    private func announce(_ message: String) {
        AccessibilityNotification.Announcement(message).post()
    }

    /// With VoiceOver or Switch Control it stays until dismissed.
    private func closeSoon() {
        guard !UIAccessibility.isVoiceOverRunning, !UIAccessibility.isSwitchControlRunning else { return }
        timer = Task {
            try? await Task.sleep(for: .seconds(1))
            if !Task.isCancelled { close() }
        }
    }
}
