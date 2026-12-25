import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// HTTP layer: browser-shaped page requests, web-app-shaped API
/// requests, anonymous cookie jar, per-route cooldowns.
///
/// The header split matters: sending X-IG-App-ID on a page URL
/// makes Instagram answer with an empty JS shell; page requests
/// must look like a browser navigation. Ported from net.dart.

let igUserAgent =
    "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 "
    + "(KHTML, like Gecko) Chrome/131.0.0.0 Safari/537.36"

private let clientHints: [String: String] = [
    "sec-ch-ua": "\"Google Chrome\";v=\"131\", \"Chromium\";v=\"131\", \"Not_A Brand\";v=\"24\"",
    "sec-ch-ua-mobile": "?0",
    "sec-ch-ua-platform": "\"Windows\"",
]

let igAppId = "936619743392459"
let maxPageBytes = 8 * 1024 * 1024

func hostIs(_ host: String, _ domain: String) -> Bool {
    host == domain || host.hasSuffix("." + domain)
}

func isCdnUrl(_ url: String) -> Bool {
    let host = URL(string: url)?.host ?? ""
    return hostIs(host, "fbcdn.net") || hostIs(host, "cdninstagram.com")
}

final class Router {
    private let session: URLSession
    private let lock = NSLock()
    /// Anonymous cookies (csrftoken, mid, ig_did, ...) by name.
    private var cookies: [String: String] = [:]
    private var cooldownUntil: [String: Date] = [:]
    /// A 429 pauses all Instagram routes, not just the one that happened
    /// to observe it. Switching accounts never clears this network-wide
    /// backoff because the limit may be IP/device scoped.
    private var globalCooldownUntil: Date = .distantPast
    private var stats: [String: (ok: Int, fail: Int)] = [:]
    private(set) var lastUrl: String = ""
    /// Identity the anonymous jar/cooldowns belong to; reset on switch.
    private var identityId: String?

    init(timeout: TimeInterval = 15) {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = timeout
        config.timeoutIntervalForResource = timeout * 2
        config.httpShouldSetCookies = false
        config.httpCookieAcceptPolicy = .never
        config.urlCache = nil
        session = URLSession(configuration: config)
        identityId = AccountStore.shared.sessionSnapshot().id
    }

    var csrf: String? {
        if let account = AccountStore.shared.sessionSnapshot().cookies["csrftoken"] {
            return account
        }
        lock.lock(); defer { lock.unlock() }
        return cookies["csrftoken"]
    }

    /// Last HTTP status seen, for honest error messages.
    private(set) var lastStatus: Int = 0

    /// Drop the anonymous jar + cooldowns (stale/poisoned cookies
    /// are the usual cause of "Could not open" on every profile).
    func resetAnonymous() {
        lock.lock()
        cookies = [:]
        cooldownUntil = [:]
        lock.unlock()
    }

    func cooling(_ route: String) -> Bool {
        lock.lock(); defer { lock.unlock() }
        let now = Date()
        return globalCooldownUntil > now || (cooldownUntil[route] ?? .distantPast) > now
    }

    func mark(_ route: String, _ success: Bool) {
        lock.lock(); defer { lock.unlock() }
        var s = stats[route] ?? (ok: 0, fail: 0)
        if success { s.ok += 1 } else { s.fail += 1 }
        stats[route] = s
    }

    private func score(_ route: String) -> Int {
        let s = stats[route] ?? (ok: 0, fail: 0)
        return s.ok * 2 - s.fail
    }

    func order(_ routes: [String]) -> [String] {
        lock.lock(); defer { lock.unlock() }
        let now = Date()
        guard globalCooldownUntil <= now else { return [] }
        return routes
            .filter { (cooldownUntil[$0] ?? .distantPast) <= now }
            .sorted { score($0) > score($1) }
    }

