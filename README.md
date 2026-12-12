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

## Provider logos

`scripts/logo-sources/` holds each outlet's own logo files, downloaded from its site header/favicon (Digi24 CSS, ProTV `header-logo.svg`, Observator `observator-logo.svg` and symbol, Agerpres light/dark PNGs and favicon, Kanal D `logo_kanald.svg`, HotNews inline SVG symbol and favicon). `swift scripts/rasterize-logos.swift scripts/logo-sources Sources/StiriRO/Resources/Logos` renders them as trimmed 160 px PNGs bundled with the app. In Dark Mode, logos with dark artwork sit on a small white plate and Agerpres uses its official dark variant. The logos remain the property of their owners and are used only to identify each article's source.

## Build, test, package

```bash
swift build                 # debug build
./scripts/test.sh           # swift test, retried up to 3× (see "Known toolchain quirks")
./scripts/package.sh        # release StiriRO.app in this folder (CONFIG=debug for a debug bundle)
open StiriRO.app
```

## Architecture

- `StiriCore` (library, fully unit-tested)
  - `Parsing/`: RSS 2.0 parser (CDATA, enclosure, media:content), date parsing, category classification, noise filter ((P), P:, advertorials, horoscopes), homepage prominence parsing.
  - `Ranking/`: diacritic-folded tokens, Romanian stopwords, prefix-6 stems, IDF-weighted similarity, cross-source union-find clustering within 12 h, same-source dedup, and the importance score (convergence + homepage prominence + exponential recency decay − noise penalty).
  - `Networking/`: ephemeral URLSession, conditional GET (ETag / If-Modified-Since), parallel fetch with per-source fault tolerance.
  - `Extraction/`: SwiftSoup reader with per-source rules, then a JSON-LD fallback, then the densest-paragraph heuristic, then the RSS summary.
  - `Persistence/`: SQLite3 (WAL): articles, saved items, history, extracted text and validators. Pruned after 7 days; saved items are kept.
  - `Images/`: actor pipeline using ImageIO thumbnails, a strict LRU memory cache (20 MB / 40 images) and a 100 MB LRU disk cache.
- `StiriRO` (app): `@Observable` `AppModel`, NavigationSplitView UI, reader, ad-blocked web mode (WKContentRuleList, torn down on exit), and settings.

Refresh is paused when the window is hidden, minimized or occluded, and in Low Power Mode. Image memory is purged on memory pressure and when the app is hidden.

Note: none of the three outlets currently send `ETag` or `Last-Modified`, so conditional requests mostly fall back to full downloads. The code handles both cases.

## Known toolchain quirks (Command Line Tools only, no Xcode)

- **`@State` macro unavailable.** The CLT toolchain lacks the `SwiftUIMacros` plugin, so view state is declared with the `State<T>` property-wrapper type directly, plus a computed accessor:

  ```swift
  private let fooState = State<Int>(initialValue: 0)
  private var foo: Int {
      get { fooState.wrappedValue }
      nonmutating set { fooState.wrappedValue = newValue }
  }
  // binding: fooState.projectedValue
  ```

  With Xcode installed you can switch these back to `@State private var foo = 0`.
- **SwiftData macros are unavailable**, so persistence uses SQLite3 directly.
- **No `actool`**, so the accent color is registered at launch (`AppleAccentColor`) instead of coming from an asset catalog.
- **Swift Testing flake**: after source edits, `swift test` sometimes fails with `plugin for module 'TestingMacros' not found`. A second run passes, which is why `scripts/test.sh` retries.
- Linker warnings about missing `CommandLineTools/Developer/...` search paths come from the toolchain, not from the project.

## Icon

`scripts/make-icon.swift` draws the original app icon (a crimson rounded square with a folded white page) with CoreGraphics. `package.sh` turns it into `AppIcon.icns`.

## Design system (apple-design skill)

`Sources/StiriRO/Design/` holds the motion and type tokens taken from Apple's fluid-interface and UI-typography guidance:

- **Motion.swift**: critically damped springs (damping 1.0, response 0.18–0.4 s) for press, hover and arrival. No bounce, because nothing in the app is thrown. Under Reduce Motion these become 0.2 s cross-fades and scale effects are dropped.
- **Typography.swift**: size-specific tracking (about −0.022 em at display sizes, 0 at body size) and tight leading on headlines, applied through `displayFont(size:weight:)`.
- Cards respond on mouse-down (scale 0.98 plus slight dimming), cancel if the pointer drags more than 10 pt, and open on release. Borders strengthen under Increase Contrast.
- Feeds use a soft scroll-edge effect under the floating glass toolbar instead of a hard divider. The refresh symbol rotates while a refresh runs, as status feedback.
