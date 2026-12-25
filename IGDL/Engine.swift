import Foundation

/// Post/reel surfaces and the parallel race between them.
/// Ported from surfaces.dart: polaris_page, graphql (harvested +
/// known doc_ids), embed, media_api, savefrom, interapi, indown,
/// snapsave, og_meta (last resort only).

final class Engine {
    let router = Router()
    private let lock = NSLock()
    /// Harvested Relay queries: name -> (docId, variables).
    private(set) var harvested: [String: (String, [String: Any])] = [:]
    private(set) var lsd: String = ""
    private var handshakeTask: Task<Void, Never>?
    func harvestedSnapshot() -> [String: (String, [String: Any])] {
        lock.lock(); defer { lock.unlock() }
        return harvested
    }

    // MARK: - Session

    private func parseLsd(_ page: String) -> String {
        for pattern in [
            "\"LSD\"\\s*,\\s*\\[\\]\\s*,\\s*\\{\"token\"\\s*:\\s*\"([^\"]+)\"",
            "name=\"lsd\"\\s+value=\"([^\"]+)\"",
            "\"lsd\"\\s*:\\s*\"([A-Za-z0-9_-]{8,})\"",
        ] {
            if let m = page.firstRegexMatch(pattern), let g = page.group(m, 1) {
                return g
            }
        }
        return ""
    }

    func harvestPreloaders(_ page: String) {
        let pattern = "\"queryID\"\\s*:\\s*\"(\\d+)\"\\s*,\\s*\"variables\"\\s*:\\s*"
        let ns = page as NSString
        for m in page.regexMatches(pattern) {
            guard let docId = page.group(m, 1) else { continue }
            var i = m.range.location + m.range.length
            guard i < ns.length, ns.substring(with: NSRange(location: i, length: 1)) == "{"
            else { continue }
            var depth = 0
            var inString = false
            var escaped = false
            let start = i
            while i < ns.length {
                let ch = ns.substring(with: NSRange(location: i, length: 1))
                if escaped {
                    escaped = false
                } else if ch == "\\" {
                    escaped = true
                } else if ch == "\"" {
                    inString.toggle()
                } else if !inString && ch == "{" {
                    depth += 1
                } else if !inString && ch == "}" {
                    depth -= 1
                    if depth == 0 { i += 1; break }
                }
                i += 1
            }
            let varsText = ns.substring(with: NSRange(location: start, length: i - start))
            guard let data = varsText.data(using: .utf8),
                  let variables = (try? JSONSerialization.jsonObject(with: data))
                    as? [String: Any] else { continue }
            let tailLen = min(2000, ns.length - i)
            guard tailLen > 0 else { continue }
            let tail = ns.substring(with: NSRange(location: i, length: tailLen))
            if let nm = tail.firstRegexMatch("\"queryName\"\\s*:\\s*\"([^\"]+)\""),
               let name = tail.group(nm, 1) {
                lock.lock()
                harvested[name] = (docId, variables)
                lock.unlock()
            }
        }
        lock.lock()
        if lsd.isEmpty { lsd = parseLsd(page) }
        lock.unlock()
    }

    func ensureSession() async {
        lock.lock()
        if !lsd.isEmpty {
            lock.unlock()
            return
        }
        let task: Task<Void, Never>
        if let existing = handshakeTask {
            task = existing
        } else {
            let created = Task { [weak self] in
                guard let self else { return }
                if let page = try? await self.router.fetch(
                    "handshake", "https://www.instagram.com/", kind: "page") {
                    self.harvestPreloaders(page)
                }
                self.lock.lock()
                self.handshakeTask = nil
                self.lock.unlock()
            }
            handshakeTask = created
            task = created
        }
        lock.unlock()
        await task.value
    }