    private func headers(kind: String, referer: String) -> [String: String] {
        if kind == "page" {
            var h: [String: String] = [
                "User-Agent": igUserAgent,
                "Accept": "text/html,application/xhtml+xml,application/xml;q=0.9,image/avif,image/webp,*/*;q=0.8",
                "Accept-Language": "en-US,en;q=0.9",
                "Upgrade-Insecure-Requests": "1",
                "Sec-Fetch-Dest": "document",
                "Sec-Fetch-Mode": "navigate",
                "Sec-Fetch-Site": "none",
                "Sec-Fetch-User": "?1",
            ]
            h.merge(clientHints) { _, new in new }
            return h
        }
        var h: [String: String] = [
            "User-Agent": igUserAgent,
            "Accept": "*/*",
            "Accept-Language": "en-US,en;q=0.9",
            "Referer": referer,
            "X-IG-App-ID": igAppId,
            "X-ASBD-ID": "359341",
            "X-Requested-With": "XMLHttpRequest",
            "Sec-Fetch-Dest": "empty",
            "Sec-Fetch-Mode": "cors",
            "Sec-Fetch-Site": "same-origin",
        ]
        h.merge(clientHints) { _, new in new }
        return h
    }

    private func absorbCookies(_ response: HTTPURLResponse, url: URL) {
        guard let host = url.host, hostIs(host, "instagram.com") else { return }
        guard let raw = response.value(forHTTPHeaderField: "Set-Cookie") else { return }
        // Multiple cookies are comma-joined; split on ", " before a name=.
        let parts = raw.components(
            separatedBy: try! NSRegularExpression(pattern: ",\\s*(?=[A-Za-z0-9_]+=)"))
        lock.lock(); defer { lock.unlock() }
        for part in parts {
            let first = part.split(separator: ";").first.map(String.init) ?? ""
            let trimmed = first.trimmingCharacters(in: .whitespaces)
            if let eq = trimmed.firstIndex(of: "="), eq > trimmed.startIndex {
                let name = String(trimmed[..<eq])
                let value = String(trimmed[trimmed.index(after: eq)...])
                // Never let a logged-in response poison the
                // anonymous jar: a stale sessionid here makes
                // every later anonymous request fail as an
                // invalid session ("Could not open @...").
                if ["sessionid", "ds_user_id", "rur"].contains(name) {
                    continue
                }
                if value.isEmpty {
                    cookies.removeValue(forKey: name)
                } else {
                    cookies[name] = value
                }
            }
        }
    }

    /// Fetch [url]. [kind] is "page" (navigation-shaped) or "api".
    /// Throws RouteClosed on 401/403/429 and login-wall redirects.
    func fetch(
        _ route: String,
        _ urlString: String,
        kind: String = "api",
        referer: String = "https://www.instagram.com/",
        form: [String: String]? = nil,
        extraHeaders: [String: String] = [:],
        anonymous: Bool = false
    ) async throws -> String {
        if cooling(route) { throw RouteClosed(route: route, status: 429) }
        guard let url = URL(string: urlString) else {
            throw IgdlError("\(route): bad url")
        }
        var request = URLRequest(url: url)
        var allHeaders = headers(kind: kind, referer: referer)
        allHeaders.merge(extraHeaders) { _, new in new }
        if let host = url.host, hostIs(host, "instagram.com") {
            // Optional saved account: its session cookies win over
            // the anonymous jar. Anonymous stays the default.
            // Some surfaces (profile SSR) only carry the user
            // blob logged-out; logged-in HTML breaks the parser.
            // Those callers pass anonymous: true.
            let accountSnapshot = AccountStore.shared.sessionSnapshot()
            let account = anonymous ? [:] : accountSnapshot.cookies
            lock.lock()
            if identityId != accountSnapshot.id {
                identityId = accountSnapshot.id
                cookies = [:]
                cooldownUntil = [:]
            }
            var jar = cookies
            lock.unlock()
            jar.merge(account) { _, new in new }
            if !jar.isEmpty {
                allHeaders["Cookie"] =
                    jar.map { "\($0.key)=\($0.value)" }.joined(separator: "; ")
            }
        }
        for (k, v) in allHeaders { request.setValue(v, forHTTPHeaderField: k) }
        if let form {
            request.httpMethod = "POST"
            request.httpBody = form
                .map { "\(Self.formEncode($0.key))=\(Self.formEncode($0.value))" }
                .joined(separator: "&")
                .data(using: .utf8)
        }

        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await session.data(for: request)
        } catch {
            mark(route, false)
            throw IgdlError("\(route): network error")
        }
        guard let http = response as? HTTPURLResponse else {
            mark(route, false)
            throw IgdlError("\(route): network error")
        }
        absorbCookies(http, url: url)
        let finalUrl = http.url?.absoluteString ?? urlString
        lock.lock(); lastUrl = finalUrl; lastStatus = http.statusCode; lock.unlock()

