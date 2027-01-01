# The sidebar of Apple News in NewsRo

**Why.** Cezar asked for NewsRo's sidebar to be exactly Apple News': colours, logo, animations.

**Measured on** two Retina screenshots of Apple News from Cezar's Mac and on Apple News itself on a
GitHub macOS 27 runner (Dark, Light, a story open, another app in front, a film of a section folding).

| What | Apple News |
|---|---|
| Row height | 32 pt, 40 pt with large sidebar icons |
| Titles | 13 / 15 pt; section titles 11 pt bold, grey |
| Selection | instant; pink on the page, grey under a story |
| Pink | Dark: P3 (255, 79, 119). Light: sRGB (255, 45, 85) |
| Another app in front | symbols and titles grey, tiles dimmed |
| Folding | 0.25 s ease in and out, rows slide under the title, no fade |
| Sections | black symbol on a white 20 pt tile |
| Not there | search field, sidebar button, pinned footer |

**Approaches.** (1) Keep `List` and recolour it: the selection follows the system accent and the keyboard
focus, so it cannot be right. (2) Reach into the `NSTableView` under it: SwiftUI resets it. (3) Lay out the
rows ourselves: chosen; arrow keys, VoiceOver and reordering are then ours to provide.

**What follows from it.** Search becomes a row and a page (⌘K, Esc goes back). Latest becomes a row under
Astăzi. The time of the last update moves to the tooltip of the refresh button. Pages keep their red.

**Logo.** The repository is public and the icon is not in it, so the mark is cut out of the installed
icon when the app starts.
