# IGDL

Anonymous **public** Instagram downloader as a Flutter app, with the
NOIR/VXTUBE glass design (matte black, signal red, Liquid Glass dock).
The engine is a Dart port of `igdl.py` — same surfaces, same rules.

## Features

- **Download tab** — paste a post / reel / story / highlight link
  (or a `@username`), resolve, preview, select, download.
  Clipboard link is detected when you open the app.
- **Profile tab** — profile card (posts/followers/following),
  profile picture HD, current stories, highlights, bulk stories,
  and **bulk download** (all / pictures / videos, posts + reels tab,
  pagination, resume state so finished posts are skipped).
- **Library tab** — everything downloaded in-app: filter by
  pictures/videos/folder, multi-select share / save to Photos /
  delete, full-screen preview with zoom and a glass video player.
- **Settings** — save to Photos + album name, skip existing,
  parallel downloads, bulk limit, dark theme, Liquid Glass toggle,
  storage.
- **Saving** — files land in the in-app Library and (optionally)
  in Photos, in an `IGDL` album. Download progress shows in a
  **Live Activity** (lock screen / Dynamic Island) on iOS.
- **Probe** — run every surface for a post and see exactly what
  each one answered.

## Engine (ported from igdl.py)

Surfaces race in parallel; the first complete authoritative answer
wins, embed-style answers get a short grace period so a 1-picture
embed cannot mask a carousel, and `og:image` (cropped slide 1) is a
last resort only:

`polaris_page` · `graphql` (harvested doc_ids + known fallbacks) ·
`embed_captioned` · `media_api` · `embed` · `savefrom` · `interapi` ·
`indown` · `snapsave` · `og_meta`

Page requests are browser-navigation-shaped, API requests are
web-app-shaped — sending API headers on a page URL makes Instagram
answer with an empty JS shell. Anonymous cookies (csrftoken, LSD)
are kept for GraphQL. Profile uses the SSR
`xig_user_by_username` + `polaris_ordered_timeline_connection`,
posts-tab pagination, and the clips connection for reels.

Only media Instagram returns to logged-out visitors. Private,
age/region-gated and login-walled content is **not** bypassed, and
Instagram's per-connection rate limit still applies — there is no
"unlimited".

## Build

GitHub Actions (`.github/workflows/build.yml`) builds both:

- **iOS**: unsigned `IGDL.ipa` artifact (sideload with
  AltStore/Sideloadly/your usual signer). Bundle id `com.igdl.app`,
  deployment target 16.1, Live Activity + home-screen widget
  extension included.
- **Android**: release `app-release.apk` artifact.

Push to `main` or run the workflow manually, then download the
artifact. Locally: `flutter pub get && flutter run`.

Deep link: `igdl://download?url=<instagram link>`.