        if [401, 403, 429].contains(http.statusCode) {
            let wait: TimeInterval = http.statusCode == 429 ? 600 : 1800
            lock.lock()
            cooldownUntil[route] = Date().addingTimeInterval(wait)
            if http.statusCode == 429 {
                globalCooldownUntil = max(globalCooldownUntil,
                                          Date().addingTimeInterval(wait))
            }
            lock.unlock()
            if http.statusCode == 401,
               AccountStore.shared.noteFailure(status: 401) {
                lock.lock(); cooldownUntil = [:]; lock.unlock()
            }
            throw RouteClosed(route: route, status: http.statusCode)
        }
        if http.statusCode >= 400 {
            mark(route, false)
            throw IgdlError("\(route): HTTP \(http.statusCode)")
        }
        if finalUrl.contains("/accounts/login") && route != "handshake" {
            lock.lock()
            cooldownUntil[route] = Date().addingTimeInterval(600)
            lock.unlock()
            if AccountStore.shared.noteFailure(status: 401) {
                lock.lock(); cooldownUntil = [:]; lock.unlock()
            }
            throw RouteClosed(route: route, status: 401)
        }
        AccountStore.shared.noteSuccess()
        if data.count > maxPageBytes {
            mark(route, false)
            throw IgdlError("\(route): response too large")
        }
        return String(decoding: data, as: UTF8.self)
    }

    static func formEncode(_ s: String) -> String {
        var allowed = CharacterSet.alphanumerics
        allowed.insert(charactersIn: "-._~")
        return s.addingPercentEncoding(withAllowedCharacters: allowed) ?? s
    }
}

extension String {
    /// Split by regex matches (Foundation has no direct equivalent).
    func components(separatedBy regex: NSRegularExpression) -> [String] {
        let ns = self as NSString
        var parts: [String] = []
        var last = 0
        for match in regex.matches(in: self, range: NSRange(location: 0, length: ns.length)) {
            parts.append(ns.substring(with: NSRange(location: last,
                                                     length: match.range.location - last)))
            last = match.range.location + match.range.length
        }
        parts.append(ns.substring(from: last))
        return parts
    }

    func regexMatches(_ pattern: String,
                      options: NSRegularExpression.Options = []) -> [NSTextCheckingResult] {
        guard let re = try? NSRegularExpression(pattern: pattern, options: options)
        else { return [] }
        return re.matches(in: self, range: NSRange(location: 0, length: (self as NSString).length))
    }

    func firstRegexMatch(_ pattern: String,
                         options: NSRegularExpression.Options = []) -> NSTextCheckingResult? {
        regexMatches(pattern, options: options).first
    }

    func group(_ match: NSTextCheckingResult, _ index: Int) -> String? {
        guard index < match.numberOfRanges else { return nil }
        let range = match.range(at: index)
        guard range.location != NSNotFound else { return nil }
        return (self as NSString).substring(with: range)
    }

    var occurrences: (String) -> Int {
        { needle in
            guard !needle.isEmpty else { return 0 }
            return components(separatedBy: needle).count - 1
        }
    }
}
