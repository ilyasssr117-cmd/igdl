import Foundation

enum MediaKind: String {
    case picture
    case video
}

/// Library category. Downloads live under
/// Documents/IGDL/<category>/<username>/ so the Library filter
/// (Posts / Reels / Stories) is just the folder name.
enum MediaCategory: String, CaseIterable {
    case posts
    case reels
    case stories

    var label: String {
        switch self {
        case .posts: return "Posts"
        case .reels: return "Reels"
        case .stories: return "Stories"
        }
    }

    /// Evidence strength. A story/highlight source beats reel
    /// metadata, which beats the default post. Retagging is
    /// upgrade-only: a caller with a weaker guess (a /p/ link, a
    /// timeline node without product_type) can never downgrade an
    /// item the payload already proved is a reel or a story.
    /// Every reel is a video, but not every video is a reel —
    /// kind/extension never decide this, only source metadata.
    var rank: Int {
        switch self {
        case .posts: return 0
        case .reels: return 1
        case .stories: return 2
        }
    }

    func merged(with other: MediaCategory) -> MediaCategory {
        other.rank > rank ? other : self
    }
}

struct MediaItem: Identifiable, Hashable {
    var kind: MediaKind
    var url: String
    var shortcode: String = ""
    var mediaId: String = ""
    var username: String = ""
    var thumbUrl: String = ""
    var width: Int = 0
    var height: Int = 0
    /// Which surface produced this item. Internal only, never shown.
    var route: String = ""
    var takenAt: Int = 0
    /// Source metadata ("clips" / "igtv" / "feed" / ...), kept so
    /// the library index can prove why a file sits in its folder.
    var productType: String = ""
    var category: MediaCategory = .posts

    var id: String { key }
    var isVideo: Bool { kind == .video }

    var ext: String {
        let path = URL(string: url)?.path.lowercased() ?? ""
        if path.hasSuffix(".png") { return "png" }
        if path.hasSuffix(".webp") { return "webp" }
        if path.hasSuffix(".mov") { return "mov" }
        return isVideo ? "mp4" : "jpg"
    }

    /// Stable media identity. Instagram frequently returns the same
    /// media object through different CDN renditions/hosts; `mediaId`
    /// survives those URL changes. Carousel children have their own IDs,
    /// so slides remain independent. If a source omitted a media ID,
    /// use the URL path without volatile query signatures.
    var key: String {
        // A Reel is one playable video for one shortcode. Some sources
        // return several signed CDN URLs for that same video; they are
        // renditions, not separate carousel pages.
        if isVideo && category == .reels && !shortcode.isEmpty {
            return "reel:\(shortcode)"
        }
        let stableID = Self.canonicalMediaId(mediaId)
        if !stableID.isEmpty && stableID != shortcode {
            return "media:\(stableID)"
        }
        let path = URL(string: url)?.path ?? url
        return "\(kind.rawValue):\(path)"
    }

    /// Instagram surfaces disagree on ID spelling: REST
    /// carousel_media children carry id "<pk>_<userPk>" (and a
    /// separate pk), GraphQL sidecar children carry id "<pk>".
    /// Without canonicalising, the same slide arriving from two
    /// surfaces in the resolve race keys differently and a
    /// 6-slide carousel previews as 12.
    static func canonicalMediaId(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let cut = trimmed.firstIndex(of: "_") else { return trimmed }
        let head = trimmed[..<cut]
        let tail = trimmed[trimmed.index(after: cut)...]
        guard !head.isEmpty, !tail.isEmpty,
              head.allSatisfy(\.isNumber), tail.allSatisfy(\.isNumber)
        else { return trimmed }
        return String(head)
    }

    /// Prefer the strongest metadata while keeping the first stable URL.
    /// This is used when multiple Instagram surfaces describe one item.
    func merging(_ other: MediaItem) -> MediaItem {
        var result = self
        if result.url.isEmpty { result.url = other.url }
        if result.thumbUrl.isEmpty { result.thumbUrl = other.thumbUrl }
        if result.mediaId.isEmpty { result.mediaId = other.mediaId }
        if result.shortcode.isEmpty { result.shortcode = other.shortcode }
        if result.username.isEmpty { result.username = other.username }
        if result.route.isEmpty { result.route = other.route }
        if result.productType.isEmpty { result.productType = other.productType }
        if result.width == 0 { result.width = other.width }
        if result.height == 0 { result.height = other.height }
        if result.takenAt == 0 { result.takenAt = other.takenAt }
        result.category = result.category.merged(with: other.category)
        // Prefer a playable video URL over a poster if two imperfect
        // sources happened to report the same media identity.
        if other.isVideo && !result.isVideo {
            result.kind = .video
            result.url = other.url
        }
        return result
    }

