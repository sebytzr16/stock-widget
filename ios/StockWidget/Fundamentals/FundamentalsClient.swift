import Foundation

enum FundamentalsFailure: Error, Equatable {
    /// Yahoo refused the cookie, the crumb or the request itself.
    case unavailable(status: Int?)
    case notFound
    case rateLimited
    case parse
}

/// Yahoo's cookie-gated v10 quoteSummary. A plain GET to fc.yahoo.com collects the cookies (its
/// 404 is the normal answer), the crumb comes from getcrumb with those cookies, and the pair is
/// kept in memory for an hour. One 401/403 fetches a fresh pair and retries once.
actor FundamentalsClient {
    static let shared = FundamentalsClient()

    struct Credentials: Equatable {
        let cookie: String
        let crumb: String
        let fetchedAt: Date
    }

    struct Response {
        let code: Int
        let body: Data
        let retryAfter: String?
        /// "name=value" pairs from every Set-Cookie header, redirects included.
        var cookies: [String]
    }

    static let cookieURL = "https://fc.yahoo.com"
    static let crumbURL = "https://query2.finance.yahoo.com/v1/test/getcrumb"
    private static let summaryHost = "https://query1.finance.yahoo.com/"
    private static let allowedHosts: Set = ["fc.yahoo.com", "query1.finance.yahoo.com", "query2.finance.yahoo.com"]
    private static let credentialLifetime: TimeInterval = 3600
    private static let maxRedirects = 2

    /// Cookies and redirects are handled by hand here, so the session keeps and follows nothing.
    private let session: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 15
        config.httpShouldSetCookies = false
        config.httpCookieAcceptPolicy = .never
        config.httpCookieStorage = nil
        config.urlCache = nil
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        // getcrumb answers plain text and refuses (406) an Accept header that excludes it.
        config.httpAdditionalHeaders = ["User-Agent": YahooClient.userAgent, "Accept": "application/json, */*"]
        return URLSession(configuration: config)
    }()

    private var cached: Credentials?
    private var pending: Task<Credentials?, Error>?
    private var cooldownUntil = Date.distantPast

    func fundamentals(_ symbol: String) async throws -> FundamentalsSnapshot {
        guard let credentials = try await credentials() else { throw FundamentalsFailure.unavailable(status: nil) }
        var response = try await quoteSummary(symbol, credentials)
        if response.code == 401 || response.code == 403 {
            guard let fresh = try await refresh(rejected: credentials) else {
                throw FundamentalsFailure.unavailable(status: response.code)
            }
            response = try await quoteSummary(symbol, fresh)
        }
        switch response.code {
        case 200..<300:
            guard let parsed = FundamentalsParser.parse(response.body, symbol: symbol) else { throw FundamentalsFailure.parse }
            return parsed
        case 404: throw FundamentalsFailure.notFound
        case 429, 503: throw FundamentalsFailure.rateLimited
        default: throw FundamentalsFailure.unavailable(status: response.code)
        }
    }

    /// The cached pair, fetching one when it is missing or older than an hour; nil when Yahoo refuses.
    func credentials() async throws -> Credentials? {
        if let cached, Date().timeIntervalSince(cached.fetchedAt) < Self.credentialLifetime { return cached }
        return try await fetchCredentials()
    }

    /// A fresh pair after a 401/403. If another request already replaced the rejected pair, that one is used.
    private func refresh(rejected: Credentials) async throws -> Credentials? {
        if let cached, cached != rejected { return cached }
        cached = nil
        return try await fetchCredentials()
    }

    /// Concurrent callers share one cookie and crumb round trip.
    private func fetchCredentials() async throws -> Credentials? {
        if let pending { return try await pending.value }
        let task = Task { try await self.requestCredentials() }
        pending = task
        defer { pending = nil }
        let fresh = try await task.value
        cached = fresh
        return fresh
    }

    private func requestCredentials() async throws -> Credentials? {
        let cookie = try await send(Self.cookieURL, cookie: nil).cookies.joined(separator: "; ")
        guard !cookie.isEmpty else { return nil }
        let response = try await send(Self.crumbURL, cookie: cookie)
        guard (200..<300).contains(response.code) else { return nil }
        let crumb = String(decoding: response.body, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        // A real crumb is a short token; anything longer is an error page.
        guard !crumb.isEmpty, crumb.count <= 64 else { return nil }
        return Credentials(cookie: cookie, crumb: crumb, fetchedAt: Date())
    }

    private func quoteSummary(_ symbol: String, _ credentials: Credentials) async throws -> Response {
        let url = Self.summaryHost + "v10/finance/quoteSummary/\(Self.encode(symbol))" +
            "?modules=\(FundamentalsParser.modules)&crumb=\(Self.encode(credentials.crumb))"
        return try await send(url, cookie: credentials.cookie)
    }

    /// A GET that returns any HTTP status to the caller. Redirects are followed by hand, at most
    /// two and only to the allowed hosts, collecting the cookies set along the way.
    private func send(_ initial: String, cookie: String?) async throws -> Response {
        guard Date() >= cooldownUntil else { throw FundamentalsFailure.rateLimited }
        var address = initial
        var cookies: [String] = []
        for hop in 0...Self.maxRedirects {
            guard let url = Self.allowedURL(address) else { throw URLError(.badURL) }
            var request = URLRequest(url: url)
            request.httpShouldHandleCookies = false
            if let cookie { request.setValue(cookie, forHTTPHeaderField: "Cookie") }
            let (data, raw) = try await session.data(for: request, delegate: FundamentalsRedirectBlocker.shared)
            guard let http = raw as? HTTPURLResponse else { throw URLError(.badServerResponse) }
            cookies += Self.cookiePairs(http, url: url)
            if http.statusCode == 429 || http.statusCode == 503 {
                cooldownUntil = Date().addingTimeInterval(Self.cooldown(retryAfter: http.value(forHTTPHeaderField: "Retry-After")))
            }
            guard [301, 302, 303, 307, 308].contains(http.statusCode) else {
                return Response(code: http.statusCode, body: data,
                                retryAfter: http.value(forHTTPHeaderField: "Retry-After"), cookies: cookies)
            }
            guard hop < Self.maxRedirects, let location = http.value(forHTTPHeaderField: "Location"),
                  let next = URL(string: location, relativeTo: url) else { throw URLError(.httpTooManyRedirects) }
            address = next.absoluteString
        }
        throw URLError(.httpTooManyRedirects)
    }

    /// Only https to Yahoo's cookie host and its two query hosts, on the default port, without user info.
    static func allowedURL(_ address: String) -> URL? {
        guard let parts = URLComponents(string: address), parts.scheme?.lowercased() == "https",
              let host = parts.host?.lowercased(), allowedHosts.contains(host),
              parts.user == nil, parts.password == nil, parts.port == nil || parts.port == 443 else { return nil }
        return parts.url
    }

    /// The "name=value" start of each Set-Cookie header; the attributes are not ours to keep.
    private static func cookiePairs(_ response: HTTPURLResponse, url: URL) -> [String] {
        var fields: [String: String] = [:]
        for (key, value) in response.allHeaderFields {
            if let key = key as? String, let value = value as? String { fields[key] = value }
        }
        // Foundation joins repeated Set-Cookie headers with commas, which also appear inside
        // Expires dates; HTTPCookie knows how to split them again.
        let parsed = HTTPCookie.cookies(withResponseHeaderFields: fields, for: url).map { "\($0.name)=\($0.value)" }
        if !parsed.isEmpty { return parsed }
        guard let header = response.value(forHTTPHeaderField: "Set-Cookie") else { return [] }
        let first = header.prefix { $0 != ";" }.trimmingCharacters(in: .whitespaces)
        return first.contains("=") ? [first] : []
    }

    /// How long to stay quiet after a 429/503: Retry-After in seconds when Yahoo sends it, at
    /// least 30 seconds and at most 10 minutes.
    private static func cooldown(retryAfter: String?) -> TimeInterval {
        let asked = retryAfter.flatMap { TimeInterval($0.trimmingCharacters(in: .whitespaces)) } ?? 0
        return min(max(asked, 30), 600)
    }

    private static func encode(_ s: String) -> String {
        var allowed = CharacterSet.alphanumerics
        allowed.insert(charactersIn: "-._~")
        return s.addingPercentEncoding(withAllowedCharacters: allowed) ?? s
    }
}

/// Stops URLSession from following redirects, so each hop can be checked against the allow-list.
private final class FundamentalsRedirectBlocker: NSObject, URLSessionTaskDelegate {
    static let shared = FundamentalsRedirectBlocker()

    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}