    func graphqlPost(
        _ route: String, _ endpoint: String, _ docId: String,
        _ friendlyName: String, _ variables: [String: Any],
        referer: String = "https://www.instagram.com/"
    ) async throws -> [String: Any] {
        await ensureSession()
        lock.lock()
        let token = lsd
        lock.unlock()
        guard !token.isEmpty else {
            throw IgdlError("Instagram session could not be initialized. Try again.")
        }
        let varsData = (try? JSONSerialization.data(withJSONObject: variables)) ?? Data()
        let form: [String: String] = [
            "av": "0",
            "__user": "0",
            "__a": "1",
            "__req": "1",
            "dpr": "1",
            "lsd": token,
            "jazoest": "2\(token.unicodeScalars.reduce(0) { $0 + Int($1.value) })",
            "fb_api_caller_class": "RelayModern",
            "fb_api_req_friendly_name": friendlyName,
            "variables": String(decoding: varsData, as: UTF8.self),
            "server_timestamps": "true",
            "doc_id": docId,
        ]
        var headers = [
            "Content-Type": "application/x-www-form-urlencoded",
            "X-FB-LSD": token,
        ]
        if let csrf = router.csrf { headers["X-CSRFToken"] = csrf }
        var raw = try await router.fetch(
            route, "https://www.instagram.com\(endpoint)",
            referer: referer, form: form, extraHeaders: headers)
        if raw.trimmingCharacters(in: .whitespaces).hasPrefix("<") { return [:] }
        if raw.hasPrefix("for (;;);") { raw = String(raw.dropFirst(9)) }
        guard let data = raw.data(using: .utf8),
              let parsed = (try? JSONSerialization.jsonObject(with: data))
                as? [String: Any] else { return [:] }
        if let errors = jArr(parsed["errors"]), !errors.isEmpty,
           parsed["data"] == nil {
            let messages = errors.compactMap { jDict($0) }
                .map { jStr($0["message"]) }.prefix(3).joined(separator: "; ")
            throw IgdlError("\(route): GraphQL errors: \(messages)")
        }
        return parsed
    }

    // MARK: - Surfaces

    private func polarisPage(_ shortcode: String, hint: MediaCategory,
                             context: ResolveContext) async throws -> [MediaItem] {
        for path in ["/p/\(shortcode)/", "/reel/\(shortcode)/"] {
            let page = try await router.fetch(
                "polaris_page", "https://www.instagram.com\(path)", kind: "page")
            harvestPreloaders(page)
            context.noteExpected(expectedCarouselCount(page))
            let items = itemsFromHtml(page, route: "polaris_page",
                                      targetCode: shortcode, hint: hint)
            if items.isEmpty
                && !page.contains("if_not_gated_logged_out")
                && (page.contains("ruling") || page.contains("gated")) {
                context.markGated()
            }
            if !items.isEmpty { return items }
        }
        return []
    }

    private func graphqlSurface(_ shortcode: String, hint: MediaCategory) async throws -> [MediaItem] {
        var attempts: [(String, String, String, [String: Any])] = []
        let mediaId = shortcodeToMediaId(shortcode)
        // Harvested variables belong to the page they were taken
        // from — replaying them verbatim asks Instagram for the
        // PREVIOUS post (the preview stale-by-one bug). Retarget
        // media_id/shortcode to this request, or skip the attempt.
        for (name, value) in harvestedSnapshot() where name.contains("PostRoot") {
            var variables = value.1
            var retargeted = false
            if variables["media_id"] != nil {
                variables["media_id"] = mediaId; retargeted = true
            }
            if variables["shortcode"] != nil {
                variables["shortcode"] = shortcode; retargeted = true
            }
            guard retargeted else { continue }
            let endpoint = name.contains("LoggedOut") ? "/api/graphql" : "/graphql/query"
            attempts.append((endpoint, value.0, name, variables))
        }
        attempts.append(("/api/graphql", "28309390568695038",
                         "PolarisLoggedOutDesktopWWWPostRootContentQuery",
                         ["media_id": mediaId]))
        attempts.append(("/api/graphql", "27130156389949648",
                         "PolarisLoggedOutDesktopWWWPostRootContentQuery",
                         ["media_id": mediaId]))
        attempts.append(("/graphql/query", "28210188581965596",
                         "PolarisPostRootQuery",
                         ["shortcode": shortcode,
                          "__relay_internal__pv__PolarisMultiCaptionCarouselEnabledrelayprovider": false,
                          "__relay_internal__pv__PolarisShortDramaEnabledrelayprovider": false,
                          "__relay_internal__pv__PolarisAIGMMediaWebLabelEnabledrelayprovider": false]))
        var seenAttempts = Set<String>()
        for (endpoint, docId, name, variables) in attempts {
            let varsData = (try? JSONSerialization.data(
                withJSONObject: variables, options: [.sortedKeys])) ?? Data()
            let signature = "\(endpoint)|\(docId)|\(name)|\(String(decoding: varsData, as: UTF8.self))"
            if !seenAttempts.insert(signature).inserted { continue }
            do {
                let data = try await graphqlPost(
                    "graphql", endpoint, docId, name, variables,
                    referer: "https://www.instagram.com/p/\(shortcode)/")
                var items: [MediaItem] = []
                var seen = Set<String>()
                collectMedia(data["data"] ?? data, into: &items,
                             seen: &seen, route: "graphql", hint: hint)
                items.removeAll {
                    !$0.shortcode.isEmpty && $0.shortcode != shortcode
                }
                if !items.isEmpty { return items }
            } catch let e as RouteClosed {
                if e.status == 429 { break }
            } catch {
                continue
            }
        }
        return []
    }

