import Foundation

/// Media extraction from Instagram's JSON payloads and page HTML.
/// Ported from extract.dart (collect_media, extract_json_blobs,
/// items_from_html, raw_video_url, carousel expected-count).

let shortcodeAlphabet =
    "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-_"

func validShortcode(_ value: String) -> Bool {
    value.count >= 5 && value.count <= 20
        && value.range(of: "^[A-Za-z0-9_-]+$", options: .regularExpression) != nil
}

/// Shortcode -> media id. Ids exceed Int64, so this is done with
/// arbitrary-precision decimal string arithmetic.
func shortcodeToMediaId(_ shortcode: String) -> String {
    var digits: [Int] = [0]  // little-endian decimal digits
    for ch in shortcode {
        guard let idx = shortcodeAlphabet.firstIndex(of: ch) else { continue }
        let value = shortcodeAlphabet.distance(
            from: shortcodeAlphabet.startIndex, to: idx)
        var carry = value
        for i in digits.indices {
            let v = digits[i] * 64 + carry
            digits[i] = v % 10
            carry = v / 10
        }
        while carry > 0 {
            digits.append(carry % 10)
            carry /= 10
        }
    }
    return digits.reversed().map(String.init).joined()
}

func unescapeHtml(_ s: String) -> String {
    s.replacingOccurrences(of: "&amp;", with: "&")
        .replacingOccurrences(of: "&quot;", with: "\"")
        .replacingOccurrences(of: "&#39;", with: "'")
        .replacingOccurrences(of: "&lt;", with: "<")
        .replacingOccurrences(of: "&gt;", with: ">")
}

func cleanEscaped(_ s: String) -> String {
    s.replacingOccurrences(of: "\\/", with: "/")
        .replacingOccurrences(of: "\\u0026", with: "&")
        .replacingOccurrences(of: "\\u003D", with: "=")
}

private func bestUrl(_ candidates: [Any]?, keys: [String] = ["url", "src"]) -> String {
    var best = ""
    var bestScore = -1
    for c in candidates ?? [] {
        guard let map = jDict(c) else { continue }
        var url = ""
        for k in keys {
            if let s = map[k] as? String, !s.isEmpty { url = s; break }
        }
        if url.isEmpty { continue }
        let w = safeInt(map["config_width"] ?? map["width"])
        let h = safeInt(map["config_height"] ?? map["height"])
        let score = w * (h == 0 ? 1 : h)
        if score > bestScore {
            bestScore = score
            best = url
        }
    }
    return best
}