    func with(username: String? = nil, shortcode: String? = nil,
              category: MediaCategory? = nil, thumbUrl: String? = nil) -> MediaItem {
        var copy = self
        if let username, !username.isEmpty { copy.username = username }
        // Never restamp a foreign item with the target shortcode:
        // that laundered suggested/reel media into this post and
        // defeated every downstream target filter.
        if let shortcode, !shortcode.isEmpty, copy.shortcode.isEmpty {
            copy.shortcode = shortcode
        }
        if let category { copy.category = copy.category.merged(with: category) }
        // A picture is never a reel, whatever hint stamped it.
        // (Bulk merged reels-tab edges over picture posts and
        // their photos landed in the Reels folder.)
        if copy.kind == .picture && copy.category == .reels {
            copy.category = .posts
        }
        if let thumbUrl, copy.thumbUrl.isEmpty { copy.thumbUrl = thumbUrl }
        return copy
    }
}

struct ProfileInfo {
    var username: String
    var fullName: String = ""
    /// Original URLs as Instagram returned them (display fallback).
    var picUrl: String = ""
    var picUrlHd: String = ""
    var posts: Int = 0
    var followers: Int = 0
    var following: Int = 0
    var isPrivate: Bool = false
    var isVerified: Bool = false
    /// Numeric pk (reels / feed queries).
    var userId: String = ""
    /// Relay page id (posts-tab connection). Not the same as userId.
    var pageId: String = ""
    var bio: String = ""

    var bestPic: String { picUrlHd.isEmpty ? picUrl : picUrlHd }

    /// Display candidates, best first. The full-size (crop-stripped)
    /// URL sometimes 404s, so the original stays in the chain.
    var picCandidates: [String] {
        var out: [String] = []
        for url in [fullSizePic(picUrlHd), picUrlHd, fullSizePic(picUrl), picUrl]
        where !url.isEmpty && !out.contains(url) {
            out.append(url)
        }
        return out
    }
}

/// Instagram CDN profile URLs carry a size crop (s320x320,
/// stp=dst-jpg_s320x320). Removing it returns the full-size
/// original instead of the small thumbnail.
func fullSizePic(_ url: String) -> String {
    if url.isEmpty { return url }
    var out = url.replacingOccurrences(
        of: "/s[0-9]+x[0-9]+/", with: "/", options: .regularExpression)
    out = out.replacingOccurrences(
        of: "_s[0-9]+x[0-9]+", with: "", options: .regularExpression)
    out = out.replacingOccurrences(
        of: "/c[0-9.]+/", with: "/", options: .regularExpression)
    return out
}

/// One post in a profile grid, before its media is resolved.
struct GridPost: Identifiable {
    var shortcode: String
    var isVideo: Bool = false
    /// Clips/reels product type. Reels tab only; a feed video
    /// that is not a clip stays in Posts.
    var isClip: Bool = false
    var isCarousel: Bool = false
    var thumbUrl: String = ""
    var takenAt: Int = 0
    /// Media already present in the grid node (no resolve needed).
    var directItems: [MediaItem] = []

    var id: String { shortcode }
    var category: MediaCategory { isClip ? .reels : .posts }

    /// True when directItems already cover this post, so preview
    /// can open instantly without another resolve round-trip.
    var directComplete: Bool {
        !directItems.isEmpty && !isCarousel
            && directItems.contains { $0.isVideo == isVideo }
    }

    /// Metadata from the reels surface is stronger than a bare timeline
    /// video flag. Merge rather than append so the same shortcode never
    /// becomes two grid cells or two bulk-download jobs.
    func merging(_ other: GridPost) -> GridPost {
        var result = self
        result.isVideo = result.isVideo || other.isVideo
        result.isClip = result.isClip || other.isClip
        result.isCarousel = result.isCarousel || other.isCarousel
        if result.thumbUrl.isEmpty { result.thumbUrl = other.thumbUrl }
        result.takenAt = max(result.takenAt, other.takenAt)
        if result.directItems.isEmpty {
            result.directItems = other.directItems
        } else {
            result.directItems = uniqueMediaItems(result.directItems + other.directItems)
        }
        return result
    }
}

/// One canonical media merge path shared by extraction, preview and
/// download preparation. Different carousel slides remain distinct
/// because they have distinct media IDs (or distinct URL paths).
/// Strict per-post scoping. A preview/download for one post must
/// contain only that post's media. Surfaces mix in suggested and
/// neighbouring media (a reel cover inside a 2-item post made it
/// preview as 5): foreign-shortcode items are never ours, and
/// empty-shortcode items are unprovenanced — kept only when no
/// item proves the target (mirror services stamp the target, so
/// a proven set plus empty extras means the extras are foreign).
func scopedToPost(_ items: [MediaItem], shortcode: String) -> [MediaItem] {
    // A post preview is a strict ownership boundary. Unknown shortcode
    // is not evidence that an item belongs to the requested post.
    // Carousel children are stamped with their verified parent shortcode
    // by collectMedia(parentCode:), and targeted mirror adapters stamp the
    // shortcode only because their request URL is bound to that post.
    guard !shortcode.isEmpty else { return items }
    return items.filter { $0.shortcode == shortcode }
}