    private func embed(_ shortcode: String, captioned: Bool, hint: MediaCategory,
                       context: ResolveContext) async throws -> [MediaItem] {
        let route = captioned ? "embed_captioned" : "embed"
        let page = try await router.fetch(
            route,
            "https://www.instagram.com/p/\(shortcode)/embed/\(captioned ? "captioned/" : "")",
            kind: "page")
        context.noteExpected(expectedCarouselCount(page))
        return itemsFromHtml(page, route: route, targetCode: shortcode, hint: hint)
    }

    private func mediaApi(_ shortcode: String, hint: MediaCategory) async throws -> [MediaItem] {
        let mediaId = shortcodeToMediaId(shortcode)
        let raw = try await router.fetch(
            "media_api", "https://i.instagram.com/api/v1/media/\(mediaId)/info/")
        guard let data = raw.data(using: .utf8),
              let parsed = try? JSONSerialization.jsonObject(with: data)
        else { return [] }
        var items: [MediaItem] = []
        var seen = Set<String>()
        collectMedia(jDict(parsed)?["items"] ?? parsed, into: &items,
                     seen: &seen, route: "media_api", hint: hint)
        return items
    }

    private func savefrom(_ shortcode: String, hint: MediaCategory) async throws -> [MediaItem] {
        let postUrl = "https://www.instagram.com/p/\(shortcode)/"
        _ = try? await router.fetch(
            "savefrom", "https://en1.savefrom.net/15xA/download-from-instagram",
            kind: "page")
        let page = try await router.fetch(
            "savefrom", "https://en1.savefrom.net/savefrom.php",
            kind: "page",
            referer: "https://en1.savefrom.net/15xA/download-from-instagram",
            form: [
                "sf_url": postUrl, "sf_submit": "", "new": "2", "lang": "en",
                "app": "", "country": "ma", "os": "Windows", "browser": "Edge",
                "channel": "downloader",
            ],
            extraHeaders: [
                "Content-Type": "application/x-www-form-urlencoded",
                "Origin": "https://en1.savefrom.net",
            ])
        var items: [MediaItem] = []
        var seen = Set<String>()
        func add(_ rawUrl: String) {
            let url = unescapeHtml(rawUrl)
            if !isCdnUrl(url) { return }
            let path = URL(string: url)?.path ?? ""
            if !seen.insert(path).inserted { return }
            let lower = path.lowercased()
            let isVideo = lower.hasSuffix(".mp4") || lower.hasSuffix(".mov")
            items.append(MediaItem(kind: isVideo ? .video : .picture, url: url,
                                   shortcode: shortcode, thumbUrl: isVideo ? "" : url, route: "savefrom", category: hint))
        }
        for m in page.regexMatches("media\\.sf-converter\\.com/get\\?([^\"'<> ]+)") {
            guard let query = page.group(m, 1) else { continue }
            let pairs = unescapeHtml(query).split(separator: "&")
            for pair in pairs {
                let kv = pair.split(separator: "=", maxSplits: 1)
                if kv.count == 2, kv[0] == "uri" {
                    add(String(kv[1]).removingPercentEncoding ?? String(kv[1]))
                }
            }
        }
        if items.isEmpty {
            for m in page.regexMatches(
                "https://[^\"'<> ]+\\.(?:jpg|jpeg|png|webp|mp4)(?:\\?[^\"'<> ]*)?") {
                if let url = page.group(m, 0) { add(url) }
            }
        }
        return items
    }

