import Foundation
import Testing
@testable import ArticleImport

struct FeedTests {
    private let base = URL(string: "https://news.example/feed.xml")!
    private let rss = """
    <?xml version="1.0"?>
    <rss version="2.0" xmlns:content="http://purl.org/rss/1.0/modules/content/" xmlns:dc="http://purl.org/dc/elements/1.1/">
      <channel>
        <title>News &amp; Notes</title><link>/</link>
        <item>
          <guid isPermaLink="false">story-id</guid><title>Birds &amp; bees</title><link>stories/1</link>
          <pubDate>Mon, 14 Dec 2026 16:05:00 +0000</pubDate><dc:creator>Sue</dc:creator>
          <description><![CDATA[<p>A short <em>preview</em>.</p>]]></description>
          <content:encoded><![CDATA[<p>The full text goes here.</p>]]></content:encoded>
          <enclosure type="image/jpeg" url="/image.jpg"/>
        </item>
        <item><guid>story-id</guid><link>/duplicate-id</link></item>
        <item><link>/stories/1</link></item>
        <item><guid>https://news.example/permalink</guid></item>
        <item><link>file:///tmp/ignored</link></item>
      </channel>
    </rss>
    """

    @Test func rssMetadataContentAndDuplicates() throws {
        let feed = try FeedClient.parse(Data(rss.utf8), url: base)
        #expect(feed.title == "News & Notes")
        #expect(feed.siteURL?.absoluteString == "https://news.example/")
        #expect(feed.entries.map(\.id) == ["story-id", "https://news.example/permalink"])
        let item = try #require(feed.entries.first)
        #expect(item.title == "Birds & bees")
        #expect(item.url.absoluteString == "https://news.example/stories/1")
        #expect(item.publishedAt == (try? Date("2026-12-14T16:05:00Z", strategy: .iso8601)))
        #expect(item.author == "Sue")
        #expect(item.excerpt == "A short preview.")
        #expect(item.imageURL?.absoluteString == "https://news.example/image.jpg")
        #expect(item.hasContent)
        #expect(item.html?.contains("<p>The full text goes here.</p>") == true)
        #expect(item.html?.contains("preview") == false)
    }

    @Test func atomLinksDatesAndMarkup() throws {
        let xml = """
        <feed xmlns="http://www.w3.org/2005/Atom" xml:base="https://articles.example/">
          <title>Examples</title><link rel="self" href="/atom"/><link rel="alternate" href="/home"/>
          <entry xml:base="posts/">
            <link rel="enclosure" href="ignored.mp3"/><link href="hello"/>
            <id>tag:example,2026:hello</id><title type="html">A &lt;i&gt;new&lt;/i&gt; day</title>
            <author><name>Andy</name><uri>https://other.example/</uri></author>
            <updated>2026-12-15T12:00:00Z</updated><published>2026-12-10T12:00:00Z</published>
            <content type="xhtml"><div xmlns="http://www.w3.org/1999/xhtml"><p>Good <b>morning</b>.</p></div></content>
          </entry>
          <entry><title>Short</title><link href="/post"/><summary>Only a summary</summary></entry>
        </feed>
        """
        let feed = try FeedClient.parse(Data(xml.utf8), url: base)
        #expect(feed.siteURL?.absoluteString == "https://articles.example/home")
        let item = try #require(feed.entries.first)
        #expect(item.id == "tag:example,2026:hello")
        #expect(item.url.absoluteString == "https://articles.example/posts/hello")
        #expect(item.title == "A new day")
        #expect(item.publishedAt == (try? Date("2026-12-10T12:00:00Z", strategy: .iso8601)))
        #expect(item.author == "Andy")
        #expect(item.html?.contains("morning") == true)
        #expect(item.excerpt == "Good morning.")
        #expect(feed.entries.last?.hasContent == false)
    }

    @Test func nestedOPML() throws {
        let opml = """
        <opml version="2.0"><body><outline text="News">
          <outline xmlUrl="https://news.example/feed.xml" htmlUrl="https://news.example"/>
          <outline xmlUrl="file:///tmp/test.xml"/><outline xmlUrl="https://news.example/feed.xml"/>
          <outline xmlUrl="https://another.example/rss?a=1&amp;b=2"/>
        </outline></body></opml>
        """
        let urls = try FeedClient.opml(Data(opml.utf8))
        #expect(urls.map(\.absoluteString) == [base.absoluteString, "https://another.example/rss?a=1&b=2"])
        #expect(throws: FeedError.invalidOPML) { try FeedClient.opml(Data(rss.utf8)) }
        #expect(throws: FeedError.tooLarge) { try FeedClient.opml(Data(count: FeedClient.maxOPMLBytes + 1)) }
    }

    @Test func siteDiscoveryAndValidators() async throws {
        let site = URL(string: "https://news.example/")!
        let html = """
        <!DOCTYPE html><html><head>
          <link rel="alternate" type="application/rss+xml" href="file:///tmp/feed.xml">
          <link rel="alternate" type="application/rss+xml; charset=utf-8" href="/feed.xml">
        </head></html>
        """
        let loaded = try await FeedClient.load(site, etag: "old", lastModified: "yesterday") { request in
            if request.url == site {
                #expect(request.value(forHTTPHeaderField: "If-None-Match") == "old")
                #expect(request.value(forHTTPHeaderField: "If-Modified-Since") == "yesterday")
                return (Data(html.utf8), HTTPURLResponse(url: site, statusCode: 200, httpVersion: nil, headerFields: nil)!)
            }
            #expect(request.url == base)
            #expect(request.value(forHTTPHeaderField: "If-None-Match") == nil)
            #expect(request.value(forHTTPHeaderField: "If-Modified-Since") == nil)
            let headers = ["ETag": "new", "Last-Modified": "today"]
            return (Data(rss.utf8), HTTPURLResponse(url: base, statusCode: 200, httpVersion: nil, headerFields: headers)!)
        }
        #expect(loaded?.url == base)
        #expect(loaded?.etag == "new")
        #expect(loaded?.lastModified == "today")
        let unchanged = try await FeedClient.load(base, etag: loaded?.etag) { _ in
            (Data(), HTTPURLResponse(url: base, statusCode: 304, httpVersion: nil, headerFields: nil)!)
        }
        #expect(unchanged == nil)
    }

    @Test func sizeErrorsAndMalformedXML() async {
        let malformed = "<rss><channel><item><link>/broken</link></item></channel>"
        #expect(throws: FeedError.noFeed) { try FeedClient.parse(Data(malformed.utf8), url: base) }
        await #expect(throws: FeedError.tooLarge) {
            try await FeedClient.load(base) { _ in
                (Data(count: FeedClient.maxBytes + 1), HTTPURLResponse(url: base, statusCode: 200, httpVersion: nil, headerFields: nil)!)
            }
        }
    }
}
