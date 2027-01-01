# NewsRo for iPhone (web app)

The NewsRo Mac app as a home-screen web app for iPhone: an Apple News–style feed from Digi24, Știrile ProTV,
Observator, Agerpres, Kanal D and HotNews, ranked by cross-source importance, with an ad-free reader, video,
full-archive search, the Latest wire, authors, saved articles and history. It works in light and dark mode
and keeps the last feed for offline reading.

The parsing, ranking and extraction logic is a JavaScript port of `Sources/StiriCore` (same verified endpoints,
outlet URL patterns, CSS rules and ranking weights), checked against the same saved pages as the Swift tests.

## How it is built

- `public/`: the app (plain HTML, CSS and JavaScript, no build step), manifest, service worker, icons and outlet logos.
- `api/`: four serverless functions. The news sites block cross-origin requests from the browser, so the server fetches them.
  - `GET /api/feed`: all feeds and homepages, deduplicated, clustered and ranked (cached at the edge for 2 minutes).
  - `GET /api/article?url=`: the clean article (text, images, author, video). Only URLs on the six outlets are fetched.
  - `GET /api/latest`: RSS plus each outlet's listing page, newest first, to the second when the outlet gives seconds.
  - `GET /api/search?q=&page=&sources=&mode=`: each outlet's archive. `mode=author` reads reporters' pages. A year in the
    query ("buget 2023") searches that year. The app asks one request per outlet and shows each answer as it arrives.
- `lib/`: the port of StiriCore (`text`, `dates`, `parse`, `ranking`, `extract`, `services`) and the archive search (below).

## Archive search

`lib/archive.js` asks each outlet only through addresses its robots.txt allows, the same ones as the Mac app:

| Outlet | Subject | Year in the query | Reporter |
| --- | --- | --- | --- |
| Știrile ProTV | subject pages picked from `sitemap-tags.xml` | monthly sitemaps (2017+), subject pages before | `/autor/` |
| Digi24 | `/cautare` (allowed) | monthly sitemaps | author page |
| Observator | subject pages | subject pages | author page (`lib/observator-authors.js`) |
| HotNews | WordPress REST | REST with dates | REST |
| Kanal D | yearly sitemaps | yearly sitemaps (2017+) | author page |
| Agerpres | recent section pages only | not available | not available |

- **Never use** `stirileprotv.ro/cautare`, `agerpres.ro/search`, `observatornews.ro` search or `kanald.ro/cauta`: robots.txt
  disallows them. A refusal (403, 429, browser check) is reported as `refused` and is not worked around.
- `lib/pace.js` keeps stirileprotv.ro at 16 pages per 62 seconds, 2 at a time, for each running server. When they are spent the
  answer says `paused` and `retryIn`, and the app asks again by itself.
- 404 means "no results". Observator and Kanal D answer an unknown subject with their front page; `isFrontPage` recognises it.
- `lib/cards.js` reads a listing page, `lib/sitemaps.js` a sitemap. A story without a date stays without one.
- `public/search-core.js` (words, endings, years, order, duplicates) is shared by the server and the phone.

## Deploy (Vercel, free)

1. On [vercel.com/new](https://vercel.com/new), continue with GitHub and import `cezarxz1972/stiriro`.
2. Tap **Deploy**. Nothing needs changing: `vercel.json` in the repository root points Vercel at `web/`.
   (Setting **Root Directory** to `web` also works; then `web/vercel.json` applies. Keep the two files' headers and region in step.)

Every push to `main` is published automatically. Functions run in Frankfurt (`fra1`), close to the outlets, and
the site asks search engines not to index it (`X-Robots-Tag: noindex`), but anyone who has the address can open it.

## Install on iPhone

Open the site in Safari, tap **Share**, then **Add to Home Screen**, then **Add**. NewsRo opens full screen with the crimson icon.

### With your own icon

Open `/iconita.html` in Safari, choose a picture, then add to the Home Screen from that page. The picture is resized on
the phone and set as a `data:` touch icon: it is never uploaded and is not part of this repository. The app itself
still opens at `/`.

## Develop and test

```sh
cd web
npm install
npm test                    # parsing, ranking, extraction and dates against Tests/StiriCoreTests/Fixtures
npm run dev                 # http://localhost:3000 with live sites
FIXTURES=1 npm run dev      # serves the saved fixture pages instead of the live sites
```