/// Recursive media collector over any decoded JSON tree.
/// A poster-only reel node yields nothing (no video_url/versions).
///
/// Classification is decided here, from source metadata, never
/// from kind/extension: product_type clips/igtv (or _reel) is a
/// reel; a story/highlight hint wins over everything; otherwise
/// the caller's hint (a /reel/ link, a reels tab) or post.
/// Carousel children are forced to post (unless the whole thing
/// is a story): a video inside a post carousel is not a reel.
func collectMedia(_ node: Any?, into out: inout [MediaItem],
                  seen: inout Set<String>, route: String = "",
                  hint: MediaCategory = .posts, inCarousel: Bool = false,
                  parentCode: String = "") {
    if let list = jArr(node) {
        for child in list {
            collectMedia(child, into: &out, seen: &seen, route: route,
                         hint: hint, inCarousel: inCarousel,
                         parentCode: parentCode)
        }
        return
    }
    guard let node = jDict(node) else { return }

    let typename = jStr(node["__typename"])
    let mediaType = safeInt(node["media_type"])
    let ownCode = {
        let a = jStr(node["shortcode"])
        return a.isEmpty ? jStr(node["code"]) : a
    }()
    // Carousel children belong to the parent post even when they
    // carry their own code, so the strict target filter keeps them.
    let shortcode = !parentCode.isEmpty && (inCarousel || ownCode.isEmpty)
        ? parentCode : ownCode
    let takenAt = safeInt(node["taken_at_timestamp"] ?? node["taken_at"])
    let mediaId = {
        // pk is the bare media pk on every surface; id is
        // "<pk>_<userPk>" on REST carousel children but "<pk>"
        // on GraphQL sidecar children. Prefer pk so the same
        // slide keys identically whichever surface delivered it.
        let pk = jStr(node["pk"])
        if !pk.isEmpty { return pk }
        let a = jStr(node["id"])
        return a.isEmpty ? shortcode : MediaItem.canonicalMediaId(a)
    }()
    let owner = jDict(node["owner"]) ?? jDict(node["user"])
    let username = owner.map { jStr($0["username"]) } ?? ""

    let productType = jStr(node["product_type"])
    let nodeCategory: MediaCategory = {
        if hint == .stories { return .stories }
        if inCarousel { return .posts }
        if productType == "clips" || productType == "igtv"
            || (node["_reel"] as? Bool) == true {
            return .reels
        }
        return hint
    }()

    func add(_ kind: MediaKind, _ url: String, width: Int = 0, height: Int = 0,
             thumb: String = "") {
        if url.isEmpty { return }
        // For a proven reel the display_url is a poster, not a second
        // downloadable asset. Keep it only on the video's thumbUrl.
        guard !(nodeCategory == .reels && kind == .picture) else { return }
        let item = MediaItem(
            kind: kind, url: url, shortcode: shortcode, mediaId: mediaId,
            username: username, thumbUrl: thumb, width: width, height: height,
            route: route, takenAt: takenAt, productType: productType,
            category: nodeCategory)
        if seen.insert(item.key).inserted {
            out.append(item)
        } else if let index = out.firstIndex(where: { $0.key == item.key }) {
            out[index] = out[index].merging(item)
        }
    }

    if typename == "GraphSidecar" || mediaType == 8
        || jArr(node["carousel_media"]) != nil
        || jDict(node["edge_sidecar_to_children"]) != nil {
        var children: [Any] = []
        if let edges = jDict(node["edge_sidecar_to_children"]),
           let list = jArr(edges["edges"]) {
            children = list
        } else if let list = jArr(node["carousel_media"]) {
            children = list
        }
        for child in children {
            let inner = jDict(child)?["node"] ?? child
            // A video child of a post carousel stays a post video,
            // even if the child node carries clip-ish fields.
            collectMedia(inner, into: &out, seen: &seen, route: route,
                         hint: hint, inCarousel: true,
                         parentCode: shortcode)
        }
        return
    }

    let isVideo = typename == "GraphVideo" || mediaType == 2
        || (node["is_video"] as? Bool) == true
        || (node["_reel"] as? Bool) == true
        || jStr(node["product_type"]) == "clips"
        || jStr(node["product_type"]) == "igtv"
    if isVideo {
        var bestUrl = ""
        var bestW = 0, bestH = 0, bestScore = -1
        for v in jArr(node["video_versions"]) ?? [] {
            guard let map = jDict(v), let url = map["url"] as? String else { continue }
            let w = safeInt(map["width"]), h = safeInt(map["height"])
            if w * h > bestScore {
                bestScore = w * h
                bestUrl = url
                bestW = w
                bestH = h
            }
        }
        let direct = node["video_url"] as? String ?? ""
        let videoUrl = direct.isEmpty ? bestUrl : direct
        if !videoUrl.isEmpty {
            let thumb = {
                let a = jStr(node["display_url"])
                return a.isEmpty ? jStr(node["display_uri"]) : a
            }()
            add(.video, videoUrl, width: bestW, height: bestH, thumb: thumb)
        }
        return
    }

    // A reel node with no playable video is incomplete, not a photo post.
    // Do not let its poster leak into the Posts collection.
    if nodeCategory == .reels { return }

    let isPicture = typename == "GraphImage" || mediaType == 1
        || node["display_url"] != nil || node["image_versions2"] != nil
        || node["display_uri"] != nil
    if isPicture {
        let versions = jDict(node["image_versions2"])
        var url = bestUrl(jArr(node["display_resources"]))
        if url.isEmpty { url = bestUrl(jArr(versions?["candidates"])) }
        if url.isEmpty {
            let a = jStr(node["display_url"])
            url = a.isEmpty ? jStr(node["display_uri"]) : a
        }
        if !url.isEmpty && url != "null" {
            add(.picture, url, thumb: url)
            return
        }
    }

    // Generic containers: descendants are NOT this node's media.
    // Propagating the parent shortcode here stamped suggested /
    // neighbouring items (incl. reel covers with no code of
    // their own) as belonging to the target post. Only true
    // carousel children inherit the parent code (handled above).
    for value in node.values where value is [String: Any] || value is [Any] {
        collectMedia(value, into: &out, seen: &seen, route: route,
                     hint: hint, inCarousel: inCarousel,
                     parentCode: inCarousel ? parentCode : "")
    }
}

