# Design

DevBar's visual language. The approved reference is a clickable mockup with example data (interne Unterlagen, nicht veröffentlicht). When the app and this file disagree, this file wins; when this file and the mockup disagree, ask.

## Principles

- **Read at a glance, act in one click.** The panel answers "what is running right now, and is anything stuck?" before anything else.
- **Calm by default.** Warm neutral surfaces, system typography, color only where it carries meaning. No glow, no gradients in the panel.
- **Never color alone.** Every state has its own symbol shape and a text; color only reinforces it.
- **Honest data.** Unknown is shown as unknown ("Job unbekannt"), stale data says so ("Stand 10:31"), errors are short German sentences, never raw tool output.
- **Native first.** SF Symbols, system colors, system materials and controls; light and dark follow the system setting.

## Panel structure

Width 400 pt. Three levels:

1. **Overview** (start page)
   - Four tiles in one row, equal width: **Simulatoren**, **CI** (GitHub runs and the runners of this Mac), **Builds** (local build queue), **Server** (dev servers). Each tile: area icon on its area color, count, label, and one sub line: "N aktiv", "ruhig", or "Stand HH:MM" with a small warning symbol when the area's data is stale or unreadable ("nicht lesbar" if it never read completely; "lädt …" before the first read).
   - Below: **Läuft gerade**, one list across all areas: used simulators, busy runners, running or waiting builds and runs, dev servers. Order: problem, waiting, running; dev servers last; within a level the newest first. A small dot in the area color in front of the name shows where an entry comes from.
2. **Area page**: a click on a tile slides it in; "‹ Übersicht" or Esc goes back. The CI page lists the runners of this Mac first, each busy runner with the run and job it works on, then the other runs on GitHub.
3. **Detail**: a click on a row expands it in place (process, project, scheme, branch, since when). Nothing important is truncated; long values wrap in the detail.

Empty states are one line ("Gerade läuft nichts.", "Kein Dev-Server aktiv."). The footer keeps "Beim Login starten" and "DevBar beenden".

## Row grid

Every row is one line on a fixed grid, so the same control sits at the same x position in every row:

| Column | Width | Content |
|---|---|---|
| Status | 22 pt | status symbol (see below) |
| Text | flexible | name (truncates last), short state in secondary color, disclosure chevron |
| Action 1 | 28 pt | optional button, otherwise empty space |
| Action 2 | 28 pt | optional button, otherwise empty space |

Row height at least 30 pt, 8 pt column gap, 7 pt corner radius, hover background on the whole row. Buttons: 26 pt hit area, secondary color, accent on hover, red on hover for ending actions. Ending actions (shut down, stop, cancel) confirm inline below the row; the confirmation names the action ("Simulator beenden?").

## Color

Two independent layers. Use SwiftUI system colors so light and dark adapt automatically.

**Area colors** (tile icon, page title icon, origin dot). Never used for state.

| Area | System color |
|---|---|
| Simulatoren | `.indigo` |
| CI | `.purple` |
| Builds | `.teal` |
| Server | `.brown` |

**State colors** (row status symbol, menu bar dot). Each state has its own SF Symbol:

| State | Symbol | Color | Text |
|---|---|---|---|
| bereit | `checkmark.circle` | `.green` | bereit |
| läuft | `play.circle.fill` | `.blue` | läuft / what it does |
| wartet | `clock` | `.orange` | wartet |
| Problem | `exclamationmark.triangle` | `.orange` | short reason |
| ruhig | `circle` | `.secondary` | ruhig |

Red is reserved for destructive hover and confirmation buttons; there is no red state yet. The confirmation button is white text on a dark red that keeps at least 4.5:1 in light and dark (the bright dark-mode `.red` does not).

Tile and title icons are white glyphs on the area color; where a system color is too light for that (teal in dark mode), use a darker shade so the glyph keeps at least 3:1.

**Area icons:** `iphone`, `arrow.triangle.2.circlepath`, `hammer`, `network`. **Action icons:** `macwindow` (show simulator), `power` (shut down simulator), `stop.circle` (cancel run, stop server), `arrow.up.right.square` (open in browser).

## Menu bar

Template icon in the shape of the approved menu bar glyph (monochrome, macOS tints it). The app adds:

- a status mark for the worst state: an orange ring if anything waits or a section has a problem, a filled blue disc if anything runs, none when idle;
- the number of entries in "Läuft gerade" next to the icon, hidden at zero.

A stale or unreadable area counts like a problem (orange, even with an empty list, because "nothing runs" would be a promise the data cannot keep). Before the first read there is no dot. The two marks differ in shape as well as color, because state is never conveyed by color alone: running is a filled blue disc, attention is a hollow orange ring of the same outer size (1.5 pt stroke). A colorblind user sees "disc" against "ring" against "nothing"; the count and the accessibility label carry the same in words.

The accessibility label says the same in words ("DevBar, 3 aktiv, eine wartet", "DevBar, ruhig", "DevBar, Daten teilweise veraltet").

## Logo

Direction A "Statusleiste": four rounded bars in the area colors and a blue running mark on a warm light square (`Resources/AppIcon.svg`, the single source; `scripts/build-app.sh` turns it into `AppIcon.icns`). Used as the app icon; the menu bar uses the simplified template icon.

## Text

- UI language German; short, concrete, no jargon from the underlying tools.
- Errors: what happened plus what follows, e.g. "GitHub-Kontingent aufgebraucht · wieder frei ab 10:50". The full tool output is not shown in the panel.
- Who uses something: the real program, not the shell it runs in ("xcodebuild", not "zsh"); the shell appears only in the detail.
- Times: "seit 3 min" in rows, clock time in the detail.

## Accessibility

- Every control has a label naming the action and its target; rows expose name and state.
- Full keyboard use: tiles and rows are focusable, Return toggles a row, Esc closes a confirmation, then goes back to the overview.
- Text uses system text styles (Dynamic Type where macOS supports it); contrast at least 4.5:1 for text.
- Respect Reduce Motion: the page slide and chevron rotation become a cross-fade or no animation.
