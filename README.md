# IGDL Media Studio

IGDL is a native SwiftUI media utility for Instagram links and public profile media. The refreshed interface uses a dark studio canvas, electric-lime actions, glass panels and a floating four-destination dock.

## What is included

- **Studio** — paste or enter a post, Reel, carousel, Story or Highlight link; review media before saving.
- **Creator** — inspect a public profile, switch between Posts and metadata-proved Reels, preview a grid and run batch downloads.
- **Library** — browse saved Posts, Reels and Stories, preview, share, save to Photos or delete items.
- **Settings** — appearance, Photos export, optional Instagram sessions and local storage controls.

## Media correctness

- A Reel is a video item. Its cover is thumbnail metadata only and is never emitted as an additional photo page.
- A video is not automatically a Reel. Classification requires source evidence (`product_type=clips` / `igtv`, `_reel=true`, or an explicit Reel-link context). Feed videos remain Posts.
- Carousel children remain separate media items, including video slides.
- Stories and Highlights retain the Stories category.
- Profile batches are merged by shortcode; repeated username searches do not re-fetch an already-open profile.
- Instagram URL parsing validates the actual host rather than matching `instagram.com` as a substring.
- Shared merge helpers normalize duplicate CDN renditions and repeated profile shortcodes without collapsing distinct carousel slides.

## Project structure

| Area | Responsibility |
|---|---|
| `Models.swift` | Media models, canonical identities, category-aware merge / de-duplication |
| `Extract.swift` | URL and Instagram payload parsing, media collection and poster protection |
| `Engine.swift` | Post resolution, source race, per-request metadata and session handshake |
| `ProfileEngine.swift` | Profile, timeline, pagination, Clips connection and Story / Highlight extraction |
| `Net.swift` / `Accounts.swift` | HTTP routing, cookies, cooldowns and optional Keychain sessions |
| `ImageLoader.swift` | Thumbnail loading, downsampling, request coalescing and caches |
| `PreviewView.swift` | Remote and local media previews, video playback and bounded image zoom |
| `DownloadManager.swift` / `Store.swift` | Downloads, local library and persistent preferences |
| `StudioComponents.swift` / `Theme.swift` | Shared Media Studio design system |
| `DownloadView.swift`, `ProfileView.swift`, `LibraryView.swift`, `SettingsView.swift` | Product screens |

See [`ARCHITECTURE.md`](ARCHITECTURE.md) for the media pipeline and regression strategy.

## Requirements

- Xcode on macOS
- iOS 16.1 or later
- Open `IGDL.xcodeproj`, select the `IGDL` scheme and run on an iPhone simulator or device.
- No third-party package dependencies are declared.

## Core regression checks

Run the Foundation-only parser/model regression suite:

```bash
./scripts/run_core_regressions.sh
```

The checks cover Reel poster exclusion, feed-video preservation, carousel slide identity, alternate CDN de-duplication and profile shortcode merging. The GitHub Actions workflow runs this suite before the iOS build.

## Important limitations

Instagram's private web endpoints and response shapes can change without notice. This project does not bypass private-account restrictions or Instagram access controls; availability depends on the content, current session and Instagram's rate limits. External resolver services may have their own availability and privacy policies. HTTP 429 pauses all Instagram routes for a conservative backoff window; it does not trigger account rotation.