private func parseJSON(_ text: String) -> Any? {
    guard let data = text.data(using: .utf8) else { return nil }
    return try? JSONSerialization.jsonObject(with: data)
}

/// JSON blobs embedded in a page: application/json + data-sjs
/// scripts, __additionalDataLoaded, raw mining fallback.
func extractJsonBlobs(_ page: String) -> [Any] {
    var blobs: [Any] = []
    let scriptPattern =
        "<script\\b[^>]*(?:type=[\"']application/json[\"']|data-sjs)[^>]*>(.*?)</script>"
    for m in page.regexMatches(scriptPattern, options: [.caseInsensitive, .dotMatchesLineSeparators]) {
        if let body = page.group(m, 1),
           let parsed = parseJSON(body.trimmingCharacters(in: .whitespacesAndNewlines)) {
            blobs.append(parsed)
        }
    }
    for m in page.regexMatches("__additionalDataLoaded\\([^,]+,\\s*(\\{.*?\\})\\);",
                               options: [.dotMatchesLineSeparators]) {
        if let body = page.group(m, 1), let parsed = parseJSON(body) {
            blobs.append(parsed)
        }
    }
    if !blobs.isEmpty { return blobs }

    let cleaned = cleanEscaped(page)
    if cleaned.contains("video_url") {
        for m in cleaned.regexMatches("https://[^\"' ]+?\\.mp4[^\"' ]*") {
            if let url = cleaned.group(m, 0) {
                blobs.append(["__typename": "GraphVideo",
                              "video_url": unescapeHtml(url)])
            }
        }
    }
    if cleaned.contains("display_url") {
        for m in cleaned.regexMatches("\"display_url\"\\s*:\\s*\"(https://[^\"]+)\"") {
            if let url = cleaned.group(m, 1) {
                blobs.append(["__typename": "GraphImage",
                              "display_url": unescapeHtml(url)])
            }
        }
    }
    return blobs
}

/// Relay data embedded in __bbox.result.data blocks.
func embeddedQueryData(_ obj: Any?) -> [Any] {
    var out: [Any] = []
    func walk(_ value: Any?) {
        if let map = jDict(value) {
            if let bbox = jDict(map["__bbox"]),
               let result = jDict(bbox["result"]),
               let data = jDict(result["data"]) {
                out.append(data)
            }
            for v in map.values { walk(v) }
        } else if let list = jArr(value) {
            for v in list { walk(v) }
        }
    }
    walk(obj)
    return out
}

func expectedCarouselCount(_ text: String) -> Int {
    var expected = 0
    for pattern in ["\"carousel_media_count\"\\s*:\\s*(\\d+)",
                    "\"edge_sidecar_to_children\"\\s*:\\s*\\{\"count\"\\s*:\\s*(\\d+)"] {
        if let m = text.firstRegexMatch(pattern),
           let g = text.group(m, 1), let n = Int(g) {
            expected = max(expected, n)
        }
    }
    return expected
}

