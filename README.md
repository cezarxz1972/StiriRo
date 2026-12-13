# ȘtiriRO

A lightweight, native macOS news reader (Swift 6 + SwiftUI, macOS 27) that ranks Romanian news
from Digi24, Știrile ProTV, Observator, Agerpres, Kanal D and HotNews by editorial importance, with no ads.

## Sources (verified with curl, December 2026)

| Outlet | Article list | Images | Video in articles |
|---|---|---|---|
| Digi24 | RSS `digi24.ro/rss` | RSS enclosure | JSON-LD `VideoObject` MP4 → AVPlayer |
| Știrile ProTV | RSS `rss.stirileprotv.ro` | RSS enclosure | JSON-LD MP4 → AVPlayer, `/video/play/…/EMBED/` fallback |
| Observator | RSS `observatornews.ro/rss/` | RSS enclosure | JSON-LD embed (`guid.php`) → embed player |
| Agerpres | Homepage (its `/rss` redirects to a third-party proxy, so it is not used) | Homepage cards | Facebook/YouTube iframes → embed player |
| Kanal D | RSS `kanald.ro/feed` | RSS enclosure | JSON-LD MP4 → AVPlayer, `/video-embed/` fallback |
| HotNews | RSS `hotnews.ro/feed` | Homepage cards, then `og:image` for the rest | Iframes when present |

Cards only show a "▶ Video" badge (from the headline/URL, or once a page is known to have video); nothing is preloaded. The reader shows a poster until you press play, never autoplays, and stops and releases the player (AVPlayer or WKWebView) when you leave the article.

### Video playback safety

- Streams play in an AppKit `AVPlayerView` (`Video/PlayerHostView.swift`, wrapped by `StreamPlayerView`). SwiftUI's `VideoPlayer` is not used anywhere: importing AVKit and SwiftUI in the same file pulls in the `_AVKit_SwiftUI` overlay, which crashed (`SIGABRT` in `__swift_instantiateGenericMetadata`) because SwiftPM builds without Xcode did not load AVKit. `PlayerHostView.swift` therefore imports AVKit without SwiftUI, and `Package.swift` links AVKit, AVFoundation and WebKit explicitly.
- AVPlayerItem KVO and failure notifications are created in `nonisolated` helpers, so they never run main-actor-isolated closures off the main thread (`dispatch_assert_queue_fail`). A 15 s watchdog turns a stalled stream into a fallback.
- Every video URL goes through `VideoURLNormalizer` (protocol-relative, relative, `&amp;amp;`, `\/`, spaces, non-web schemes). Malformed URLs give nil, never a trap.
- Embeds use a main-actor `WKNavigationDelegate`/`WKUIDelegate`: popups and `target="_blank"` open in the browser instead of new windows, JS dialogs never hang, load failures and WebContent crashes show the "Deschide videoclipul în Safari" card, and the page reloads only when its URL changes.
- Teardown on leaving the article: pause, `replaceCurrentItem(with: nil)`, observers removed, `stopLoading()`, delegates cleared, rule lists removed.

## Search, Latest and authors

- **Search (`Caută`)** looks through every locally stored article first (feed cache, saved, history and earlier archive hits) with no date limit, diacritic- and case-insensitive over title, summary, author and source. After 400 ms it queries all six outlets' archives at once (7 s budget each): Digi24 `/cautare?q=&p=`, HotNews WordPress REST, Observator `/articole-despre/<termeni>/?p=`, ProTV `/cautare/?q=` (topic-page fallback), Agerpres `/search?q=`, Kanal D `/?s=`. The Digi24, HotNews and Observator endpoints were checked in December 2026. The ProTV, Agerpres and Kanal D result pages could not be fetched from the build environment, so the shared listing parser reads them (see `ArchiveSearchProvider`). Results can be filtered by source and match mode, sorted, and paged.
- **Date archive search**: typing one calendar day (`5 dec 2023`, `5 decembrie 2023`, `05.12.2023`, `2023-12-05`, `ieri`, `azi`, `alaltăieri`, optionally with keywords such as `5 dec 2023 buget`) fetches that exact Europe/Bucharest day from every outlet's real archive (8 s budget each), not a keyword search: HotNews WordPress `after`/`before` window, Digi24 monthly sitemaps, ProTV monthly sitemaps, Observator's numbered sitemaps (binary search with HTTP Range probes), Agerpres's weekday digest `/stirile-zilei/<n>`, Kanal D yearly gzip sitemaps (news sitemap for recent days). Results are strictly filtered to the day; `◀ Ziua anterioară` / `Ziua următoare ▶` step day by day, and outlets without a public archive for that day get a quiet note (see `DateArchiveProvider`).
- **Latest** (pinned at the bottom of the sidebar) fetches each outlet's RSS and its latest listing page at the same time with a true force-refresh (5 s budget each). Items are deduplicated by canonical URL and sorted newest first to the second, with no ranking. Auto-refresh every 60 s is optional and runs only while Latest is visible, the window is focused and Low Power Mode is off.
- **⌘R / Refresh** bypasses every cache (`reloadIgnoringLocalAndRemoteCacheData`, `Cache-Control: no-cache`, `Pragma: no-cache`, no ETags).
- **Authors** come from RSS `dc:creator`, then JSON-LD, then meta tags, then byline selectors. A named journalist always beats a desk byline. A background queue (at most 3 requests at once, paused when hidden or in Low Power Mode) fills in missing bylines and stores them permanently.

## Checking StiriCore on Linux

StiriCore and its tests also build with the Linux Swift 6.4 toolchain (`#if canImport(FoundationNetworking/FoundationXML)`). The image pipeline (ImageIO) and the app target need macOS.
