import Foundation
import Observation

enum FeedCategory: String, CaseIterable, Identifiable {
    case news, official, insider, analystRumor

    var id: String { rawValue }

    var title: String {
        switch self {
        case .news: "News"
        case .official: "Official"
        case .insider: "Insider"
        case .analystRumor: "Analyst / rumor"
        }
    }
}

/// One story in the feed. Everything beyond the headline and link is optional: the RSS source
/// has no images or ticker tags.
struct FeedItem: Identifiable, Hashable {
    var id: String
    var title: String
    var publisher: String
    var link: URL
    var time: Date?
    var summary: String?
    var thumbnail: URL?
    var category: FeedCategory
    /// True when the category rests on rumor wording alone.
    var isUnverified: Bool
    var relatedSymbols: [String]
    /// Other publishers that carried the same story, filled in when duplicates are merged.
    var alsoReportedBy: [String] = []
}

/// Sorts a story into a category from wording Yahoo and its publishers use. A heuristic ported
/// from the Android app, not a fact check.
enum FeedClassifier {
    private static let officialPublishers = [
        "business wire", "businesswire", "globe newswire", "globenewswire",
        "pr newswire", "prnewswire", "accesswire", "newsfile",
    ]
    private static let insiderWords = [
        "form 4", "insider", "bought shares", "buys shares", "sells shares", "sold shares",
        "filed to sell", "files to sell", "stock sale", "share sale", "stock purchase",
        "share purchase", "stake sale",
    ]
    private static let rumorWords = ["rumor", "rumour", "reportedly", "speculation", "speculated", "unconfirmed"]
    private static let analystWords = [
        "upgrade", "downgrade", "price target", "analyst", "analysts",
        "initiates coverage", "initiated coverage", "rating",
    ]
    private static let officialWords = [
        "press release", "announces", "announced", "announcing", "reports q",
        "reports first quarter", "reports second quarter", "reports third quarter",
        "reports fourth quarter", "quarterly results", "quarterly earnings",
        "declares dividend", "declares quarterly dividend", "declares a quarterly dividend",
        "earnings release", "full-year results",
    ]

    static func classify(title: String, publisher: String, link: URL) -> (category: FeedCategory, unverified: Bool) {
        let headline = title.lowercased()
        let source = "\(publisher) \(FeedDedupe.domain(link) ?? "")".lowercased()
        let rumor = rumorWords.contains { headline.contains($0) }
        let category: FeedCategory
        // Newswires publish insider filings too; the filing wording wins.
        if insiderWords.contains(where: { headline.contains($0) }) {
            category = .insider
        } else if officialPublishers.contains(where: { source.contains($0) }) {
            category = .official
        } else if rumor || analystWords.contains(where: { headline.contains($0) }) {
            category = .analystRumor
        } else if officialWords.contains(where: { headline.contains($0) }) {
            category = .official
        } else {
            category = .news
        }
        return (category, rumor && category == .analystRumor)
    }
}

/// Collapses the same story from several sources into one item, as the Android app does. Two
/// items are the same story when their id or canonical link matches, or their titles share at
/// least 80% of their words. The merged item keeps every publisher that carried it.
enum FeedDedupe {
    static let threshold = 0.8
    private static let trackingParameters: Set = [
        "yptr", "ncid", "guccounter", "guce_referrer", "guce_referrer_sig", ".tsrc", "tsrc",
    ]

