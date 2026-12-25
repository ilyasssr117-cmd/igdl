# IGDL Media Studio — engineering notes

## 1. Classification is source-first

`MediaKind` answers **what is downloaded** (`picture` or `video`). `MediaCategory` answers **where it belongs** (`posts`, `reels`, `stories`). Do not infer category from a file extension, MIME type, `media_type == 2`, or the presence of a video URL alone.

Current evidence policy:

| Evidence | Category |
|---|---|
| Story or Highlight source | Stories |
| `product_type` is `clips` or `igtv` | Reels |
| `_reel == true` | Reels |
| Explicit `/reel/{shortcode}` link context | Reels hint when source metadata is absent |
| Ordinary feed video (`media_type == 2`) without Reel evidence | Posts |
| `GraphSidecar` / carousel parent | Posts; children stay separate |
| Ordinary image | Posts |

A Reel is expected to resolve to its playable video. The `display_url` / poster URL belongs in `thumbUrl`, not in the downloadable `items` list. If a source proves that an item is a Reel but does not provide a playable video, the resolver should return no downloadable image rather than silently converting the cover into a Post.

## 2. Canonical media identity

`MediaItem.key` prefers a stable media ID. This is important because the same Instagram media object can be exposed through multiple signed CDN URLs or image renditions. A metadata-proved Reel uses its shortcode as the media-level identity because mirror services can return multiple rendition URLs for a single video.

Carousel children have their own media IDs. Never de-duplicate carousel slides by the parent shortcode: doing so collapses the entire carousel into one item.

`uniqueMediaItems(_:)` is the shared normalization path used by extraction, race merging, preview state and the resolved cache. If any source proves a Reel video for a shortcode, image copies with that same shortcode are treated as posters and removed from the page list. Metadata is merged rather than thrown away.

`uniqueGridPosts(_:)` merges profile pages by shortcode. It retains stronger metadata from later surfaces (for example, a clips connection can upgrade a timeline entry) without creating a duplicate grid cell or bulk-download task.

## 3. Extraction pipeline

1. Parse the submitted URL and preserve its source context.
2. Fetch candidate Instagram surfaces and collect structured nodes.
3. Normalize each node into media kind, category, media ID, shortcode, playable URL and thumbnail URL.
4. Reject poster-only Reel nodes before they enter the media list.
5. Merge items from candidate sources by canonical identity.
6. Apply category-aware final filtering before building Preview or Download tasks.

`ResolveContext` is per `resolvePost` call. Expected carousel count and login-wall signals must not be stored as mutable properties shared by the `Engine`, because two previews can resolve at the same time. Account cookies and active identity are also read as one locked snapshot so a request cannot mix the cookies of one account with the identity of another.

`RaceState` merges each source result. A complete authoritative result gets a short merge window for stronger metadata from another source; the resolver does not wait indefinitely for every optional mirror service. The global deadline remains a final bound. A 429 sets a shared network backoff across all Instagram routes; it is not cleared by changing accounts. Optional account rotation is limited to repeated 401 authentication failures and never treats 403/429 as something to evade.

## 4. Profile pipeline

Profile timeline, posts-tab pagination and clips-tab responses can describe the same shortcode with different metadata. Merge all batches by shortcode. A clips connection can include feed videos, so the connection name or `include_feed_video` flag alone is not proof that a particular video is a Reel. The node must carry Reel evidence.

A repeated username search should keep the already-loaded profile and avoid a new request. Pagination should stop on empty or non-progressing pages and should only append shortcodes that have not already been seen.

## 5. Preview and image loading

- A single visible image layer is used in `ZoomableImage`; the thumbnail is a loading fallback, not a second permanent layer under the full-resolution image.
- Changing candidates resets old image state and zoom offsets. A cancelled task cannot overwrite the next image.
- Zoom/pan offsets are clamped to the viewport to keep the image bounded.
- The initial preview index is clamped against the normalized (de-duplicated) item list, not the raw source count.
- Profile and Library grid buttons expose media type, owner/file information and interaction hints to VoiceOver.
- `RemoteImage` clears an old bitmap when its URL candidates change and the next candidate is not already cached.

## 6. UI design system

`StudioComponents.swift` provides the shared Studio background, logo lockup, eyebrow, glass panel, pill, primary action and metric components. `Theme.swift` carries dynamic light/dark colors. The dock uses actual `Button` controls, and inactive tab trees are hidden from accessibility. Grid actions expose VoiceOver labels and hints.

The design deliberately avoids a web-view aesthetic: native SwiftUI navigation, controls, haptics, SF Symbols, system material and platform media APIs remain in use.

## 7. Regression checks

Run:

```bash
./scripts/run_core_regressions.sh
```

The suite also checks Instagram host validation so a lookalike domain cannot be parsed as an Instagram profile or Reel.

The standalone suite compiles `Models.swift` and `Extract.swift` with Foundation and validates the classification / identity invariants. It is intentionally separate from the app target so it can run on CI without an iOS simulator.

Before release, also run the manual device checklist:

- A Reel shared as `/reel/` and as `/p/` resolves to one video, not a cover image.
- A Feed video without Reel evidence stays in Posts.
- A carousel with photo and video slides retains every distinct slide.
- Repeating a profile username does not launch another lookup.
- Pagination pages with overlapping shortcodes do not create duplicate cells.
- Swiping between preview items never leaves the preceding image layered underneath.
- Pinch/drag stays inside the preview frame.
- Verify the current behavior of Instagram sessions, redirects, 401 and 429 responses with test accounts and conservative request rates.

## 8. Operational limitations

This repository uses Instagram web endpoints that are not a stable public API. A successful compile does not guarantee those endpoints will answer. Test with permitted public content, respect account-level and IP-level rate limits, and do not assume a 200 response means the media payload is complete. No code path here should attempt to bypass a private profile or access restriction.
