import Foundation

/// Profile surfaces: SSR user + ordered timeline, web_profile_info,
/// posts-tab pagination, reels tab, profile picture, stories,
/// highlights. Ported from profile.dart.

struct LoadedProfile {
    var info: ProfileInfo
    var posts: [GridPost]
    var cursor: String
    var hasNext: Bool
}

extension Engine {
    private func userFromBlobs(_ blobs: [Any], _ username: String) -> [String: Any]? {
        var merged: [String: Any]?
        for blob in blobs {
            for data in embeddedQueryData(blob) + [blob] {
                guard let map = jDict(data),
                      let candidate = jDict(map["xig_user_by_username"])
                else { continue }
                let name = jStr(candidate["username"]).lowercased()
                if !name.isEmpty && name != username.lowercased() { continue }
                if candidate["pk"] != nil || candidate["id"] != nil {
                    var next = merged ?? [:]
                    for (k, v) in candidate { next[k] = v }
                    merged = next
                }
            }
        }
        return merged
    }

    private func findUser(_ node: Any?, _ username: String) -> [String: Any]? {
        if let map = jDict(node) {
            if jStr(map["username"]).lowercased() == username.lowercased()
                && (map["id"] != nil || map["pk"] != nil) {
                return map
            }
            for v in map.values {
                if let found = findUser(v, username) { return found }
            }
        } else if let list = jArr(node) {
            for v in list {
                if let found = findUser(v, username) { return found }
            }
        }
        return nil
    }

    private func namedConnection(_ tree: Any?, _ key: String) -> [String: Any]? {
        if let map = jDict(tree) {
            if let value = jDict(map[key]), jArr(value["edges"]) != nil {
                return value
            }
            for child in map.values {
                if let found = namedConnection(child, key) { return found }
            }
        } else if let list = jArr(tree) {
            for child in list {
                if let found = namedConnection(child, key) { return found }
            }
        }
        return nil
    }

    private func findConnection(_ node: Any?) -> [String: Any]? {
        var candidates: [(Int, Int, [String: Any])] = []
        func walk(_ current: Any?) {
            if let map = jDict(current) {
                if let edges = jArr(map["edges"]), !edges.isEmpty {
                    var child = jDict(edges.first).flatMap { jDict($0["node"]) } ?? [:]
                    if let media = jDict(child["media"]) { child = media }
                    if child["code"] != nil || child["shortcode"] != nil {
                        let pageInfo = jDict(map["page_info"])
                        let hasCursor = pageInfo?["end_cursor"] != nil
                        candidates.append((hasCursor ? 1 : 0, edges.count, map))
                    }
                }
                for v in map.values { walk(v) }
            } else if let list = jArr(current) {
                for v in list { walk(v) }
            }
        }
        walk(node)
        candidates.sort {
            $0.0 != $1.0 ? $0.0 > $1.0 : $0.1 > $1.1
        }
        return candidates.first?.2
    }

    private func toProfile(_ user: [String: Any], _ username: String) -> ProfileInfo {
        let hd = jDict(user["hd_profile_pic_url_info"])
        func countOf(_ edgeKey: String, _ flatKey: String) -> Int {
            // Flat counts are totals. The timeline edge "count"
            // can be just the first page size (12), which is how
            // a 47-post profile showed 12.
            let flat = safeInt(user[flatKey])
            if flat > 0 { return flat }
            if let edge = jDict(user[edgeKey]), edge["count"] != nil {
                return safeInt(edge["count"])
            }
            return 0
        }
        // Keep the ORIGINAL urls here. Stripping the size crop can
        // produce a URL the CDN rejects; display falls back through
        // picCandidates and only the download prefers full-size.
        return ProfileInfo(
            username: username,
            fullName: jStr(user["full_name"]),
            picUrl: jStr(user["profile_pic_url"]),
            picUrlHd: {
                let a = hd.map { jStr($0["url"]) } ?? ""
                return a.isEmpty ? jStr(user["profile_pic_url_hd"]) : a
            }(),
            posts: countOf("edge_owner_to_timeline_media", "media_count"),
            followers: countOf("edge_followed_by", "follower_count"),
            following: countOf("edge_follow", "following_count"),
            isPrivate: (user["is_private"] as? Bool) == true,
            isVerified: (user["is_verified"] as? Bool) == true,
            userId: {
                let a = jStr(user["pk"])
                return a.isEmpty ? jStr(user["id"]) : a
            }(),
            pageId: jStr(user["id"]),
            bio: jStr(user["biography"]))
    }