    /// The link without its fragment and campaign parameters.
    static func cleanLink(_ link: String) -> String {
        let trimmed = link.trimmingCharacters(in: .whitespacesAndNewlines)
        let noFragment = trimmed.split(separator: "#", maxSplits: 1, omittingEmptySubsequences: false).first.map(String.init) ?? ""
        let parts = noFragment.split(separator: "?", maxSplits: 1, omittingEmptySubsequences: false)
        guard parts.count == 2 else { return noFragment }
        let kept = parts[1].split(separator: "&").filter { part in
            let name = part.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false).first?.lowercased() ?? ""
            return !name.isEmpty && !name.hasPrefix("utm_") && !trackingParameters.contains(name)
        }
        return kept.isEmpty ? String(parts[0]) : parts[0] + "?" + kept.joined(separator: "&")
    }

    /// The publisher's host without "www.", for example "reuters.com".
    static func domain(_ link: URL) -> String? {
        guard var host = link.host()?.lowercased(), !host.isEmpty else { return nil }
        if host.hasPrefix("www.") { host.removeFirst(4) }
        return host.isEmpty ? nil : host
    }

    /// What one story looks like however it was linked: host plus path, without scheme, "www.",
    /// query or trailing slash.
    static func canonicalLink(_ link: URL) -> String {
        var path = link.path()
        while path.hasSuffix("/") { path.removeLast() }
        guard let host = domain(link) else { return link.absoluteString.lowercased() }
        return host + path
    }

    /// Lowercase words only, so punctuation and casing never split the same headline.
    static func tokens(_ title: String) -> Set<String> {
        Set(title.lowercased()
            .replacingOccurrences(of: "[^\\p{L}\\p{N}]+", with: " ", options: .regularExpression)
            .split(separator: " ").map(String.init))
    }

    /// Newest first, with duplicate stories merged into the newest copy.
    static func merge(_ items: [FeedItem]) -> [FeedItem] {
        var out: [FeedItem] = []
        var keys: [(link: String, words: Set<String>)] = []
        for item in items.sorted(by: { ($0.time ?? .distantPast) > ($1.time ?? .distantPast) }) {
            let link = canonicalLink(item.link), words = tokens(item.title)
            let match = out.indices.first { index in
                if out[index].id == item.id || keys[index].link == link { return true }
                let other = keys[index].words
                guard !words.isEmpty, !other.isEmpty else { return false }
                return Double(words.intersection(other).count) / Double(words.union(other).count) >= threshold
            }
            if let match {
                out[match] = combine(out[match], item)
            } else {
                out.append(item)
                keys.append((link, words))
            }
        }
        return out
    }

    private static func combine(_ base: FeedItem, _ other: FeedItem) -> FeedItem {
        var merged = base
        var seen = Set<String>()
        merged.alsoReportedBy = (base.alsoReportedBy + [other.publisher] + other.alsoReportedBy).filter {
            !$0.trimmingCharacters(in: .whitespaces).isEmpty && !sameSource($0, base.publisher)
                && seen.insert($0.lowercased()).inserted
        }
        merged.summary = base.summary ?? other.summary
        merged.thumbnail = base.thumbnail ?? other.thumbnail
        for symbol in other.relatedSymbols where !merged.relatedSymbols.contains(symbol) {
            merged.relatedSymbols.append(symbol)
        }
        merged.isUnverified = base.isUnverified || other.isUnverified
        if let time = other.time, time > (base.time ?? .distantPast) { merged.time = time }
        return merged
    }

    /// Whether a publisher name and a publisher domain name the same outlet, for example
    /// "24/7 Wall St." and "247wallst.com", or "Yahoo Finance" and "finance.yahoo.com".
    private static func sameSource(_ a: String, _ b: String) -> Bool {
        if a.caseInsensitiveCompare(b) == .orderedSame { return true }
        func key(_ value: String) -> String {
            let key = String(value.lowercased().filter { $0.isLetter || $0.isNumber })
            return key.count > 4 && key.hasSuffix("com") ? String(key.dropLast(3)) : key
        }
        let left = key(a), right = key(b)
        guard !left.isEmpty, !right.isEmpty else { return false }
        if left == right { return true }
        let leftWords = tokens(a), rightWords = tokens(b)
        return !leftWords.isEmpty && !rightWords.isEmpty
            && (leftWords.isSuperset(of: rightWords) || rightWords.isSuperset(of: leftWords))
    }
}

/// Reads Yahoo's RSS headline feed. It carries no ticker tags and no images, only headline,
/// link, date and teaser. A malformed document yields no items rather than an error, because
/// the search endpoint is the main source and must still be shown.
final class FeedRSSParser: NSObject, XMLParserDelegate {
    private var items: [FeedItem] = []
    private var fields: [String: String]?
    private var text = ""

    static func parse(_ data: Data) -> [FeedItem] {
        let delegate = FeedRSSParser()
        let parser = XMLParser(data: data)
        parser.shouldResolveExternalEntities = false
        parser.delegate = delegate
        parser.parse()
        return delegate.items
    }

    static func date(_ value: String?) -> Date? {
        guard let value = value?.trimmingCharacters(in: .whitespacesAndNewlines), !value.isEmpty else { return nil }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        for format in ["EEE, dd MMM yyyy HH:mm:ss Z", "EEE, dd MMM yyyy HH:mm:ss zzz"] {
            formatter.dateFormat = format
            if let date = formatter.date(from: value) { return date }
        }
        return nil
    }

