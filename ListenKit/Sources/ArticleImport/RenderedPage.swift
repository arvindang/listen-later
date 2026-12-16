import Foundation
import WebKit

/// Opens a page off screen and lets its scripts run, for sites that send an empty page to a plain fetch.
enum RenderedPage {
    @MainActor
    static func html(_ url: URL) async throws -> (String, URL) {
        var configuration = WebPage.Configuration()
        configuration.websiteDataStore = .nonPersistent()
        let page = WebPage(configuration: configuration)
        page.customUserAgent = ArticleImporter.userAgent
        page.load(URLRequest(url: url))

        var length = 0
        for _ in 0..<24 {
            try await Task.sleep(for: .milliseconds(500))
            let now = try? await page.callJavaScript("return document.body ? document.body.innerText.length : 0") as? Int
            if let now, now > 1_500, now == length { break }
            length = now ?? 0
        }
        guard let html = try await page.callJavaScript("return document.documentElement.outerHTML") as? String else { throw ImportError.noText }
        return (html, page.url ?? url)
    }
}