    private func edgesToPosts(_ connection: [String: Any]?) -> [GridPost] {
        guard let edges = jArr(connection?["edges"]) else { return [] }
        var posts: [GridPost] = []
        var positionByCode: [String: Int] = [:]
        for edge in edges {
            guard let edgeMap = jDict(edge) else { continue }
            var node = jDict(edgeMap["node"]) ?? [:]
            if let media = jDict(node["media"]) { node = media }
            let code = {
                let a = jStr(node["code"])
                return a.isEmpty ? jStr(node["shortcode"]) : a
            }()
            if !validShortcode(code) { continue }
            let mediaType = safeInt(node["media_type"])
            let isCarousel = mediaType == 8 || jArr(node["carousel_media"]) != nil
            // Classification must be proved by the node itself.
            // The clips connection can include feed videos, so neither
            // `reels == true` nor media_type == 2 is enough to call it a Reel.
            let productType = jStr(node["product_type"])
            let isClip = !isCarousel && mediaType != 1
                && (productType == "clips" || productType == "igtv"
                    || (node["_reel"] as? Bool) == true)
            let isVideo = isClip || mediaType == 2
                || (node["is_video"] as? Bool) == true
            var direct: [MediaItem] = []
            var seen = Set<String>()
            collectMedia(node, into: &direct, seen: &seen,
                         route: "profile_grid",
                         hint: isClip ? .reels : .posts)
            // A poster-only node must not count as resolved media.
            let usable = scopedToPost(direct, shortcode: code)
                .filter { isCarousel || $0.isVideo == isVideo }
            let thumb = {
                let a = jStr(node["display_uri"])
                if !a.isEmpty { return a }
                let b = jStr(node["display_url"])
                if !b.isEmpty { return b }
                return usable.first?.thumbUrl ?? ""
            }()
            let post = GridPost(
                shortcode: code,
                isVideo: isVideo,
                isClip: isClip,
                isCarousel: isCarousel,
                thumbUrl: thumb,
                takenAt: safeInt(node["taken_at_timestamp"] ?? node["taken_at"]),
                directItems: usable)
            if let existing = positionByCode[code] {
                posts[existing] = posts[existing].merging(post)
            } else {
                positionByCode[code] = posts.count
                posts.append(post)
            }
        }
        return posts
    }

    /// Fill every missing field of [base] from [other]. Profile
    /// data arrives split across SSR and web_profile_info; taking
    /// the first source whole is how posts showed 0 and the
    /// avatar went missing.
    private func mergeProfile(_ base: ProfileInfo?,
                              _ other: ProfileInfo?) -> ProfileInfo? {
        guard let other else { return base }
        guard var merged = base else { return other }
        if merged.fullName.isEmpty { merged.fullName = other.fullName }
        if merged.picUrl.isEmpty { merged.picUrl = other.picUrl }
        if merged.picUrlHd.isEmpty { merged.picUrlHd = other.picUrlHd }
        merged.posts = max(merged.posts, other.posts)
        merged.followers = max(merged.followers, other.followers)
        merged.following = max(merged.following, other.following)
        if merged.userId.isEmpty { merged.userId = other.userId }
        if merged.pageId.isEmpty { merged.pageId = other.pageId }
        if merged.bio.isEmpty { merged.bio = other.bio }
        merged.isVerified = merged.isVerified || other.isVerified
        return merged
    }

    /// Load profile info + first grid page. On total failure,
    /// drop the anonymous jar/cooldowns and retry once — a
    /// poisoned cookie jar fails every profile the same way.
    func loadProfile(_ username: String) async throws -> LoadedProfile {
        do {
            return try await loadProfileOnce(username)
        } catch {
            router.resetAnonymous()
            return try await loadProfileOnce(username)
        }
    }

