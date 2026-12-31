# Koma Manga Reader

A full-featured manga and manhwa studio for Noctalia with a bar widget, sidebar shelves, live WeebCentral filters, multi-page spreads, smooth auto-scroll, chapter updates, local CBZ reading, and optional AniList sync.

## Plugin

| Field | Value |
| --- | --- |
| ID | `ishan0121/koma-reader` |
| Entries | Bar widget: `bar`; panel: `reader` |

## Requirements

- `python3` to run the local backend (`manga_server.py`).
- `python-curl_cffi` for browser-grade TLS when fetching from WeebCentral.
- `python-requests` as a fallback when `python-curl_cffi` is unavailable.
- `python-pillow` to resize cover thumbnails and reader pages.
- `xdg-user-dir` to locate your Downloads directory (falls back to `~/Downloads`).
- Network access to `weebcentral.com` and its image CDNs (and `graphql.anilist.co` only if you trigger AniList sync).

## Usage

Add the **`Koma Manga Reader`** bar widget (`ishan0121/koma-reader:bar`) to your Noctalia bar:

- **Left-click** toggles the reader panel.
- **Right-click** jumps directly back to your last-read chapter and page.
- Displays a live unread chapter count when **Updates** finds new chapters.

Or open the panel directly via IPC:

```sh
noctalia msg panel-toggle ishan0121/koma-reader:reader
```

### Views & Reader Features

- **Home**: Continue Reading spotlight hero, Recent Sessions, Trending Now, and Fresh Updates.
- **Discover**: Multi-select Wallhaven-style content rating (**`SFW` / `Sketchy` / `NSFW`**), live source-fetched genres/tags, multi-select types (`Manga`, `Manhwa`, `Manhua`, `OEL`), statuses (`Ongoing`, `Complete`, `Hiatus`, `Canceled`), official filter, all 6 sorts, search history, and Surprise Me (`/random`).
- **Updates**: Check saved library series for new chapters and jump straight to the latest release.
- **Library**: Shelves (`Reading`, `Plan to Read`, `Completed`, `On Hold`), custom collections, Grid/List toggle, ratings, search, and quick resume.
- **Local CBZ**: Browse and read offline `.cbz` archives or image folders in `~/Downloads/Manga/` (or your configured `local_dir`).
- **History & Bookmarks**: Date-grouped reading history (`Today`, `Yesterday`, `This Week`, `Older`) and page-level bookmarks (`Shift+B`).
- **Theater Reader**: RTL / LTR / Strip modes, **1–5 side-by-side pages** slider, smooth frame-tick auto-scroll (`a`), click-zone hints, quick page jump (`Go`), filterable chapters drawer (`g`), reader options (`o`), zoom/pan, and chapter download (`.cbz` or image folder, single or `Queue 5`).
- **Settings & Stats**: 7-day reading activity chart, current/best streak, custom collections manager, and JSON backup export/import (`~/Downloads/koma-backup.json`).

## Settings

| Setting | Type | Default | Description |
| --- | --- | --- | --- |
| `python` | `string` | `"python3"` | Python executable used to launch `manga_server.py`. |
| `local_dir` | `string` | `""` | Optional folder containing `.cbz` archives or chapter image folders (defaults to `~/Downloads/Manga`). |
| `anilist_token` | `string` | `""` | Optional AniList OAuth token used for manual progress sync from Series Detail. |

### Bar Widget Settings (`bar`)

| Setting | Type | Default | Description |
| --- | --- | --- | --- |
| `glyph` | `glyph` | `"book-2"` | Icon shown in the bar widget. |
| `show_label` | `bool` | `false` | Display a short text label beside the icon. |
| `text` | `string` | `"Koma"` | Label text shown when `show_label` is enabled. |
| `tooltip` | `string` | `"Koma Manga Reader"` | Base tooltip text on hover. |

## Notes

- **Backend process**: Launches `manga_server.py` on demand, bound only to `127.0.0.1:5155`. Auto-exits after 15 minutes of inactivity (`KOMA_IDLE_SECONDS`) or when Noctalia exits.
- **Network calls**: Reads public pages/images from `weebcentral.com` and its CDN mirrors (`compsci88.com`, `planeptune.us`, `lastation.us`, `lowee.us`, `leanbox.us`). Calls `graphql.anilist.co` via `POST /anilist-sync` only when you explicitly click **AniList** with a configured token.
- **Filesystem writes**: Stores `prefs.json`, `library.json`, `history.json`, `bookmarks.json`, `collections.json`, `updates.json`, `search_history.json`, `stats.json`, and pruned image cache under the plugin data directory. Downloaded chapters/pages write to `~/Downloads/Manga/<series>/` (or `xdg-user-dir DOWNLOAD`).
- **License**: GPL-3.0-or-later. Based on the WeebCentral backend originally from `deadduck-09/manga` (derived from `dhrruvsharma/shell`). See [LICENSE](LICENSE).