    private func interapi(_ shortcode: String, hint: MediaCategory) async throws -> [MediaItem] {
        let postUrl = "https://www.instagram.com/p/\(shortcode)/"
        let encoded = postUrl.addingPercentEncoding(
            withAllowedCharacters: .alphanumerics.union(
                CharacterSet(charactersIn: "-._~"))) ?? postUrl
        let raw = try await router.fetch(
            "interapi", "https://api.interapi.dev/api/v1/instagram?url=\(encoded)")
        guard let data = raw.data(using: .utf8),
              let parsed = (try? JSONSerialization.jsonObject(with: data))
                as? [String: Any] else { return [] }
        let media = jArr(parsed["media"])
            ?? jArr(jDict(parsed["data"])?["media"]) ?? []
        var best: [String: (Int, MediaItem)] = [:]
        var order: [String] = []
        for entry in media {
            guard let map = jDict(entry) else { continue }
            let url = jStr(map["url"])
            if !isCdnUrl(url) { continue }
            let path = URL(string: url)?.path ?? ""
            var size = 0
            let quality = jStr(map["quality"])
            if let m = quality.firstRegexMatch("^(\\d+)x(\\d+)"),
               let w = quality.group(m, 1), let h = quality.group(m, 2),
               let wi = Int(w), let hi = Int(h) {
                size = wi * hi
            }
            let lower = path.lowercased()
            let isVideo = jStr(map["type"]) == "video"
                || lower.hasSuffix(".mp4") || lower.hasSuffix(".mov")
            if best[path] == nil || size > best[path]!.0 {
                if best[path] == nil { order.append(path) }
                best[path] = (size, MediaItem(
                    kind: isVideo ? .video : .picture, url: url,
                    shortcode: shortcode, thumbUrl: isVideo ? "" : url, route: "interapi", category: hint))
            }
        }
        return order.compactMap { best[$0]?.1 }
    }

    func jwtMediaUrl(_ token: String) -> String? {
        let parts = token.split(separator: ".")
        guard parts.count >= 2 else { return nil }
        var payload = String(parts[1])
            .replacingOccurrences(of: "-", with: "+")
            .replacingOccurrences(of: "_", with: "/")
        payload += String(repeating: "=", count: (4 - payload.count % 4) % 4)
        guard let data = Data(base64Encoded: payload) else { return nil }
        let decoded = String(decoding: data, as: UTF8.self)
        guard let m = decoded.firstRegexMatch(
            "https://[^\\s\"'<>]+?\\.(?:jpg|jpeg|png|webp|mp4|mov)(?:\\?[^\\s\"'<>]*)?")
        else { return nil }
        return decoded.group(m, 0)
    }

