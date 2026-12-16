import ArticleImport
import Foundation

// article-import [-v] <link>...   Shows what the app would save for each link.
var links = Array(CommandLine.arguments.dropFirst())
let verbose = links.first == "-v"
if verbose { links.removeFirst() }
for link in links {
    let start = ContinuousClock.now
    do {
        let a = try await ArticleImporter.load(URL(string: link)!)
        let seconds = (ContinuousClock.now - start) / .seconds(1)
        print(String(format: "OK   %5d words  %4.1fs  ", a.wordCount, seconds) + "\(a.site) | \(a.article.title) | \(a.author ?? "-") | \(a.publishedAt?.formatted(.iso8601.year().month().day()) ?? "-") | image \(a.imageURL == nil ? "no" : "yes")")
        if verbose { for b in a.article.blocks { print(b.type == .heading ? "\n# \(b.text)" : "  \(b.text)") } }
    } catch {
        print("FAIL  \(link)  \(error.localizedDescription)")
    }
}