    private func loadProfileOnce(_ username: String) async throws -> LoadedProfile {
        var info: ProfileInfo?
        var timeline: [String: Any]?

        // Profile page (SSR): user + ordered timeline connection.
        if let page = try? await router.fetch(
            "profile_page", "https://www.instagram.com/\(username)/",
            kind: "page", anonymous: true) {
            harvestPreloaders(page)
            let blobs = extractJsonBlobs(page)
            if let ssr = userFromBlobs(blobs, username) {
                info = mergeProfile(info, toProfile(ssr, username))
                if let ordered = jDict(ssr["polaris_ordered_timeline_connection"]),
                   jArr(ordered["edges"]) != nil {
                    timeline = ordered
                }
            }
            for blob in blobs {
                if let user = findUser(blob, username) {
                    info = mergeProfile(info, toProfile(user, username))
                }
                let connection =
                    namedConnection(blob, "polaris_ordered_timeline_connection")
                    ?? findConnection(blob)
                if let connection,
                   (jArr(connection["edges"])?.count ?? 0)
                    > (jArr(timeline?["edges"])?.count ?? 0) {
                    timeline = connection
                }
            }
            router.mark("profile_page", info != nil)
        }

        // web_profile_info (dying, but cheap when it answers).
        // Fetched whenever anything is missing, then merged.
        let timelineEdges = jArr(timeline?["edges"])?.count ?? 0
        let timelineHasNext =
            (jDict(timeline?["page_info"])?["has_next_page"] as? Bool) == true
        // A posts count equal to the first page while more pages
        // exist is the page size, not the total: ask the other
        // surface for the real media_count.
        let countIsPageSize = timelineHasNext
            && (info?.posts ?? 0) <= timelineEdges
        // Always merge it when it answers: the SSR count can be
        // feed-only (66 shown for a 214-post account whose rest
        // are reels), and media_count here is the real total.
        _ = countIsPageSize
        if true {
            let encoded = username.addingPercentEncoding(
                withAllowedCharacters: .alphanumerics.union(
                    CharacterSet(charactersIn: "-._~"))) ?? username
            if let raw = try? await router.fetch(
                "web_profile_info",
                "https://www.instagram.com/api/v1/users/web_profile_info/?username=\(encoded)",
                anonymous: true),
               let data = raw.data(using: .utf8),
               let parsed = (try? JSONSerialization.jsonObject(with: data))
                as? [String: Any],
               let user = jDict(jDict(parsed["data"])?["user"]) {
                info = mergeProfile(info, toProfile(user, username))
                if timeline == nil,
                   let tl = jDict(user["edge_owner_to_timeline_media"]),
                   jArr(tl["edges"]) != nil {
                    timeline = tl
                }
                router.mark("web_profile_info", true)
            } else {
                router.mark("web_profile_info", false)
            }
        }

        // Anonymous SSR empty (restricted): try the page with
        // the selected account's session before the API routes.
        if info == nil,
           let page = try? await router.fetch(
            "profile_page_acc", "https://www.instagram.com/\(username)/",
            kind: "page") {
            harvestPreloaders(page)
            let blobs = extractJsonBlobs(page)
            if let ssr = userFromBlobs(blobs, username) {
                info = mergeProfile(info, toProfile(ssr, username))
                if timeline == nil,
                   let ordered = jDict(ssr["polaris_ordered_timeline_connection"]),
                   jArr(ordered["edges"]) != nil {
                    timeline = ordered
                }
            }
            for blob in blobs {
                if let user = findUser(blob, username) {
                    info = mergeProfile(info, toProfile(user, username))
                }
                if timeline == nil {
                    timeline = namedConnection(
                        blob, "polaris_ordered_timeline_connection")
                        ?? findConnection(blob)
                }
            }
        }

        // Restricted/age-gated accounts: the page answers 200
        // with no user blob and web_profile_info 404s, even
        // logged in. Resolve via topsearch -> users/<pk>/info,
        // timeline via feed/user/<pk> (session cookies ride
        // along when an account is selected).
        if info == nil {
            let encoded = username.addingPercentEncoding(
                withAllowedCharacters: .alphanumerics.union(
                    CharacterSet(charactersIn: "-._~"))) ?? username
            var pk = ""
            if let raw = try? await router.fetch(
                "topsearch",
                "https://www.instagram.com/api/v1/fbsearch/topsearch/?query=\(encoded)"),
               let data = raw.data(using: .utf8),
               let parsed = (try? JSONSerialization.jsonObject(with: data))
                as? [String: Any] {
                for entry in jArr(parsed["users"]) ?? [] {
                    let user = jDict(jDict(entry)?["user"]) ?? [:]
                    if jStr(user["username"]).lowercased()
                        == username.lowercased() {
                        pk = jStr(user["pk"])
                        if pk.isEmpty { pk = jStr(user["id"]) }
                        info = mergeProfile(info, toProfile(user, username))
                        break
                    }
                }
            }
            if !pk.isEmpty {
                if let raw = try? await router.fetch(
                    "user_info",
                    "https://www.instagram.com/api/v1/users/\(pk)/info/"),
                   let data = raw.data(using: .utf8),
                   let parsed = (try? JSONSerialization.jsonObject(with: data))
                    as? [String: Any],
                   let user = jDict(parsed["user"]) {
                    info = mergeProfile(info, toProfile(user, username))
                }
                if timeline == nil,
                   let raw = try? await router.fetch(
                    "user_feed",
                    "https://www.instagram.com/api/v1/feed/user/\(pk)/?count=12"),
                   let data = raw.data(using: .utf8),
                   let parsed = (try? JSONSerialization.jsonObject(with: data))
                    as? [String: Any],
                   let items = jArr(parsed["items"]), !items.isEmpty {
                    timeline = [
                        "edges": items.map { ["node": $0] },
                        "page_info": [
                            "has_next_page":
                                (parsed["more_available"] as? Bool) == true,
                            "end_cursor": jStr(parsed["next_max_id"]),
                        ],
                    ]
                }
            }
        }

        guard var profile = info else {
            throw IgdlError(
                "Could not open @\(username). (HTTP \(router.lastStatus))")
        }
        // Posts count from the timeline connection itself.
        if let count = timeline?["count"] {
            profile.posts = max(profile.posts, safeInt(count))
        }

        var posts = edgesToPosts(timeline)
        var pageInfo = jDict(timeline?["page_info"])
        var cursor = pageInfo.map { jStr($0["end_cursor"]) } ?? ""
        var hasNext = (pageInfo?["has_next_page"] as? Bool) == true

        // Always merge the posts-tab first page: the SSR timeline
        // can lag behind (newest post missing while its direct
        // link opens fine). Merge by shortcode, newest first.
        if !profile.pageId.isEmpty {
            let replay = await postsTabPage(profile, cursor: nil)
            let replayPosts = edgesToPosts(replay)
            if !replayPosts.isEmpty {
                posts = uniqueGridPosts(posts + replayPosts)
                let replayInfo = jDict(replay?["page_info"])
                let replayCursor = replayInfo.map {
                    jStr($0["end_cursor"])
                } ?? ""
                if !replayCursor.isEmpty {
                    cursor = replayCursor
                    hasNext = (replayInfo?["has_next_page"] as? Bool)
                        ?? hasNext
                }
            }
        }
        posts.sort { $0.takenAt > $1.takenAt }

        // Never show 0 posts over a non-empty grid.
        if profile.posts == 0 {
            profile.posts = posts.count
        }
        return LoadedProfile(info: profile, posts: posts,
                             cursor: cursor, hasNext: hasNext)
    }

