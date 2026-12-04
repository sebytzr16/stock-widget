import Foundation

/// Keyless Yahoo Finance endpoints, ported from the Android app's YahooClient/YahooParser.
struct YahooClient {
    enum Failure: LocalizedError {
        case http(Int), noData(String)
        var errorDescription: String? {
            switch self {
            case .http(429): "Yahoo Finance is temporarily rate limiting requests"
            case .http(let code): "HTTP \(code)"
            case .noData(let message): message
            }
        }
    }

    private static let hosts = ["https://query1.finance.yahoo.com/", "https://query2.finance.yahoo.com/"]
    static let userAgent = "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 " +
        "(KHTML, like Gecko) Chrome/124.0 Safari/537.36"

    static let session: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 15
        config.httpAdditionalHeaders = ["User-Agent": userAgent, "Accept": "application/json, */*"]
        return URLSession(configuration: config)
    }()

    func quote(_ symbol: String, range: ChartRange = .day) async throws -> Quote {
        let q = range.query
        let json = try await get("v8/finance/chart/\(enc(symbol))?range=\(q.range)&interval=\(q.interval)&includePrePost=false")
        return try Self.parseChart(json, range: range)
    }

    /// Quotes for several symbols at once; symbols that fail are left out.
    func quotes(_ symbols: [String]) async -> [String: Quote] {
        await withTaskGroup(of: (String, Quote?).self) { group in
            for symbol in symbols {
                group.addTask { (symbol, try? await quote(symbol)) }
            }
            var found: [String: Quote] = [:]
            for await (symbol, quote) in group { found[symbol] = quote }
            return found
        }
    }

    func search(_ query: String) async throws -> [SearchResult] {
        let json = try await get("v1/finance/search?q=\(enc(query))&quotesCount=12&newsCount=0&listsCount=0")
        let allowed: Set = ["EQUITY", "ETF", "INDEX", "MUTUALFUND", "CURRENCY", "CRYPTOCURRENCY", "FUTURE"]
        return (json["quotes"] as? [[String: Any]] ?? []).compactMap { o in
            guard let symbol = o["symbol"] as? String, let type = o["quoteType"] as? String, allowed.contains(type) else { return nil }
            let name = (o["longname"] as? String) ?? (o["shortname"] as? String) ?? symbol
            return SearchResult(symbol: symbol, name: name, exchange: o["exchDisp"] as? String ?? "", type: type)
        }
    }

    func news(_ symbol: String) async throws -> [NewsItem] {
        let json = try await get("v1/finance/search?q=\(enc(symbol))&quotesCount=0&newsCount=8&listsCount=0")
        return (json["news"] as? [[String: Any]] ?? []).compactMap { o in
            guard let title = o["title"] as? String, let link = (o["link"] as? String).flatMap(URL.init(string:)),
                  link.scheme == "https" else { return nil }
            let time = (o["providerPublishTime"] as? NSNumber)?.doubleValue ?? 0
            return NewsItem(id: o["uuid"] as? String ?? link.absoluteString, title: title,
                            publisher: o["publisher"] as? String ?? "", link: link,
                            time: Date(timeIntervalSince1970: time))
        }
    }

    func get(_ path: String) async throws -> [String: Any] {
        var last: Error = Failure.noData("No data")
        for host in Self.hosts {
            guard let url = URL(string: host + path) else { continue }
            do {
                let (data, response) = try await Self.session.data(from: url)
                let code = (response as? HTTPURLResponse)?.statusCode ?? 0
                guard (200..<300).contains(code) else {
                    last = Failure.http(code)
                    if code == 404 || code == 429 { break }
                    continue
                }
                guard let json = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
                    throw Failure.noData("No data")
                }
                return json
            } catch let error as CancellationError {
                throw error
            } catch {
                last = error
            }
        }
        throw last
    }

    func enc(_ s: String) -> String {
        var allowed = CharacterSet.alphanumerics
        allowed.insert(charactersIn: "-._~")
        return s.addingPercentEncoding(withAllowedCharacters: allowed) ?? s
    }

    static func parseChart(_ json: [String: Any], range: ChartRange) throws -> Quote {
        let chart = json["chart"] as? [String: Any]
        guard let result = (chart?["result"] as? [[String: Any]])?.first else {
            let description = (chart?["error"] as? [String: Any])?["description"] as? String
            throw Failure.noData(description ?? "No data")
        }
        let meta = result["meta"] as? [String: Any] ?? [:]
        func num(_ key: String) -> Double? {
            guard let n = meta[key] as? NSNumber else { return nil }
            let d = n.doubleValue
            return d.isFinite ? d : nil
        }
        let times = result["timestamp"] as? [NSNumber] ?? []
        let quoteBlock = ((result["indicators"] as? [String: Any])?["quote"] as? [[String: Any]])?.first
        let closes = quoteBlock?["close"] as? [Any] ?? []
        func column(_ key: String) -> [Any] { quoteBlock?[key] as? [Any] ?? [] }
        let opens = column("open"), highs = column("high"), lows = column("low"), volumes = column("volume")
        func value(_ values: [Any], _ i: Int) -> Double? {
            guard i < values.count, let d = (values[i] as? NSNumber)?.doubleValue, d.isFinite else { return nil }
            return d
        }
        var points: [PricePoint] = []
        for (i, t) in times.enumerated() {
            guard let close = value(closes, i) else { continue }
            points.append(PricePoint(time: Date(timeIntervalSince1970: t.doubleValue), close: close,
                                     open: value(opens, i), high: value(highs, i), low: value(lows, i),
                                     volume: value(volumes, i)))
        }
        let symbol = meta["symbol"] as? String ?? ""
        // Only the 1-day chart carries the true previous close; longer ranges compare to the range start.
        let previous = range == .day ? (num("previousClose") ?? num("chartPreviousClose")) : num("chartPreviousClose")
        return Quote(
            symbol: symbol,
            name: (meta["longName"] as? String) ?? (meta["shortName"] as? String) ?? symbol,
            currency: meta["currency"] as? String ?? "",
            exchange: (meta["fullExchangeName"] as? String) ?? (meta["exchangeName"] as? String) ?? "",
            price: num("regularMarketPrice"),
            previousClose: previous,
            open: num("regularMarketOpen") ?? points.first?.close,
            dayHigh: num("regularMarketDayHigh"),
            dayLow: num("regularMarketDayLow"),
            volume: num("regularMarketVolume").flatMap { $0 == 0 && symbol.hasPrefix("^") ? nil : $0 },
            yearHigh: num("fiftyTwoWeekHigh"),
            yearLow: num("fiftyTwoWeekLow"),
            points: points
        )
    }
}