    /// indown.net ajaxSearch — resolves carousels/stories Instagram
    /// withholds from logged-out visitors.
    func indown(_ targetUrl: String, vt: String = "reel",
                shortcode: String = "", hint: MediaCategory = .posts) async throws -> [MediaItem] {
        let raw = try await router.fetch(
            "indown", "https://indown.net/api/ajaxSearch",
            referer: "https://indown.net/",
            form: ["q": targetUrl, "vt": vt, "t": "media", "lang": "en", "v": "v2"],
            extraHeaders: [
                "Content-Type": "application/x-www-form-urlencoded; charset=UTF-8",
                "X-Requested-With": "XMLHttpRequest",
                "Origin": "https://indown.net",
            ])
        guard let data = raw.data(using: .utf8),
              let parsed = (try? JSONSerialization.jsonObject(with: data))
                as? [String: Any] else { return [] }
        let page = jStr(parsed["data"])
        var items: [MediaItem] = []
        var seen = Set<String>()
        for m in page.regexMatches("href=[\"'](https://[^\"']+)[\"']") {
            guard var url = page.group(m, 1) else { continue }
            url = unescapeHtml(url)
            if let tm = url.firstRegexMatch(
                "token=([A-Za-z0-9_-]+\\.[A-Za-z0-9_-]+\\.[A-Za-z0-9_-]+)"),
               let token = url.group(tm, 1), let decoded = jwtMediaUrl(token) {
                url = decoded
            }
            if !isCdnUrl(url) { continue }
            let path = URL(string: url)?.path ?? ""
            if !seen.insert(path).inserted { continue }
            let lower = path.lowercased()
            let isVideo = lower.hasSuffix(".mp4") || lower.hasSuffix(".mov")
            items.append(MediaItem(kind: isVideo ? .video : .picture, url: url,
                                   shortcode: shortcode, thumbUrl: isVideo ? "" : url, route: "indown",
                                   category: vt == "story" ? .stories : hint))
        }
        return items
    }

    private func snapsaveDecode(_ data: String) throws -> String {
        let parts = data.components(separatedBy: "decodeURIComponent(escape(r))}(")
        guard parts.count >= 2 else { throw IgdlError("snapsave: unknown response") }
        let args = (parts[1].components(separatedBy: "))").first ?? "")
            .split(separator: ",")
            .map { $0.replacingOccurrences(of: "\"", with: "")
                .trimmingCharacters(in: .whitespaces) }
        guard args.count >= 6,
              let t = Int(args[3]), let e = Int(args[4])
        else { throw IgdlError("snapsave: unknown response") }
        let h = args[0], n = args[2]
        let digits = Array(
            "0123456789abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ+/")
        func convert(_ text: String, _ srcBase: Int) -> Int {
            let src = Array(digits.prefix(srcBase))
            var value = 0
            for (power, ch) in text.reversed().enumerated() {
                if let index = src.firstIndex(of: ch) {
                    var mul = 1
                    for _ in 0..<power { mul *= srcBase }
                    value += index * mul
                }
            }
            return value
        }
        let nChars = Array(n)
        guard e < nChars.count else { throw IgdlError("snapsave: unknown response") }
        let delimiter = String(nChars[e])
        var codes: [UInt8] = []
        for var chunk in h.components(separatedBy: delimiter) {
            if chunk.isEmpty { continue }
            for i in nChars.indices {
                chunk = chunk.replacingOccurrences(of: String(nChars[i]), with: "\(i)")
            }
            codes.append(UInt8((convert(chunk, e) - t) & 0xFF))
        }
        var decoded = String(decoding: codes, as: UTF8.self)
        let alertParts = decoded.components(
            separatedBy: "document.querySelector(\"#alert\").innerHTML = \"")
        if alertParts.count > 1 {
            let alert = (alertParts[1].components(separatedBy: "\";").first ?? "")
                .trimmingCharacters(in: .whitespaces)
            if !alert.isEmpty { throw IgdlError("snapsave: \(alert)") }
        }
        let section = decoded.components(
            separatedBy: "getElementById(\"download-section\").innerHTML = \"")
        guard section.count >= 2 else {
            throw IgdlError("snapsave: no download section")
        }
        decoded = (section[1].components(
            separatedBy: "\"; document.getElementById(\"inputData\").remove(); ")
            .first ?? "")
            .replacingOccurrences(of: "\\", with: "")
        return decoded
    }