    private func postsTabPage(_ info: ProfileInfo,
                              cursor: String?) async -> [String: Any]? {
        var attempts: [(String, String, [String: Any])] = []
        if !info.pageId.isEmpty {
            attempts.append((
                "PolarisLoggedOutDesktopWWWProfilePostsTabContentQuery_connection",
                "28904005159232689",
                ["id": info.pageId, "first": 12,
                 "after": cursor ?? NSNull(),
                 "__relay_internal__pv__PolarisSEOIsCrawlerrelayprovider": false]))
        }
        for (name, value) in harvestedSnapshot()
        where name.contains("ProfilePostsTab") {
            var variables = value.1
            if variables["id"] != nil { variables["id"] = info.pageId }
            if let cursor {
                variables["after"] = cursor
                variables["first"] = 12
            }
            attempts.append((name, value.0, variables))
        }
        for (name, docId, variables) in attempts {
            guard let data = try? await graphqlPost(
                "posts_tab", "/api/graphql", docId, name, variables,
                referer: "https://www.instagram.com/\(info.username)/")
            else { continue }
            let payload: Any = data["data"] ?? data
            let found =
                namedConnection(payload, "polaris_ordered_timeline_connection")
                ?? findConnection(payload)
            if let found, !(jArr(found["edges"]) ?? []).isEmpty {
                let next = jDict(found["page_info"]).map { jStr($0["end_cursor"]) } ?? ""
                if cursor == nil || next != cursor { return found }
            }
        }
        return nil
    }

