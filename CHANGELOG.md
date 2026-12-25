# Changelog

## IGDL Media Studio refresh

### Media pipeline
- Added canonical media identities and shared de-duplication across source extraction, race merging, preview state and resolved cache.
- Kept Reel posters as thumbnails only; poster-only Reel payloads no longer fall back into Posts.
- Required explicit node evidence for Clips/Reels in profile parsing; feed videos stay in Posts unless their own metadata proves they are clips.
- Preserved carousel child identity, including video slides, and merged profile pages by shortcode.
- Prevented repeated Pagination shortcodes from creating duplicate grid cells or bulk-download jobs.
- Isolated expected carousel count and gated state per extraction request.
- Added a bounded merge grace window for authoritative media results.

### Preview and images
- Removed the double image layer from remote image preview.
- Reset image and zoom state on source changes, ignore cancelled image loads, and clamp pan offsets to the visible image bounds.
- Clamp the initial preview page against the normalized item count.
- Added a bounded LRU-style resolved-media cache.

### Networking and account safety
- Added single-flight Instagram session handshake and removed the fake fallback LSD token.
- Snapshot active account identity and cookies together for each request.
- Preserve existing Keychain data when an update fails; check Keychain status before showing account-add success.
- Restrict automatic account switching to repeated 401 authentication failures.
- Never rotate accounts for 403 or 429; 429 applies a shared backoff across Instagram routes.
- Validate Instagram hostnames when classifying profile, post and Reel URLs.

### Product design
- Introduced the IGDL Media Studio visual system: studio canvas, glow/grid treatment, glass panels, lime actions and compact editorial labels.
- Refreshed Studio, Creator, Library and Settings surfaces.
- Rebuilt the floating dock with accessible native buttons and selection feedback.
- Added VoiceOver labels/hints to media grids and hid inactive tab content from the accessibility tree.
- Updated the app display name to **IGDL Studio**.

### Quality checks
- Added a Foundation-only regression suite and shell runner.
- Added the regression runner to the macOS GitHub Actions workflow before the iOS build.
