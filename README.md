# IGDL (SwiftUI)

Native iOS Instagram downloader. Paste a post/reel/story link or
open a profile, preview, download. Public content only — private
or gated media is not bypassed, and Instagram's own rate limits
apply.

- Download / Profile / Library / Settings, floating glass dock
- Profile: picture, stories, highlights, bulk (all/pictures/videos)
- Library filter: Posts / Reels / Stories
- Downloads stay in the app; saving to Photos is off by default
  (Settings toggle)

Build: push to GitHub, the workflow produces an unsigned
`IGDL.ipa` artifact (and a release). Bundle `com.igdl.app`,
iOS 16.1+, no external dependencies.