    /// Next grid page. Returns empty posts when pagination stalls.
    func nextPage(_ info: ProfileInfo, cursor: String)
        async -> (posts: [GridPost], cursor: String, hasNext: Bool) {
        let connection = await postsTabPage(info, cursor: cursor)
        let posts = edgesToPosts(connection)
        let pageInfo = jDict(connection?["page_info"])
        return (posts,
                pageInfo.map { jStr($0["end_cursor"]) } ?? "",
                (pageInfo?["has_next_page"] as? Bool) == true && !posts.isEmpty)
    }

    /// Reels tab: page connection + clips connection pagination.
    func loadReels(_ info: ProfileInfo, maxPages: Int = 40) async -> [GridPost] {
        var posts: [GridPost] = []
        var positionByCode: [String: Int] = [:]
        func absorb(_ batch: [GridPost]) {
            // The Clips connection may include feed videos; only nodes
            // carrying explicit clip evidence belong in the Reels result.
            for post in batch where post.isClip {
                if let index = positionByCode[post.shortcode] {
                    posts[index] = posts[index].merging(post)
                } else {
                    positionByCode[post.shortcode] = posts.count
                    posts.append(post)
                }
            }
        }

        var connection: [String: Any]?
        if let page = try? await router.fetch(
            "reels_tab", "https://www.instagram.com/\(info.username)/reels/",
            kind: "page") {
            harvestPreloaders(page)
            for blob in extractJsonBlobs(page) {
                connection =
                    namedConnection(blob, "xdt_api__v1__clips__user__connection_v2")
                    ?? findConnection(blob)
                if connection != nil { break }
            }
        }
        absorb(edgesToPosts(connection))

        var cursor = jDict(connection?["page_info"])
            .map { jStr($0["end_cursor"]) } ?? ""
        var hasNext = (jDict(connection?["page_info"])?["has_next_page"]
            as? Bool) == true

        // The reels page connection often omits has_next_page,
        // so pagination must be attempted at least once even
        // when the first page arrived — otherwise only the
        // first 12 reels show until posts pagination surfaces
        // the rest as timeline clips.
        var attemptedPagination = false
        var stalls = 0
        // First GraphQL attempt restarts from the top (after: null)
        // so the newest reel cannot be skipped by a stale page
        // connection cursor; later attempts paginate normally.
        var freshFirstPage = true
        for _ in 0..<maxPages
        where !info.userId.isEmpty
            && (posts.isEmpty || hasNext || !attemptedPagination) {
            attemptedPagination = true
            var found: [String: Any]?
            var attempts: [(String, String, [String: Any])] = [
                ("PolarisProfileReelsTabContentQuery_connection",
                 "7845543455542541",
                 ["after": (freshFirstPage || cursor.isEmpty)
                      ? NSNull() : cursor,
                  "data": ["page_size": 12, "include_feed_video": true,
                           "target_user_id": info.userId],
                  "first": 12]),
                ("PolarisProfileReelsTabContentQuery_connection",
                 "29285972954340351",
                 ["after": (freshFirstPage || cursor.isEmpty)
                      ? NSNull() : cursor,
                  "data": ["include_feed_video": true, "page_size": 12,
                           "target_user_id": info.userId],
                  "first": 12, "id": info.userId]),
            ]
            // Harvested reels query first, retargeted to this user
            // and cursor — doc_ids rotate, harvested ones are live.
            for (name, value) in harvestedSnapshot()
            where name.contains("ProfileReelsTab") {
                var variables = value.1
                guard var data = variables["data"] as? [String: Any],
                      data["target_user_id"] != nil else { continue }
                data["target_user_id"] = info.userId
                variables["data"] = data
                if variables["id"] != nil { variables["id"] = info.userId }
                variables["after"] = (freshFirstPage || cursor.isEmpty)
                    ? NSNull() as Any : cursor
                attempts.insert((name, value.0, variables), at: 0)
            }
            for (name, docId, variables) in attempts {
                guard let data = try? await graphqlPost(
                    "reels_tab", "/graphql/query", docId, name, variables,
                    referer: "https://www.instagram.com/\(info.username)/reels/")
                else { continue }
                let payload: Any = data["data"] ?? data
                found =
                    namedConnection(payload,
                                    "xdt_api__v1__clips__user__connection_v2")
                    ?? findConnection(payload)
                // A page of only already-seen reels is not progress:
                // keep trying the next attempt instead of stopping.
                if let found, edgesToPosts(found)
                    .contains(where: { $0.isClip && positionByCode[$0.shortcode] == nil }) {
                    break
                }
            }
            guard let found else { break }
            let before = posts.count
            absorb(edgesToPosts(found))
            let pageInfo = jDict(found["page_info"])
            let next = pageInfo.map { jStr($0["end_cursor"]) } ?? ""
            // Missing has_next_page is not false: a live cursor
            // means try the next page.
            hasNext = (pageInfo?["has_next_page"] as? Bool) ?? !next.isEmpty
            freshFirstPage = false
            stalls = posts.count == before ? stalls + 1 : 0
            if stalls >= 2 || next.isEmpty || next == cursor { break }
            cursor = next
        }
        posts.sort { $0.takenAt > $1.takenAt }
        return posts
    }