    func parser(_ parser: XMLParser, didStartElement elementName: String, namespaceURI: String?,
                qualifiedName: String?, attributes: [String: String] = [:]) {
        // The channel has its own title and link; only fields inside an item count.
        if elementName == "item" { fields = [:] }
        text = ""
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) { text += string }

    func parser(_ parser: XMLParser, foundCDATA CDATABlock: Data) {
        text += String(decoding: CDATABlock, as: UTF8.self)
    }

    func parser(_ parser: XMLParser, didEndElement elementName: String, namespaceURI: String?, qualifiedName: String?) {
        guard let current = fields else { return }
        if elementName == "item" {
            fields = nil
            if let item = Self.item(current) { items.append(item) }
            return
        }
        let value = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if !value.isEmpty, current[elementName] == nil { fields?[elementName] = value }
    }

    private static func item(_ fields: [String: String]) -> FeedItem? {
        guard let title = fields["title"], let raw = fields["link"],
              let link = URL(string: FeedDedupe.cleanLink(raw)), link.scheme == "https" else { return nil }
        let publisher = FeedDedupe.domain(link) ?? ""
        let kind = FeedClassifier.classify(title: title, publisher: publisher, link: link)
        // Teasers are sometimes HTML fragments; keep only the words.
        let summary = fields["description"]?
            .replacingOccurrences(of: "<[^>]*>", with: " ", options: .regularExpression)
            .replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespaces)
        return FeedItem(id: fields["guid"] ?? link.absoluteString, title: title, publisher: publisher, link: link,
                        time: date(fields["pubDate"]), summary: summary.flatMap { $0.isEmpty ? nil : $0 },
                        thumbnail: nil, category: kind.category, isUnverified: kind.unverified, relatedSymbols: [])
    }
}

extension YahooClient {
    /// Stories from the search endpoint, which carries thumbnails and ticker tags.
    func feedSearchNews(_ symbol: String) async throws -> [FeedItem] {
        let json = try await get("v1/finance/search?q=\(enc(symbol))&quotesCount=0&newsCount=8&listsCount=0")
        return Self.parseFeedNews(json)
    }

    /// Yahoo's RSS headlines for one symbol; a broader second source.
    func feedRSSNews(_ symbol: String) async throws -> [FeedItem] {
        guard let url = URL(string: "https://feeds.finance.yahoo.com/rss/2.0/headline?s=\(enc(symbol))&region=US&lang=en-US") else {
            return []
        }
        let (data, response) = try await Self.session.data(from: url)
        let code = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard (200..<300).contains(code) else { throw Failure.http(code) }
        return FeedRSSParser.parse(data)
    }

    /// Both sources for one symbol, duplicates merged, each story tagged with the symbol.
    /// One source failing does not hide the other; it throws only when nothing could be loaded.
    func feedNews(_ symbol: String, limit: Int = 12) async throws -> [FeedItem] {
        async let search = Result { try await feedSearchNews(symbol) }
        async let rss = Result { try await feedRSSNews(symbol) }
        let results = await [search, rss]
        try Task.checkCancellation()
        let items = results.flatMap { (try? $0.get()) ?? [] }
        if items.isEmpty {
            for result in results { _ = try result.get() }
        }
        let tag = symbol.uppercased()
        return FeedDedupe.merge(items).prefix(limit).map { item in
            var item = item
            if !item.relatedSymbols.contains(tag) { item.relatedSymbols.append(tag) }
            return item
        }
    }

