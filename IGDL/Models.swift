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

    /// Dedupe key: same CDN path = same file, whatever the signature.
    var key: String {
        "\(kind.rawValue):\(URL(string: url)?.path ?? url)"
    }

    func with(username: String? = nil, shortcode: String? = nil,
              category: MediaCategory? = nil, thumbUrl: String? = nil) -> MediaItem {
        var copy = self
        if let username, !username.isEmpty { copy.username = username }
        if let shortcode, !shortcode.isEmpty { copy.shortcode = shortcode }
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