func rawVideoUrl(_ page: String) -> String {
    let cleaned = cleanEscaped(page)
    if let m = cleaned.firstRegexMatch(
        "\"video_url\"\\s*:\\s*\"(https://[^\"]+?\\.mp4[^\"]*)\""),
       let url = cleaned.group(m, 1) {
        return unescapeHtml(url)
    }
    var candidates = Set<String>()
    for m in cleaned.regexMatches("https://[^\\s\"'<>]+?\\.mp4[^\\s\"'<>]*") {
        guard let raw = cleaned.group(m, 0) else { continue }
        let url = unescapeHtml(raw)
        if isCdnUrl(url) { candidates.insert(url) }
    }
    if candidates.isEmpty { return "" }
    func score(_ url: String) -> Int {
        if let m = url.firstRegexMatch("[?&]stp=[^&]*?(\\d{3,4})x(\\d{3,4})"),
           let w = url.group(m, 1), let h = url.group(m, 2),
           let wi = Int(w), let hi = Int(h) {
            return wi * hi
        }
        return url.count
    }
    return candidates.max { score($0) < score($1) } ?? ""
}

/// All media in a post/profile/story page, with the raw-CDN mining
/// fallback for carousel slides (feed-photo paths t51.*-15 only).
private func pageHasExplicitReelEvidence(_ page: String) -> Bool {
    let cleaned = cleanEscaped(page)
    return cleaned.firstRegexMatch(
        "\"product_type\"\\s*:\\s*\"(?:clips|igtv)\""
    ) != nil || cleaned.firstRegexMatch(
        "\"_reel\"\\s*:\\s*true"
    ) != nil
}

func itemsFromHtml(_ page: String, route: String = "",
                   targetCode: String = "",
                   hint: MediaCategory = .posts) -> [MediaItem] {
    var items: [MediaItem] = []
    var seen = Set<String>()
    // A reel URL or explicit payload metadata is authoritative. Its
    // poster may be shown as a thumbnail, but must never become a page.
    let reelSource = hint == .reels || pageHasExplicitReelEvidence(page)
    for blob in extractJsonBlobs(page) {
        collectMedia(blob, into: &items, seen: &seen, route: route, hint: hint)
    }
    if !targetCode.isEmpty {
        items = scopedToPost(items, shortcode: targetCode)
    }

    // Raw mp4 mining stamps any video in the page with the
    // target shortcode, so it must never run for a targeted
    // post — that is how a neighbouring reel entered a preview.
    if targetCode.isEmpty && !items.contains(where: { $0.isVideo }) {
        let video = rawVideoUrl(page)
        if !video.isEmpty {
            if items.count == 1 && !items[0].isVideo { items = [] }
            items.append(MediaItem(kind: .video, url: video,
                                   shortcode: targetCode, route: route,
                                   category: hint))
        }
    }

    // Untargeted profile/story pages may use page-wide CDN mining.
    // For a specific post, page-wide URLs have no ownership proof:
    // they may belong to suggested posts or neighbouring media.
    if targetCode.isEmpty && items.isEmpty && !reelSource {
        let cleaned = cleanEscaped(page)
        var best: [String: (Int, String)] = [:]
        for m in cleaned.regexMatches("https://[^\\s\"<>]+?\\.jpg(?:\\?[^\\s\"<>]*)?") {
            guard let raw = cleaned.group(m, 0) else { continue }
            let url = unescapeHtml(raw)
            if !isCdnUrl(url) { continue }
            let path = URL(string: url)?.path ?? ""
            if !path.contains("-15/") { continue }
            var size = 0
            if let sm = url.firstRegexMatch("stp=[^&]*?(\\d{3,4})x(\\d{3,4})"),
               let w = url.group(sm, 1), let h = url.group(sm, 2),
               let wi = Int(w), let hi = Int(h) {
                size = wi * hi
            }
            if best[path] == nil || size > best[path]!.0 {
                best[path] = (size, url)
            }
        }
        if best.count >= 2 && best.count <= 20 {
            for entry in best.values {
                items.append(MediaItem(kind: .picture, url: entry.1,
                                       shortcode: targetCode, thumbUrl: entry.1,
                                       route: route, category: hint))
            }
        }
    }

    if targetCode.isEmpty && items.isEmpty && !reelSource {
        let cleaned = cleanEscaped(page)
        if let m = cleaned.firstRegexMatch(
            "\"display_url\"\\s*:\\s*\"(https://[^\"]+)\""),
           let url = cleaned.group(m, 1) {
            let clean = unescapeHtml(url)
            items.append(MediaItem(kind: .picture, url: clean,
                                   shortcode: targetCode, thumbUrl: clean,
                                   route: route, category: hint))
        }
    }
    return uniqueMediaItems(items)
}

