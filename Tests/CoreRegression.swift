import Foundation

extension String {
    func regexMatches(_ pattern: String,
                      options: NSRegularExpression.Options = []) -> [NSTextCheckingResult] {
        guard let regex = try? NSRegularExpression(pattern: pattern, options: options) else { return [] }
        return regex.matches(in: self, range: NSRange(location: 0, length: (self as NSString).length))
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
}

func isCdnUrl(_ value: String) -> Bool {
    guard let host = URL(string: value)?.host?.lowercased() else { return false }
    return host.contains("cdninstagram.com") || host.contains("fbcdn.net")
}

@main
struct CoreRegression {
    static func expect(_ condition: @autoclosure () -> Bool, _ message: String) {
        guard condition() else {
            fputs("FAIL: \(message)\n", stderr)
            exit(1)
        }
        print("PASS: \(message)")
    }

    static func main() {
        var reelItems: [MediaItem] = []
        var reelSeen = Set<String>()
        let reelNode: [String: Any] = [
            "__typename": "GraphVideo",
            "id": "media-1001",
            "shortcode": "ReelCode01",
            "media_type": 2,
            "product_type": "clips",
            "display_url": "https://cdninstagram.com/cover/reel.jpg",
            "video_versions": [["url": "https://cdninstagram.com/video/reel.mp4", "width": 1080, "height": 1920]],
        ]
        collectMedia(reelNode, into: &reelItems, seen: &reelSeen)
        expect(reelItems.count == 1, "Reel poster is not emitted as a second image")
        expect(reelItems.first?.kind == .video, "Reel is represented by a playable video")
        expect(reelItems.first?.category == .reels, "Reel category comes from product_type")
        expect(reelItems.first?.thumbUrl.contains("cover") == true, "Reel poster remains available as thumbnail metadata")

        var feedItems: [MediaItem] = []
        var feedSeen = Set<String>()
        let feedVideo: [String: Any] = [
            "__typename": "GraphVideo",
            "id": "media-2002",
            "shortcode": "FeedCode02",
            "media_type": 2,
            "product_type": "feed",
            "video_url": "https://cdninstagram.com/video/feed.mp4",
            "display_url": "https://cdninstagram.com/cover/feed.jpg",
        ]
        collectMedia(feedVideo, into: &feedItems, seen: &feedSeen)
        expect(feedItems.count == 1 && feedItems[0].isVideo, "Feed video remains a single video item")
        expect(feedItems.first?.category == .posts, "A video without Reel evidence remains a Post")

        let carousel: [String: Any] = [
            "__typename": "GraphSidecar",
            "id": "parent-3003",
            "shortcode": "Carousel03",
            "media_type": 8,
            "edge_sidecar_to_children": ["edges": [
                ["node": ["__typename": "GraphImage", "id": "slide-1", "display_url": "https://cdninstagram.com/a.jpg"]],
                ["node": ["__typename": "GraphImage", "id": "slide-2", "display_url": "https://cdninstagram.com/b.jpg"]],
                ["node": ["__typename": "GraphVideo", "id": "slide-3", "media_type": 2, "video_url": "https://cdninstagram.com/c.mp4"]],
            ]]
        ]
        var carouselItems: [MediaItem] = []
        var carouselSeen = Set<String>()
        collectMedia(carousel, into: &carouselItems, seen: &carouselSeen)
        expect(carouselItems.count == 3, "Carousel keeps all distinct slides")
        expect(carouselItems.allSatisfy { $0.category == .posts }, "Video inside a carousel does not become a Reel")
        expect(carouselItems.filter(\.isVideo).count == 1, "Carousel video slide remains a video")

        let sameReelDifferentCDN = [
            MediaItem(kind: .video, url: "https://cdn-a.example/video-1.mp4?sig=one", shortcode: "SameReel04", mediaId: "shared-4004", category: .reels),
            MediaItem(kind: .video, url: "https://cdn-b.example/video-2.mp4?sig=two", shortcode: "SameReel04", mediaId: "shared-4004", category: .reels),
            MediaItem(kind: .picture, url: "https://cdn-a.example/cover.jpg", shortcode: "SameReel04", mediaId: "shared-4004", category: .posts),
        ]
        let normalizedReel = uniqueMediaItems(sameReelDifferentCDN)
        expect(normalizedReel.count == 1, "Alternate Reel CDN renditions and its poster collapse to one video")
        expect(normalizedReel.first?.isVideo == true, "Video wins over a poster-only copy")

        let posterOnlyHTML = #"<html><script type="application/json">{"__typename":"GraphVideo","id":"x","shortcode":"ReelCode01","media_type":2,"product_type":"clips","display_url":"https://cdninstagram.com/only-cover.jpg"}</script></html>"#
        let posterOnly = itemsFromHtml(posterOnlyHTML, route: "fixture", targetCode: "ReelCode01", hint: .posts)
        expect(posterOnly.isEmpty, "Metadata-proved Reel with no playable video does not fall back to a Post image")
        let reelHintPoster = itemsFromHtml("<meta property=\"og:image\" content=\"https://cdninstagram.com/cover.jpg\">", route: "fixture", targetCode: "ReelCode01", hint: .reels)
        expect(reelHintPoster.isEmpty, "Explicit Reel link does not become a poster-only image")

        let mergedPosts = uniqueGridPosts([
            GridPost(shortcode: "GridA", isVideo: true, thumbUrl: "a.jpg"),
            GridPost(shortcode: "GridA", isVideo: true, isClip: true, thumbUrl: "a-hd.jpg"),
        ])
        expect(mergedPosts.count == 1, "Profile pagination merges repeated shortcodes")
        expect(mergedPosts.first?.isClip == true, "A metadata-proved Reel upgrades the prior grid entry")

        let reelLink = classifyLink("https://www.instagram.com/reel/ReelCode01/?igsh=abc")
        expect(reelLink.kind == .post && reelLink.value == "ReelCode01",
               "A Reel URL is parsed as a media link")
        expect(isReelUrl("https://www.instagram.com/reels/ReelCode01/"),
               "Reel source context is preserved")
        let profileLink = classifyLink("https://instagram.com/creator.name/")
        expect(profileLink.kind == .profile && profileLink.value == "creator.name",
               "A real Instagram profile URL is accepted")
        let highlightLink = classifyLink("https://www.instagram.com/stories/highlights/123456789012345/")
        expect(highlightLink.kind == .highlight,
               "Highlight links retain their highlight ID")
        let spoofedLink = classifyLink("https://instagram.com.evil.example/reel/ReelCode01/")
        expect(spoofedLink.kind == .unknown && !isReelUrl("https://instagram.com.evil.example/reel/ReelCode01/"),
               "Lookalike domains are not treated as Instagram")

        // Regression (Cet8cFQrmZs): a 6-slide carousel previewed
        // as 12 because REST children spell id "<pk>_<userPk>"
        // while GraphQL children spell it "<pk>", so the resolve
        // race merged both surfaces without collapsing slides.
        var restItems: [MediaItem] = []
        var restSeen = Set<String>()
        let restCarousel: [String: Any] = [
            "media_type": 8, "code": "Cet8cFQrmZs",
            "carousel_media": (1...6).map { i in
                ["media_type": 1, "id": "290000000000000000\(i)_424242",
                 "pk": 2900000000000000000 + i,
                 "image_versions2": ["candidates": [[
                    "url": "https://scontent.cdninstagram.com/v/t51.2885-15/slide\(i).jpg?sig=rest",
                    "width": 1080, "height": 1350]]]] as [String: Any]
            },
        ]
        collectMedia(restCarousel, into: &restItems, seen: &restSeen)
        var gqlItems: [MediaItem] = []
        var gqlSeen = Set<String>()
        let gqlCarousel: [String: Any] = [
            "__typename": "GraphSidecar", "shortcode": "Cet8cFQrmZs",
            "edge_sidecar_to_children": ["edges": (1...6).map { i in
                ["node": ["__typename": "GraphImage",
                          "id": "290000000000000000\(i)",
                          "display_url": "https://scontent-ams.cdninstagram.com/v/t51.2885-15/slide\(i).jpg?sig=gql"]]
            }],
        ]
        collectMedia(gqlCarousel, into: &gqlItems, seen: &gqlSeen)
        expect(restItems.count == 6 && gqlItems.count == 6,
               "Each surface alone yields the 6 carousel slides")
        expect(uniqueMediaItems(restItems + gqlItems).count == 6,
               "REST + GraphQL copies of one carousel collapse to 6, not 12")
        let respelled = [
            MediaItem(kind: .picture, url: "https://a.cdninstagram.com/x/one.jpg?s=1",
                      shortcode: "Cet8cFQrmZs", mediaId: "111_222"),
            MediaItem(kind: .picture, url: "https://b.cdninstagram.com/x/one.jpg?s=2",
                      shortcode: "Cet8cFQrmZs", mediaId: "111"),
            MediaItem(kind: .picture, url: "https://a.cdninstagram.com/x/two.jpg?s=1",
                      shortcode: "Cet8cFQrmZs", mediaId: "333_222"),
        ]
        expect(uniqueMediaItems(respelled).count == 2,
               "Respelled media IDs and shared CDN paths collapse, distinct slides stay")

        // Regression (@iammirvge): a 2-item post previewed as 5
        // with a reel cover inside. Suggested/neighbouring media
        // (foreign or empty shortcode) must never join the post.
        let mixedPreview = [
            MediaItem(kind: .picture, url: "https://cdninstagram.com/p/one.jpg",
                      shortcode: "TargetPost1", mediaId: "11"),
            MediaItem(kind: .picture, url: "https://cdninstagram.com/p/two.jpg",
                      shortcode: "TargetPost1", mediaId: "12"),
            MediaItem(kind: .picture, url: "https://cdninstagram.com/cover/reel.jpg",
                      shortcode: "", mediaId: "99"),
            MediaItem(kind: .video, url: "https://cdninstagram.com/v/reel.mp4",
                      shortcode: "ForeignReel", mediaId: "98",
                      thumbUrl: "https://cdninstagram.com/cover/reel.jpg",
                      category: .reels),
            MediaItem(kind: .picture, url: "https://cdninstagram.com/p/other.jpg",
                      shortcode: "OtherPost22", mediaId: "97"),
        ]
        expect(scopedToPost(mixedPreview, shortcode: "TargetPost1").count == 2,
               "Preview scope keeps only the target post's 2 items, not 5")
        expect(uniqueMediaItems(mixedPreview).count == 4,
               "Reel cover picture drops even with empty shortcode")
        let mirrorOnly = [
            MediaItem(kind: .picture, url: "https://cdninstagram.com/p/a.jpg"),
            MediaItem(kind: .picture, url: "https://cdninstagram.com/p/b.jpg"),
        ]
        expect(scopedToPost(mirrorOnly, shortcode: "TargetPost1").isEmpty,
               "Unknown-shortcode media is rejected for a targeted post preview")
        let postAPlusForeignB = [
            MediaItem(kind: .picture, url: "https://cdninstagram.com/a/1.jpg",
                      shortcode: "PostA", mediaId: "A1"),
            MediaItem(kind: .picture, url: "https://cdninstagram.com/a/2.jpg",
                      shortcode: "PostA", mediaId: "A2"),
            MediaItem(kind: .picture, url: "https://cdninstagram.com/b/1.jpg",
                      shortcode: "PostB", mediaId: "B1"),
            MediaItem(kind: .picture, url: "https://cdninstagram.com/b/2.jpg",
                      shortcode: "", mediaId: "B2"),
        ]
        let postAPreview = uniqueMediaItems(
            scopedToPost(postAPlusForeignB, shortcode: "PostA"))
        expect(postAPreview.count == 2
               && postAPreview.allSatisfy { $0.shortcode == "PostA" },
               "Regression: Post A preview keeps exactly its 2 items when Post B media is mixed in")
        expect(mixedPreview[3].with(shortcode: "TargetPost1").shortcode == "ForeignReel",
               "with(shortcode:) never restamps foreign media as the target")
        let posterStamped = uniqueMediaItems([
            MediaItem(kind: .picture, url: "https://cdninstagram.com/cover/x.jpg",
                       shortcode: "SomeReel123", category: .reels),
        ])
        expect(posterStamped.isEmpty,
               "A picture stamped as a Reel is a poster, never an item")

        // Page payload: target carousel (2) + suggested reel cover
        // with no code + foreign post, all in one blob.
        let mixedPage = #"<html><script type="application/json">{"data":{"xdt_api__v1__media__shortcode__web_info":{"items":[{"code":"TargetPost1","media_type":8,"carousel_media":[{"media_type":1,"pk":11,"image_versions2":{"candidates":[{"url":"https://cdninstagram.com/p/one.jpg","width":1080,"height":1350}]}},{"media_type":1,"pk":12,"image_versions2":{"candidates":[{"url":"https://cdninstagram.com/p/two.jpg","width":1080,"height":1350}]}}]}]},"suggested":[{"__typename":"GraphImage","display_url":"https://cdninstagram.com/cover/reel.jpg"},{"__typename":"GraphImage","shortcode":"OtherPost22","display_url":"https://cdninstagram.com/p/other.jpg"}]}}</script></html>"#
        let mixedItems = itemsFromHtml(mixedPage, route: "fixture",
                                       targetCode: "TargetPost1", hint: .posts)
        expect(mixedItems.count == 2,
               "Suggested media in page payload does not enter the post preview")

        print("All core regression checks passed.")
    }
}