    private func snapsave(_ shortcode: String, hint: MediaCategory) async throws -> [MediaItem] {
        let raw = try await router.fetch(
            "snapsave", "https://snapsave.app/action.php?lang=en",
            referer: "https://snapsave.app/",
            form: ["url": "https://www.instagram.com/p/\(shortcode)/"],
            extraHeaders: [
                "Content-Type": "application/x-www-form-urlencoded",
                "Origin": "https://snapsave.app",
            ])
        let page = try snapsaveDecode(raw)
        var items: [MediaItem] = []
        var seen = Set<String>()
        func add(_ rawUrl: String, _ kind: MediaKind?) {
            var url = rawUrl
            let prefix = "https://snapinsta.app/photo.php?photo="
            if url.hasPrefix(prefix) {
                url = String(url.dropFirst(prefix.count))
                    .removingPercentEncoding ?? url
            }
            url = unescapeHtml(url)
            if !isCdnUrl(url) { return }
            let path = URL(string: url)?.path ?? ""
            if !seen.insert(path).inserted { return }
            let lower = path.lowercased()
            let isVideo = kind == .video
                || (kind == nil && (lower.hasSuffix(".mp4") || lower.hasSuffix(".mov")))
            items.append(MediaItem(kind: isVideo ? .video : .picture, url: url,
                                   shortcode: shortcode, thumbUrl: isVideo ? "" : url, route: "snapsave", category: hint))
        }
        let ns = page as NSString
        let starts = page.regexMatches("download-items(?![\\w-])")
            .map { $0.range.location }
        for (i, start) in starts.enumerated() {
            let end = i + 1 < starts.count ? starts[i + 1] : ns.length
            let block = ns.substring(with: NSRange(location: start, length: end - start))
            let thumb = block.firstRegexMatch("<img[^>]+src=[\"']([^\"']+)[\"']")
                .flatMap { block.group($0, 1) }
            let link = block.firstRegexMatch("<a[^>]+href=[\"']([^\"']+)[\"']")
                .flatMap { block.group($0, 1) }
            if block.contains("Download Photo") || block.contains("Download photo") {
                add(thumb ?? link ?? "", .picture)
            } else if let link {
                add(link, .video)
            } else if let thumb {
                add(thumb, .picture)
            }
        }
        if items.isEmpty {
            for m in page.regexMatches(
                "https://[^\"'<> ]+\\.(?:jpg|jpeg|png|webp|mp4|mov)(?:\\?[^\"'<> ]*)?") {
                if let url = page.group(m, 0) { add(url, nil) }
            }
        }
        return items
    }

    private func ogMeta(_ shortcode: String, hint: MediaCategory) async throws -> [MediaItem] {
        let page = try await router.fetch(
            "og_meta", "https://www.instagram.com/reel/\(shortcode)/", kind: "page")
        if let m = page.firstRegexMatch(
            "property=\"og:video(?::secure_url)?\"\\s+content=\"([^\"]+)\""),
           let url = page.group(m, 1) {
            return [MediaItem(kind: .video, url: unescapeHtml(url),
                              shortcode: shortcode, route: "og_meta", category: hint)]
        }
        if let m = page.firstRegexMatch(
            "property=\"og:image\"\\s+content=\"([^\"]+)\""),
           let url = page.group(m, 1) {
            let clean = unescapeHtml(url)
            return [MediaItem(kind: .picture, url: clean,
                              shortcode: shortcode, thumbUrl: clean, route: "og_meta", category: hint)]
        }
        return []
    }

    // MARK: - Race

    private static let authoritative: Set<String> = [
        "polaris_page", "graphql", "media_api", "savefrom",
        "interapi", "indown", "snapsave",
    ]

