var ListenLabPreprocessor = function () {};

ListenLabPreprocessor.prototype = {
    run: function (args) {
        var page = { url: String(document.URL) };
        // Each field on its own, so one odd page can't cost us the rest.
        var add = function (key, read) {
            try {
                var value = read();
                if (typeof value === "string" && value.trim()) page[key] = value.trim();
            } catch (e) {}
        };
        var meta = function (name) {
            var tag = document.querySelector('meta[property="' + name + '"], meta[name="' + name + '"]');
            return (tag && tag.getAttribute("content") || "").trim();
        };

        add("canonical", function () { return canonical(document); });
        add("title", function () {
            var full = typeof document.title === "string" ? document.title.trim() : "";
            var short = meta("og:title");
            // Single-page sites can leave the previous page's og:title behind.
            return short && (!full || full.indexOf(short) >= 0) ? short : full;
        });
        add("site", function () { return meta("og:site_name"); });
        add("image", function () {
            var source = meta("og:image") || meta("twitter:image");
            return source && new URL(source, document.baseURI).href;
        });
        add("html", function () {
            var html = document.documentElement.outerHTML;
            return html.length <= 3000000 ? html : "";
        });
        args.completionFunction(page);
    }
};

// Only trusted to tidy the address (tracking, "m." or "/amp"), never to point at a different page.
function canonical(document) {
    var link = document.querySelector('link[rel="canonical"]');
    if (!link) return "";
    var to = new URL(link.getAttribute("href"), document.baseURI), from = new URL(document.URL);
    var host = function (url) { return url.hostname.replace(/^(www|m|mobile|amp)\./, ""); };
    var path = function (url) { return url.pathname.replace(/\/amp(\/|$)/, "/").replace(/\/+$/, ""); };
    var same = /^https?:$/.test(to.protocol) && host(to) === host(from) && path(to) === path(from);
    return same && !/^#[!\/]/.test(from.hash) ? to.href : "";
}

var ExtensionPreprocessingJS = new ListenLabPreprocessor();