    static func parseFeedNews(_ json: [String: Any]) -> [FeedItem] {
        (json["news"] as? [[String: Any]] ?? []).compactMap { o in
            guard let title = (o["title"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines), !title.isEmpty,
                  let link = (o["link"] as? String).flatMap(URL.init(string:)), link.scheme == "https" else { return nil }
            let publisher = o["publisher"] as? String ?? ""
            let kind = FeedClassifier.classify(title: title, publisher: publisher, link: link)
            let seconds = (o["providerPublishTime"] as? NSNumber)?.doubleValue ?? 0
            let resolutions = (o["thumbnail"] as? [String: Any])?["resolutions"] as? [[String: Any]] ?? []
            var symbols: [String] = []
            for symbol in (o["relatedTickers"] as? [String] ?? []).map({ $0.uppercased() })
            where !symbol.isEmpty && !symbols.contains(symbol) {
                symbols.append(symbol)
            }
            let summary = (o["summary"] as? String) ?? (o["description"] as? String)
            return FeedItem(id: (o["uuid"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? link.absoluteString,
                            title: title, publisher: publisher, link: link,
                            time: seconds > 0 ? Date(timeIntervalSince1970: seconds) : nil,
                            summary: summary.flatMap { $0.isEmpty ? nil : $0 },
                            thumbnail: feedThumbnail(resolutions), category: kind.category,
                            isUnverified: kind.unverified, relatedSymbols: symbols)
        }
    }

    /// The smallest image at least 140 pixels on its short side, so a list card stays sharp
    /// without downloading a full-size photo; the largest one when they are all smaller.
    static func feedThumbnail(_ resolutions: [[String: Any]], minimum: Int = 140) -> URL? {
        let usable: [(url: URL, width: Int, height: Int)] = resolutions.compactMap { r in
            guard let url = (r["url"] as? String).flatMap(URL.init(string:)), url.scheme == "https",
                  let width = (r["width"] as? NSNumber)?.intValue, let height = (r["height"] as? NSNumber)?.intValue,
                  width > 0, height > 0 else { return nil }
            return (url, width, height)
        }
        let sharp = usable.filter { min($0.width, $0.height) >= minimum }
        return (sharp.min { $0.width * $0.height < $1.width * $1.height }
            ?? usable.max { $0.width * $0.height < $1.width * $1.height })?.url
    }
}

/// The personal feed: news for the stocks on the watchlist, merged and de-duplicated.
@MainActor
@Observable
final class FeedModel {
    /// The feed makes two requests per symbol, so it stays short of Yahoo's rate limits.
    static let maxSymbols = 12
    static let lifetime: TimeInterval = 30 * 60
    private nonisolated static let parallel = 3

    var items: [FeedItem] = []
    var symbols: [String] = []
    var totalSymbols = 0
    var failedSymbols: [String] = []
    var isLoading = false
    private var loadedKey: String?
    private var loadedAt: Date?
    /// Counts loads, so a slower, older one cannot overwrite a newer one.
    private var generation = 0

    func load(_ watched: [String], force: Bool = false) async {
        var seen = Set<String>()
        let all = watched.map { $0.uppercased() }.filter { !$0.isEmpty && seen.insert($0).inserted }
        let wanted = Array(all.prefix(Self.maxSymbols))
        let key = wanted.sorted().joined(separator: ",")
        if !force, key == loadedKey, let loadedAt, Date.now.timeIntervalSince(loadedAt) < Self.lifetime { return }
        generation += 1
        let mine = generation
        isLoading = true
        defer { if mine == generation { isLoading = false } }
        symbols = wanted
        totalSymbols = all.count
        guard !wanted.isEmpty else {
            items = []
            failedSymbols = []
            loadedKey = key
            return
        }
        let (merged, failed) = await Self.fetch(wanted)
        if Task.isCancelled || mine != generation { return }
        failedSymbols = failed
        // A total failure keeps the stories already on screen.
        if merged.isEmpty, failed.count == wanted.count, key == loadedKey { return }
        items = merged
        loadedKey = key
        loadedAt = failed.count == wanted.count ? nil : .now
    }

    /// One fetch per symbol, a few at a time; a symbol that fails does not hide the others.
    private nonisolated static func fetch(_ symbols: [String]) async -> (items: [FeedItem], failed: [String]) {
        let client = YahooClient()
        var found: [String: [FeedItem]] = [:]
        var failed: [String] = []
        await withTaskGroup(of: (String, [FeedItem]?).self) { group in
            var next = 0
            func add() {
                guard next < symbols.count else { return }
                let symbol = symbols[next]
                next += 1
                group.addTask { (symbol, try? await client.feedNews(symbol)) }
            }
            for _ in 0..<parallel { add() }
            for await (symbol, items) in group {
                if let items { found[symbol] = items } else { failed.append(symbol) }
                add()
            }
        }
        // Merge in watchlist order so the result does not depend on which request finished first.
        let merged = FeedDedupe.merge(symbols.flatMap { found[$0] ?? [] })
        var ids = Set<String>()
        return (merged.filter { ids.insert($0.id).inserted }, symbols.filter(failed.contains))
    }
}