    /// Race the surfaces in parallel. An authoritative surface with
    /// a complete answer ends the race; embed-style answers get a
    /// ~3s grace period so a 1-picture embed cannot mask a
    /// carousel. og:image is only fetched when nothing else
    /// produced media.
    /// `hint` is what the caller knows from context (a /reel/
    /// link, the reels tab). Payload metadata (product_type
    /// clips/igtv) overrides a post hint inside collectMedia;
    /// surfaces without metadata stamp the hint. Nothing here
    /// classifies from kind/extension.
    func resolvePost(_ shortcode: String, expectVideo: Bool = false,
                     minItems: Int = 1,
                     hint: MediaCategory = .posts) async throws -> ResolveResult {
        guard validShortcode(shortcode) else {
            throw IgdlError("Invalid link.")
        }
        // Expected carousel counts and login-wall state belong to this
        // resolve operation, not the shared Engine instance. Concurrent
        // previews can no longer contaminate each other's result.
        let context = ResolveContext()
        let surfaces: [(String, () async throws -> [MediaItem])] = [
            ("polaris_page", { try await self.polarisPage(shortcode, hint: hint, context: context) }),
            ("graphql", { try await self.graphqlSurface(shortcode, hint: hint) }),
            ("embed_captioned", { try await self.embed(shortcode, captioned: true, hint: hint, context: context) }),
            ("media_api", { try await self.mediaApi(shortcode, hint: hint) }),
            ("embed", { try await self.embed(shortcode, captioned: false, hint: hint, context: context) }),
            ("savefrom", { try await self.savefrom(shortcode, hint: hint) }),
            ("interapi", { try await self.interapi(shortcode, hint: hint) }),
            ("indown", {
                try await self.indown("https://www.instagram.com/p/\(shortcode)/",
                                      shortcode: shortcode, hint: hint)
            }),
            ("snapsave", { try await self.snapsave(shortcode, hint: hint) }),
        ]
        let allowed = Set(router.order(surfaces.map { $0.0 }))
        let active = surfaces.filter { allowed.contains($0.0) }

        let race = RaceState(expectVideo: expectVideo,
                             expected: max(1, minItems),
                             pending: active.count)
        let merged: [MediaItem] = await withCheckedContinuation { cont in
            race.attach(cont)
            // Overall deadline, same 28s as the Dart race.
            Task {
                try? await Task.sleep(nanoseconds: 28_000_000_000)
                race.finish()
            }
            for (route, run) in active {
                Task {
                    do {
                        // Filter foreign media BEFORE the race counts
                        // it, so it cannot finish the race and then
                        // be deleted, leaving nothing.
                        let items = (try await run()).filter {
                            $0.shortcode.isEmpty || $0.shortcode == shortcode
                        }
                        let useful = expectVideo
                            ? items.contains { $0.isVideo }
                            : !items.isEmpty
                        self.router.mark(route, useful)
                        race.absorb(route: route, items: items,
                                    expectedHint: expectVideo ? 1 : context.expectedItems)
                    } catch {
                        self.router.mark(route, false)
                        race.absorb(route: route, items: [],
                                    expectedHint: expectVideo ? 1 : context.expectedItems)
                    }
                }
            }
            if active.isEmpty { race.finish() }
        }

        func usable(_ items: [MediaItem]) -> [MediaItem] {
            // Strict target filter: surfaces can return suggested
            // or neighbouring media alongside the post (that is
            // how one reel preview gained a second page showing
            // the previous reel). Carousel children may carry no
            // shortcode; a different shortcode is never ours.
            let ours = items.filter {
                $0.shortcode.isEmpty || $0.shortcode == shortcode
            }
            let metadataProvedReel = ours.contains {
                $0.isVideo && $0.category == .reels
            }
            return (expectVideo || metadataProvedReel)
                ? ours.filter { $0.isVideo } : ours
        }
        let expected = expectVideo ? max(1, minItems)
            : max(race.expected, context.expectedItems)
        let wasGated = context.gated

        var auth = usable(merged).filter { Self.authoritative.contains($0.route) }
        if auth.count >= expected && !auth.isEmpty {
            return ResolveResult(items: Self.dropPoster(auth, expected: expected,
                                                        expectVideo: expectVideo),
                                 expected: expected, gated: wasGated)
        }
        var all = merged
        if usable(all).isEmpty && !expectVideo {
            if let items = try? await ogMeta(shortcode, hint: hint) {
                all = uniqueMediaItems(all + items)
            }
        }
        auth = usable(all).filter { Self.authoritative.contains($0.route) }
        let result = (!auth.isEmpty && usable(all).count <= auth.count)
            ? auth : usable(all)
        return ResolveResult(
            items: Self.dropPoster(result, expected: expected,
                                   expectVideo: expectVideo),
            expected: expected, gated: wasGated)
    }
}

/// Per-operation extraction metadata. A shared Engine can resolve
/// several previews at once, so this state must never be global.
private final class ResolveContext {
    private let lock = NSLock()
    private var expectedStorage = 0
    private var gatedStorage = false