func uniqueMediaItems(_ items: [MediaItem]) -> [MediaItem] {
    // If any source proves a Reel video for a shortcode, a picture from
    // another source with the same shortcode is its poster, not a slide.
    let provenReels = Set(items.filter {
        $0.isVideo && $0.category == .reels && !$0.shortcode.isEmpty
    }.map(\.shortcode))
    // A picture stamped .reels is a poster, and a picture whose
    // file is a reel video's thumbnail is that reel's cover —
    // even when its shortcode is empty or a different post's.
    let reelThumbPaths = Set(items.filter {
        $0.isVideo && $0.category == .reels && !$0.thumbUrl.isEmpty
    }.compactMap { URL(string: $0.thumbUrl)?.path })
    let normalized = items.compactMap { item -> MediaItem? in
        if !item.isVideo {
            if item.category == .reels { return nil }
            let path = URL(string: item.url)?.path ?? ""
            if !path.isEmpty && reelThumbPaths.contains(path) { return nil }
        }
        guard provenReels.contains(item.shortcode) else { return item }
        guard item.isVideo else { return nil }
        return item.with(category: .reels)
    }

    var positions: [String: Int] = [:]
    var result: [MediaItem] = []
    for item in normalized {
        // Second identity: the CDN file path. Surfaces that omit
        // or respell the media ID still serve the same file for
        // the same slide; distinct slides never share a path.
        let path = URL(string: item.url)?.path ?? ""
        let pathKey = path.count > 1 ? "\(item.kind.rawValue):\(path)" : ""
        if let index = positions[item.key]
            ?? (pathKey.isEmpty ? nil : positions[pathKey]) {
            result[index] = result[index].merging(item)
            positions[item.key] = index
            if !pathKey.isEmpty { positions[pathKey] = index }
        } else {
            positions[item.key] = result.count
            if !pathKey.isEmpty { positions[pathKey] = result.count }
            result.append(item)
        }
    }
    return result
}

/// Merge paginated profile batches by shortcode while retaining any
/// stronger media metadata that appears in a later surface.
func uniqueGridPosts(_ posts: [GridPost]) -> [GridPost] {
    var positions: [String: Int] = [:]
    var result: [GridPost] = []
    for post in posts where !post.shortcode.isEmpty {
        if let index = positions[post.shortcode] {
            result[index] = result[index].merging(post)
        } else {
            positions[post.shortcode] = result.count
            result.append(post)
        }
    }
    return result
}

enum BulkMode: String, CaseIterable {
    case all
    case pictures
    case videos

    var label: String {
        switch self {
        case .all: return "All"
        case .pictures: return "Pictures"
        case .videos: return "Videos"
        }
    }

    func accepts(_ kind: MediaKind) -> Bool {
        switch self {
        case .all: return true
        case .pictures: return kind == .picture
        case .videos: return kind == .video
        }
    }

    func acceptsPost(_ post: GridPost) -> Bool {
        if self == .all || post.isCarousel { return true }
        return self == .videos ? post.isVideo : !post.isVideo
    }
}

struct IgdlError: Error {
    var message: String
    init(_ message: String) { self.message = message }
}

/// A surface is rate-limited / login-walled. Carries the HTTP status.
struct RouteClosed: Error {
    var route: String
    var status: Int
}

struct ResolveResult {
    var items: [MediaItem]
    var expected: Int = 0
    var gated: Bool = false
}

// MARK: - JSON tree helpers (payloads are untyped, like in Dart)

func jDict(_ value: Any?) -> [String: Any]? { value as? [String: Any] }
func jArr(_ value: Any?) -> [Any]? { value as? [Any] }

func jStr(_ value: Any?) -> String {
    switch value {
    case let s as String: return s
    case let n as NSNumber: return n.stringValue
    case nil: return ""
    default: return ""
    }
}

func safeInt(_ value: Any?) -> Int {
    switch value {
    case let n as NSNumber: return n.intValue
    case let s as String: return Int(s) ?? 0
    default: return 0
    }
}

func fmtBytes(_ bytes: Int) -> String {
    if bytes < 1024 { return "\(bytes) B" }
    if bytes < 1024 * 1024 { return "\(bytes / 1024) KB" }
    if bytes < 1024 * 1024 * 1024 {
        return String(format: "%.1f MB", Double(bytes) / (1024 * 1024))
    }
    return String(format: "%.2f GB", Double(bytes) / (1024 * 1024 * 1024))
}

func fmtCount(_ n: Int) -> String {
    if n < 1000 { return "\(n)" }
    if n < 1_000_000 {
        let v = Double(n) / 1000
        return n < 10_000
            ? String(format: "%.1fK", v).replacingOccurrences(of: ".0K", with: "K")
            : "\(Int(v.rounded()))K"
    }
    return String(format: "%.1fM", Double(n) / 1_000_000)
        .replacingOccurrences(of: ".0M", with: "M")
}