/// Parse only real Instagram hosts. Regex substring matching accepted inputs
/// such as `instagram.com.evil.example/...` as Instagram links.
private func instagramComponents(_ text: String) -> URLComponents? {
    let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty else { return nil }
    let candidate: String
    if trimmed.contains("://") {
        candidate = trimmed
    } else if trimmed.hasPrefix("instagram.com/")
                || trimmed.hasPrefix("www.instagram.com/")
                || trimmed.hasPrefix("m.instagram.com/") {
        candidate = "https://\(trimmed)"
    } else {
        return nil
    }
    guard let components = URLComponents(string: candidate),
          let host = components.host?.lowercased(),
          host == "instagram.com" || host.hasSuffix(".instagram.com") else {
        return nil
    }
    return components
}

private func instagramPathSegments(_ text: String) -> [String]? {
    guard let components = instagramComponents(text) else { return nil }
    return components.path.split(separator: "/").map(String.init)
}

private func validUsername(_ value: String) -> String? {
    let reserved: Set<String> = ["p", "reel", "reels", "tv", "stories",
                                 "explore", "accounts", "share", "direct",
                                 "about", "developer"]
    guard !reserved.contains(value.lowercased()),
          value.range(of: "^[A-Za-z0-9._]{1,30}$",
                      options: .regularExpression) != nil else { return nil }
    return value
}

func parseUsername(_ text: String) -> String? {
    let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
    if trimmed.hasPrefix("@") {
        return validUsername(String(trimmed.dropFirst()))
    }
    if let segments = instagramPathSegments(trimmed),
       segments.count == 1 {
        return validUsername(segments[0])
    }
    // Bare username is accepted; strings containing a slash or URL scheme
    // must pass host validation above.
    if !trimmed.contains("/") && !trimmed.contains("://") {
        return validUsername(trimmed)
    }
    return nil
}

func parseShortcode(_ text: String) -> String? {
    guard let segments = instagramPathSegments(text), segments.count >= 2,
          ["p", "reel", "reels", "tv"].contains(segments[0].lowercased()),
          validShortcode(segments[1]) else { return nil }
    return segments[1]
}

func isReelUrl(_ text: String) -> Bool {
    guard let segments = instagramPathSegments(text), !segments.isEmpty else {
        return false
    }
    return ["reel", "reels", "tv"].contains(segments[0].lowercased())
}

enum LinkKind: Equatable {
    case post, profile, story, highlight, unknown
}

func classifyLink(_ text: String) -> (kind: LinkKind, value: String) {
    let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
    if let segments = instagramPathSegments(t) {
        if segments.count >= 3,
           segments[0].lowercased() == "stories",
           segments[1].lowercased() == "highlights",
           segments[2].range(of: "^[0-9]+$", options: .regularExpression) != nil {
            return (.highlight, segments[2])
        }
        if segments.count >= 2, segments[0].lowercased() == "stories",
           let username = validUsername(segments[1]) {
            return (.story, username)
        }
        if let code = parseShortcode(t) { return (.post, code) }
        if segments.count == 1, let username = validUsername(segments[0]) {
            return (.profile, username)
        }
        return (.unknown, "")
    }
    if let user = parseUsername(t) { return (.profile, user) }
    return (.unknown, "")
}