    var expectedItems: Int {
        lock.lock(); defer { lock.unlock() }
        return expectedStorage
    }

    var gated: Bool {
        lock.lock(); defer { lock.unlock() }
        return gatedStorage
    }

    func noteExpected(_ count: Int) {
        lock.lock()
        expectedStorage = max(expectedStorage, count)
        lock.unlock()
    }

    func markGated() {
        lock.lock()
        gatedStorage = true
        lock.unlock()
    }
}

/// Thread-safe race bookkeeping: merge, authoritative finish,
/// embed grace timer, exactly-once continuation resume.
private final class RaceState {
    private let lock = NSLock()
    private var continuation: CheckedContinuation<[MediaItem], Never>?
    private var finished = false
    private var merged: [MediaItem] = []
    private var pending: Int
    private var graceStarted = false
    private let expectVideo: Bool
    private(set) var expected: Int

    init(expectVideo: Bool, expected: Int, pending: Int) {
        self.expectVideo = expectVideo
        self.expected = expected
        self.pending = pending
    }

    func attach(_ cont: CheckedContinuation<[MediaItem], Never>) {
        lock.lock()
        if finished {
            let items = merged
            lock.unlock()
            cont.resume(returning: items)
            return
        }
        continuation = cont
        lock.unlock()
    }

    func finish() {
        lock.lock()
        if finished { lock.unlock(); return }
        finished = true
        let cont = continuation
        continuation = nil
        let items = merged
        lock.unlock()
        cont?.resume(returning: items)
    }

    private var usableCount: Int {
        expectVideo ? merged.filter { $0.isVideo }.count : merged.count
    }

    func absorb(route: String, items: [MediaItem], expectedHint: Int) {
        var startGrace = false
        lock.lock()
        if finished { lock.unlock(); return }
        expected = max(expected, expectedHint)
        // Normalize the complete snapshot together: a Reel discovered
        // by a later surface removes a poster-only copy already received
        // from an earlier source, and alternate CDN URLs collapse.
        merged = uniqueMediaItems(merged + items)
        pending -= 1
        let complete = usableCount >= expected && usableCount > 0
        let authoritative = Engine.authoritativeRoutes.contains(route)
        // An authoritative complete answer gets a short merge window so a
        // second surface can contribute stronger Reel metadata / carousel
        // children. Never wait for every optional mirror service: several
        // mirrors may stall while the official page has already succeeded.
        if complete && authoritative && !graceStarted {
            graceStarted = true
            startGrace = true
        }
        let drained = pending <= 0
        let graceNanos: UInt64 = 1_800_000_000
        lock.unlock()
        if startGrace {
            Task { [weak self] in
                try? await Task.sleep(nanoseconds: graceNanos)
                guard let self else { return }
                self.lock.lock()
                let stillComplete = self.usableCount >= self.expected
                self.lock.unlock()
                if stillComplete { self.finish() }
            }
        }
        if drained { finish() }
    }
}

extension Engine {
    static var authoritativeRoutes: Set<String> { authoritative }

    /// A single video/reel post is ONLY the video. Poster/cover
    /// images other surfaces mixed in are dropped, so a reel
    /// resolves, previews and downloads as exactly 1 item.
    /// Carousels (expected > 1) keep every child once.
    static func dropPoster(_ items: [MediaItem], expected: Int,
                           expectVideo: Bool) -> [MediaItem] {
        let videos = items.filter { $0.isVideo }
        let metadataProvedReel = videos.contains { $0.category == .reels }
        if expectVideo || metadataProvedReel {
            // One reel is one video: if surfaces disagreed, keep
            // the most authoritative route's copy, never two pages.
            if expected <= 1 && videos.count > 1 {
                let trust = ["media_api", "graphql", "polaris_page",
                             "embed_captioned", "embed"]
                return [videos.min {
                    (trust.firstIndex(of: $0.route) ?? 9)
                        < (trust.firstIndex(of: $1.route) ?? 9)
                }!]
            }
            return videos
        }
        if expected <= 1 && videos.count == 1 && items.count > 1 {
            return videos
        }
        return items
    }
}
