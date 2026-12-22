# NewsRO backup format, version 1

One UTF-8 JSON file, written and read by NewsRo for macOS and NewsRO for Windows. The default name is
`NewsRO-Backup-YYYY-MM-DD.json` (day in Bucharest time). The Swift types are in
`Sources/StiriCore/Backup/NewsBackup.swift`.

## Rules

- Field names are camelCase and case-sensitive. Readers ignore fields they do not know.
- Dates are ISO 8601 with a time zone, for example `2026-12-20T12:00:00.000Z`. Readers accept any number of
  fraction digits and any offset. A byte-order mark at the start is allowed.
- A file is refused as a whole, before anything is changed, when it is not JSON, `app` is not `"NewsRO"`,
  `schemaVersion` is higher than the reader knows, a required field is missing, an article or source is
  invalid (only `http` and `https` addresses), or it is larger than 100 MB.
- A change that older readers cannot ignore needs a higher `schemaVersion`.

## Top level (all required except `smartFolders`)

| Field | Type | Notes |
| --- | --- | --- |
| `schemaVersion` | int | `1` |
| `app` | string | `"NewsRO"` |
| `exportedAt` | date | |
| `platform` | string | `"macos"` or `"windows"` |
| `settings` | object | see below |
| `alerts` | object | see below |
| `customSources` | array | in sidebar order |
| `savedArticles` | array | newest first |
| `readHistory` | array of `{ "url", "readAt" }` | canonical URLs, newest first, at most 2,000 |
| `smartFolders` | array, optional | see below |

## `settings` (every field optional)

| Field | Values |
| --- | --- |
| `refreshIntervalMinutes` | `0` (by hand), `15`, `30`, `60` |
| `theme` | `"system"`, `"light"`, `"dark"`; macOS always follows the system and ignores it |
| `readerFontScale` | `0.8` to `1.6` |
| `hideNoise` | bool |
| `disabledSources` | source ids |
| `maxStorageMB` | `40`, `60`, `100` |
| `autoClearInterval` | `"daily"`, `"every3Days"`, `"weekly"`, `"manual"` |
| `quickFilters` | `{ "hardNewsOnly": bool, "hideRead": bool, "hideClickbait": bool (optional) }` |

## `alerts`

`isEnabled` (bool), `keywords` (strings), `watchedSources` (source ids) and `matchMode` (`"keywordOrSource"` or
`"keywordInSources"`) are required. `quietHours` (`{ "startHour": 0-23, "endHour": 0-23 }`) and
`backgroundCheckMinutes` (`0`, `15`, `30`) are optional.

## `customSources`

`id` (`custom:` plus ASCII letters, digits and `-`, at most 80 characters), `name`, `feedURL`, `siteURL`,
`isWordPress` and `isEnabled` are required. `logoURL` and `accentHex` (`#RRGGBB`) are optional. The picture is
not in the file; the importing app downloads it again.

## `smartFolders`

`id`, `name`, `icon` (SF Symbol name), `query`, `sourceIDs`, `categories` (both arrays of ids, empty for all),
`createdAt` (date) and `sortOrder` (int) are required. `authorFilter` is optional.

## `savedArticles`

Built-in source ids: `digi24`, `protv`, `observator`, `agerpres`, `kanald`, `hotnews`. A page opened from any
other site is `web:` plus its domain.

| Field | Required | Notes |
| --- | --- | --- |
| `canonicalURL` | yes | identity on both platforms; the importer computes it again from `url` |
| `url`, `source`, `title`, `summary` | yes | |
| `category` | yes | `actualitate`, `politica`, `economie`, `extern`, `sport`, `techStiinta`, `sanatate`, `educatie`, `divers`; an unknown one becomes `divers` |
| `publishedAt`, `hasVerifiedDate` | yes | when not verified, the date is only a sort key and is never shown |
| `savedAt` | yes | |
| `datePrecision` | no | `"unknown"`, `"day"`, `"minute"`, `"second"` |
| `author`, `imageURL`, `rawCategory`, `isNoise` | no | |
| `bodyText` | no | full plain text, one block per line; missing when the article was never opened |
| `blocks` | no | the same text with structure; preferred over `bodyText` |
| `leadImageURL`, `gallery` | no | |

Each block has a `type`; readers skip types they do not know:

| `type` | Fields |
| --- | --- |
| `paragraph`, `heading`, `quote`, `listItem` | `text` |
| `image` | `url`, `caption`? |
| `table` | `headers`, `rows` (arrays of strings) |
| `callout` | `title`?, `lines` |
| `embedCard` | `platform` (`youtube`, `facebook`, `x`, `instagram`, `tiktok`), `title`, `excerpt`, `url` |

## Import

- **Merge** adds what is missing. Articles are matched by canonical URL and sources by feed address; a local
  copy keeps its headline, name and dates, and only gains offline text it did not have. Alert keywords and
  watched sources are joined; smart folders not here yet are added. Settings do not change.
- **Replace settings** does the same, then takes the file's settings, alert rules, source definitions
  and smart folders. Saved articles and read marks are never deleted.
- When a feed already exists under another id, `source`, `watchedSources`, `disabledSources` and `sourceIDs` are mapped to
  the local id.
- Everything in the database is written in one transaction, and restored articles are searchable at once.