    // MARK: - Picture / stories / highlights

    /// Full-size profile picture item. thumbUrl keeps the original
    /// URL so preview can fall back if the stripped URL fails.
    func profilePic(_ username: String) async -> MediaItem? {
        if let loaded = try? await loadProfile(username) {
            let best = loaded.info.bestPic
            if !best.isEmpty {
                return MediaItem(kind: .picture, url: fullSizePic(best),
                                 username: username, thumbUrl: best,
                                 route: "profile_page")
            }
        }
        guard let page = try? await router.fetch(
            "profile_page", "https://www.instagram.com/\(username)/", kind: "page")
        else { return nil }
        let cleaned = cleanEscaped(page)
        for pattern in [
            "\"profile_pic_url_hd\"\\s*:\\s*\"(https://[^\"]+)\"",
            "\"profile_pic_url\"\\s*:\\s*\"(https://[^\"]+)\"",
            "property=[\"']og:image[\"'][^>]+content=[\"']([^\"']+)",
        ] {
            if let m = cleaned.firstRegexMatch(pattern),
               let raw = cleaned.group(m, 1) {
                let original = unescapeHtml(raw)
                return MediaItem(kind: .picture, url: fullSizePic(original),
                                 username: username, thumbUrl: original,
                                 route: "profile_page")
            }
        }
        return nil
    }

    /// Current public stories. Empty means none/expired/login-walled.
    func stories(_ username: String) async -> [MediaItem] {
        if let page = try? await router.fetch(
            "stories", "https://www.instagram.com/stories/\(username)/",
            kind: "page") {
            harvestPreloaders(page)
            let items = itemsFromHtml(page, route: "stories", hint: .stories)
            if !items.isEmpty {
                return uniqueMediaItems(items.map {
                    $0.with(username: username, category: .stories)
                })
            }
        }
        let items = (try? await indown(
            "https://www.instagram.com/stories/\(username)/", vt: "story")) ?? []
        return uniqueMediaItems(items.map {
            $0.with(username: username, category: .stories)
        })
    }

    func highlightIds(_ username: String) async -> [String] {
        guard let page = try? await router.fetch(
            "profile_page", "https://www.instagram.com/\(username)/", kind: "page")
        else { return [] }
        harvestPreloaders(page)
        var ids: [String] = []
        for pattern in ["\"highlight_reel_id\"\\s*:\\s*\"(\\d+)\"",
                        "highlight:(\\d+)",
                        "/stories/highlights/(\\d+)/"] {
            for m in page.regexMatches(pattern) {
                guard let id = page.group(m, 1) else { continue }
                if id.count >= 10 && !ids.contains(id) { ids.append(id) }
            }
        }
        return ids
    }

    func highlight(_ highlightId: String, username: String = "") async -> [MediaItem] {
        var items: [MediaItem] = []
        var seen = Set<String>()
        if let page = try? await router.fetch(
            "highlights",
            "https://www.instagram.com/stories/highlights/\(highlightId)/",
            kind: "page") {
            harvestPreloaders(page)
            for blob in extractJsonBlobs(page) {
                collectMedia(blob, into: &items, seen: &seen,
                             route: "highlights", hint: .stories)
            }
            if items.isEmpty {
                for (name, value) in harvestedSnapshot()
                where name.contains("HighlightsLoggedOut") {
                    if let data = try? await graphqlPost(
                        "highlights", "/api/graphql", value.0, name, value.1) {
                        collectMedia(data["data"] ?? data, into: &items,
                                     seen: &seen, route: "highlights",
                                     hint: .stories)
                    }
                    break
                }
            }
        }
        return uniqueMediaItems(items.map {
            $0.with(username: username, category: .stories)
        })
    }
}
