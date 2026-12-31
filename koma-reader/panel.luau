-- Koma Reader 2.0 — full-featured manga & manhwa studio for Noctalia (Luau, API 52).
-- Backend: manga_server.py on 127.0.0.1:5155 (exits when idle).
-- Licensed under GPL-3.0-or-later. See LICENSE.

local API           = "http://127.0.0.1:5155"
local OUTER_PANEL_W = 1120   -- matches [[panel]].width in plugin.toml
local PANEL_INSET   = 40     -- safe margin for Noctalia panel frame/padding
local RAIL_W        = 192
local PAD           = 16
local SCROLL_SAFE   = 30     -- dedicated gutter so scrollbar never touches cards/text
local GAP           = 14
local CARD_PAD      = 8
local MAX_CARD_W    = 212    -- never render giant billboard covers on wide/fill panels
local TARGET_CARD_W = 192
local COVER_PX     = 360
local PAGE_PX      = 1300
local PAGED_PX     = 1750
local CACHE_MAX    = 260
local CACHE_KEEP   = 130
local EDGE         = 8
local PANEL_MARGIN = 26
local BAR_H        = 46
local SCRUB_H      = 32
local HISTORY_MAX  = 80
local CH_STEP      = 80

local STRIP_STEP   = 6
local STRIP_CHUNK  = 8
local STRIP_BATCH  = 24
local ZOOM_MIN, ZOOM_MAX, ZOOM_STEP = 0.5, 3.0, 0.25
local PAN_STEP     = 90

local enc = noctalia.string.urlEncode

local SHELVES = {
  { id = "all",       label = "All",          glyph = "books" },
  { id = "reading",   label = "Reading",      glyph = "book-open" },
  { id = "planned",   label = "Plan to Read", glyph = "clock" },
  { id = "completed", label = "Completed",    glyph = "circle-check" },
  { id = "on_hold",   label = "On Hold",      glyph = "player-pause" },
}

-- Genres/tags, types, statuses, and sorts are fetched live from WeebCentral via GET /filters.
local SFW_EXCLUDE     = { "Adult", "Ecchi", "Hentai", "Smut", "Mature" }
local SKETCHY_EXCLUDE = { "Adult", "Hentai", "Smut" }

local S = {
  opened = false,
  tab = "home",             -- home | discover | library | history | bookmarks | settings
  view = "main",            -- main | detail | reader

  -- Home feeds
  hotList = {},
  latestList = {},
  homeLoading = false,
  homeErr = nil,

  -- Discover state
  q = "",
  searchNonce = 0,
  dTypes = {},              -- multi-select list: Manga, Manhwa, Manhua, OEL
  dStatuses = {},           -- multi-select list: Ongoing, Complete, Hiatus, Canceled
  dOfficial = "Any",        -- Any | True | False
  dTags = {},               -- multi-select genre tags fetched from source
  dSort = "Popularity",     -- Popularity | Latest Updates | Best Match | Alphabet | Subscribers | Recently Added
  sourceFilters = { tags = {}, types = {}, statuses = {}, sorts = {}, official = {}, adult = {} },
  filtersLoading = false,
  filtersErr = nil,
  showFilters = false,
  discoverReqId = 0,        -- generation counter so rapid filter clicks never get dropped
  list = {},
  offset = 0,
  hasMore = false,
  loading = false,
  err = nil,

  -- Library state
  libShelf = "all",
  libSort = "recent",       -- recent | title | progress | rating
  libView = "grid",         -- grid | list
  libQ = "",

  -- Detail state
  sel = nil,
  manga = nil,
  detailLoading = false,
  detailErr = nil,
  chFilter = "",
  chShown = CH_STEP,
  editingNote = false,
  noteDraft = "",

  -- Reader state
  chapter = nil,
  pages = {},
  pageIdx = 1,
  pagesLoading = false,
  pagesErr = nil,
  stripShown = STRIP_STEP,
  stripProg = 0,
  stripFocus = 1,
  stripView = 1,
  stripBase = 1,
  zoom = 1,
  panX = 0,
  curW = 0,
  showChapters = false,
  drawerFilter = "",
  showReaderOpts = false,
  showHelp = false,
  pageJumpText = "",
  autoScroll = false,
  autoScrollTick = 0,
  autoScrollY = 0,
  autoScrollMaxY = 0,
  autoScrollLastRender = 0,
  isLocalReader = false,
  downloadingCh = {},       -- chId -> true while CBZ download active
  dlQueue = {},             -- queue of { manga, ch }
  dlQueueActive = false,

  -- Updates, Local, Collections & Sync state
  updates = {},             -- seriesId -> { title, totalChapters, latestId, latestNum, publishAt, status }
  updatesCheckedAt = 0,
  updatesLoading = false,
  unreadCount = 0,
  localRoot = "",
  localSeries = {},
  localLoading = false,
  localErr = nil,
  localSel = nil,
  collections = {},         -- list of { name, ids = {} }
  newCollectionText = "",
  libCollection = "",       -- "" = all collections
  anilistSyncing = false,
  searchHistory = {},       -- last 8 search queries
  nsfwBlocked = { "Adult", "Ecchi", "Hentai", "Smut" },

  -- Persisted prefs
  prefs = {
    mode = "auto",          -- auto | rtl | ltr | strip
    fit = "width",          -- width | page
    stripGap = 0,           -- 0 | 8 | 16
    backdrop = "theme",     -- theme | dim | black
    preload = 4,            -- 2 | 4 | 6
    chSort = "desc",        -- desc | asc
    dlFormat = "cbz",       -- cbz | folder
    panelWidth = 1120,      -- legacy pref, unused
    pagesPerView = 1,       -- 1..5 side-by-side pages in paged mode
    gridCols = 4,           -- 3 (large) | 4 (balanced) | 5 (compact)
    readerWidth = 0,        -- 0 = full | 720 | 860 | 980
    spread = false,         -- double-page side-by-side mode
    autoAdvance = true,     -- auto jump to next chapter at end
    scrollSpeed = 2,        -- 1=Slow (4s), 2=Med (2s), 3=Fast (1s)
    clickHints = false,     -- subtle click zone guide in reader
    ratings = { sfw = true, sketchy = false, nsfw = false }, -- multi-select Wallhaven-style
    contentRating = "sfw",  -- legacy migration key
    excludedTags = "",      -- comma-separated excluded tags
  },

  -- Persisted user data
  library = {},
  history = {},
  bookmarks = {},
  stats = { chaptersRead = 0, pagesViewed = 0, daily = {}, currentStreak = 0, bestStreak = 0 },
}

local render
local stripMode, showPage, stepChapter, pageStep, evictPages

-- ───────────────────────── helpers ─────────────────────────

local function shq(s)
  return "'" .. (tostring(s):gsub("'", "'\\''")) .. "'"
end

local function hash(s)
  local h = 5381
  for i = 1, #s do
    h = (h * 33 + string.byte(s, i)) % 4294967296
  end
  return string.format("%08x%x", h, #s)
end

local function safeName(s)
  s = tostring(s or ""):gsub('[/\\:*?"<>|%c]', "_")
  s = noctalia.string.trim(s)
  if s == "" or s:match("^%.+$") then return "untitled" end
  return s
end

local function clamp(v, lo, hi)
  if v < lo then return lo end
  if v > hi then return hi end
  return v
end

local outW = 1440
local outH = 900

local function panelW()
  -- Locked to OUTER_PANEL_W (matches [[panel]].width = 1120 in plugin.toml).
  return OUTER_PANEL_W
end

local function contentW()
  return panelW() - PANEL_INSET
end

local function mainW()
  return contentW() - RAIL_W
end

local function innerW()
  return math.max(460, mainW() - PAD * 2 - SCROLL_SAFE)
end

local function gridCols()
  local c = tonumber(S.prefs.gridCols)
  if c == 3 or c == 4 or c == 5 then return c end
  return 4
end

local function cardW()
  local cols = gridCols()
  return math.floor((innerW() - GAP * (cols - 1)) / cols)
end

local function coverW()
  return math.max(80, cardW() - CARD_PAD * 2)
end

local function coverH()
  return math.floor(coverW() * 1.40)
end

local function pairW()
  return math.floor((innerW() - GAP) / 2)
end

local function lower(s)
  return string.lower(tostring(s or ""))
end

local function shortDate(iso)
  if not iso or iso == "" then return "" end
  local d = tostring(iso):match("^(%d%d%d%d%-%d%d%-%d%d)")
  return d or ""
end

local function shelfLabel(id)
  for _, sh in ipairs(SHELVES) do
    if sh.id == id then return sh.label end
  end
  return "Reading"
end

-- ───────────────────────── storage paths ─────────────────────────

local dataDir   = noctalia.pluginDataDir()
local cacheDir  = dataDir .. "/cache"
noctalia.mkdirAll(cacheDir)
local prefsPath       = dataDir .. "/prefs.json"
local libPath         = dataDir .. "/library.json"
local histPath        = dataDir .. "/history.json"
local bmPath          = dataDir .. "/bookmarks.json"
local statsPath       = dataDir .. "/stats.json"
local updatesPath     = dataDir .. "/updates.json"
local collectionsPath = dataDir .. "/collections.json"
local searchHistPath  = dataDir .. "/search_history.json"

local dlDir = noctalia.expandPath("~/Downloads")
noctalia.runAsync({ "xdg-user-dir", "DOWNLOAD" }, function(r)
  if r.exitCode == 0 then
    local d = noctalia.string.trim(r.stdout or "")
    if d ~= "" then dlDir = d end
  end
end)

local function readJson(path, fallback)
  local raw = noctalia.readFile(path)
  if not raw then return fallback end
  local v = noctalia.json.decode(raw)
  return type(v) == "table" and v or fallback
end

local function writeJson(path, val)
  noctalia.writeFile(path, noctalia.json.encode(val))
end

local function loadAllData()
  local p = readJson(prefsPath, {})
  for k, v in pairs(p) do
    if S.prefs[k] ~= nil then S.prefs[k] = v end
  end
  S.prefs.panelWidth = OUTER_PANEL_W
  S.prefs.pagesPerView = clamp(math.floor(tonumber(S.prefs.pagesPerView) or 1), 1, 5)
  if S.prefs.gridCols ~= 3 and S.prefs.gridCols ~= 4 and S.prefs.gridCols ~= 5 then
    S.prefs.gridCols = 4
  end
  if S.prefs.readerWidth ~= 0 and S.prefs.readerWidth ~= 720 and S.prefs.readerWidth ~= 860 and S.prefs.readerWidth ~= 980 then
    S.prefs.readerWidth = 0
  end
  S.library   = readJson(libPath, {})
  S.history   = readJson(histPath, {})
  S.bookmarks = readJson(bmPath, {})
  local st    = readJson(statsPath, {})
  S.stats.chaptersRead  = tonumber(st.chaptersRead) or 0
  S.stats.pagesViewed   = tonumber(st.pagesViewed) or 0
  S.stats.daily         = (type(st.daily) == "table") and st.daily or {}
  S.stats.currentStreak = tonumber(st.currentStreak) or 0
  S.stats.bestStreak    = tonumber(st.bestStreak) or 0
  local up    = readJson(updatesPath, {})
  S.updates          = (type(up.updates) == "table") and up.updates or {}
  S.updatesCheckedAt = tonumber(up.checkedAt) or 0
  S.unreadCount      = tonumber(up.unreadCount) or 0
  S.collections      = readJson(collectionsPath, {})
  S.searchHistory    = readJson(searchHistPath, {})
end

local function savePrefs()       writeJson(prefsPath, S.prefs) end
local function saveLibrary()     writeJson(libPath, S.library) end
local function saveHistory()     writeJson(histPath, S.history) end
local function saveBookmarks()   writeJson(bmPath, S.bookmarks) end
local function saveStats()       writeJson(statsPath, S.stats) end
local function saveCollections() writeJson(collectionsPath, S.collections) end
local function saveSearchHist()  writeJson(searchHistPath, S.searchHistory) end
local function saveUpdates()
  writeJson(updatesPath, {
    updates = S.updates,
    checkedAt = S.updatesCheckedAt,
    unreadCount = S.unreadCount,
  })
  noctalia.state.set("koma_unread_count", S.unreadCount)
end

local function todayKey()
  return os.date("%Y-%m-%d")
end

local function recordDailyActivity(chDelta, pgDelta)
  local k = todayKey()
  S.stats.daily = type(S.stats.daily) == "table" and S.stats.daily or {}
  local entry = S.stats.daily[k] or { ch = 0, pg = 0 }
  entry.ch = (entry.ch or 0) + (chDelta or 0)
  entry.pg = (entry.pg or 0) + (pgDelta or 0)
  S.stats.daily[k] = entry

  -- Compute current consecutive day streak
  local streak = 0
  local now = os.time()
  for d = 0, 365 do
    local dk = os.date("%Y-%m-%d", now - d * 86400)
    local de = S.stats.daily[dk]
    if de and ((de.ch or 0) > 0 or (de.pg or 0) > 0) then
      streak = streak + 1
    else
      if d == 0 then
        -- ignore today if empty so yesterday's streak stays intact
      else
        break
      end
    end
  end
  S.stats.currentStreak = streak
  if streak > (S.stats.bestStreak or 0) then S.stats.bestStreak = streak end
end

local function pushSearchHistory(q)
  q = noctalia.string.trim(tostring(q or ""))
  if q == "" then return end
  for i = #S.searchHistory, 1, -1 do
    if lower(S.searchHistory[i]) == lower(q) then table.remove(S.searchHistory, i) end
  end
  table.insert(S.searchHistory, 1, q)
  while #S.searchHistory > 8 do table.remove(S.searchHistory) end
  saveSearchHist()
end

local function addCollection(name)
  name = noctalia.string.trim(tostring(name or ""))
  if name == "" then return end
  for _, c in ipairs(S.collections) do
    if lower(c.name) == lower(name) then return end
  end
  table.insert(S.collections, { name = name, ids = {} })
  saveCollections()
  noctalia.notify("Collection created", name)
end

local function toggleSeriesInCollection(colIdx, seriesId)
  local c = S.collections[colIdx]
  if not c or not seriesId then return end
  c.ids = type(c.ids) == "table" and c.ids or {}
  for i, id in ipairs(c.ids) do
    if id == seriesId then
      table.remove(c.ids, i)
      saveCollections()
      render()
      return
    end
  end
  table.insert(c.ids, seriesId)
  saveCollections()
  render()
end

local function seriesInCollection(colName, seriesId)
  for _, c in ipairs(S.collections) do
    if c.name == colName then
      for _, id in ipairs(c.ids or {}) do
        if id == seriesId then return true end
      end
    end
  end
  return false
end

-- ───────────────────────── library / progress / bookmarks ─────────────────────────

local function libEntry(id)
  for _, e in ipairs(S.library) do if e.id == id then return e end end
  return nil
end

local function histEntry(id)
  for _, e in ipairs(S.history) do if e.id == id then return e end end
  return nil
end

local function countShelf(shelfId)
  if shelfId == "all" then return #S.library end
  local c = 0
  for _, e in ipairs(S.library) do
    if (e.shelf or "reading") == shelfId then c = c + 1 end
  end
  return c
end

local function addOrToggleLibrary(m, forceShelf)
  if not m then return false end
  local existing = libEntry(m.id)
  if existing and not forceShelf then
    for i, x in ipairs(S.library) do
      if x.id == m.id then table.remove(S.library, i) break end
    end
    saveLibrary()
    return false
  elseif existing and forceShelf then
    existing.shelf = forceShelf
    existing.updatedAt = noctalia.nowMs()
    saveLibrary()
    return true
  else
    local h = histEntry(m.id)
    table.insert(S.library, 1, {
      id = m.id,
      title = m.title,
      cover = m.image or m.cover or "",
      type = m.type or "",
      status = m.status or "",
      shelf = forceShelf or "reading",
      rating = 0,
      note = "",
      totalChapters = m.chapters and #m.chapters or 0,
      last = h and h.last or "",
      lastNum = h and h.lastNum or "",
      lastPage = h and h.lastPage or 1,
      totalPages = h and h.totalPages or 0,
      readChapters = (h and type(h.readChapters) == "table") and h.readChapters or {},
      updatedAt = noctalia.nowMs(),
    })
    saveLibrary()
    return true
  end
end

local function setSeriesRating(m, rating)
  if not m then return end
  local e = libEntry(m.id)
  if not e then
    addOrToggleLibrary(m, "reading")
    e = libEntry(m.id)
  end
  e.rating = (e.rating == rating) and 0 or rating
  e.updatedAt = noctalia.nowMs()
  saveLibrary()
  render()
end

local function setSeriesNote(m, text)
  if not m then return end
  local e = libEntry(m.id)
  if not e then
    addOrToggleLibrary(m, "reading")
    e = libEntry(m.id)
  end
  e.note = text or ""
  saveLibrary()
end

local function isChapterRead(mangaId, chId)
  local e = libEntry(mangaId)
  if e and type(e.readChapters) == "table" and e.readChapters[chId] then return true end
  local h = histEntry(mangaId)
  if h and type(h.readChapters) == "table" and h.readChapters[chId] then return true end
  return false
end

local function countReadChapters(mangaId)
  local seen = {}
  local e = libEntry(mangaId)
  if e and type(e.readChapters) == "table" then
    for k, v in pairs(e.readChapters) do if v then seen[k] = true end end
  end
  local h = histEntry(mangaId)
  if h and type(h.readChapters) == "table" then
    for k, v in pairs(h.readChapters) do if v then seen[k] = true end end
  end
  local c = 0
  for _ in pairs(seen) do c = c + 1 end
  return c
end

local function toggleChapterRead(m, ch)
  if not m or not ch then return end
  local e = libEntry(m.id)
  if not e then
    addOrToggleLibrary(m, "reading")
    e = libEntry(m.id)
  end
  e.readChapters = type(e.readChapters) == "table" and e.readChapters or {}
  if e.readChapters[ch.id] then
    e.readChapters[ch.id] = nil
  else
    e.readChapters[ch.id] = true
    S.stats.chaptersRead = S.stats.chaptersRead + 1
    saveStats()
  end
  e.updatedAt = noctalia.nowMs()
  saveLibrary()
  render()
end

local function markAllChapters(m, readBool)
  if not m then return end
  local e = libEntry(m.id)
  if not e then
    addOrToggleLibrary(m, readBool and "completed" or "reading")
    e = libEntry(m.id)
  end
  e.readChapters = {}
  if readBool then
    for _, ch in ipairs(m.chapters or {}) do e.readChapters[ch.id] = true end
    e.shelf = "completed"
  else
    e.last, e.lastNum, e.lastPage = "", "", 1
  end
  e.updatedAt = noctalia.nowMs()
  saveLibrary()
  noctalia.notify(readBool and "Marked all read" or "Cleared read status", m.title)
  render()
end

local function lastReadInfo(mangaId)
  local e = libEntry(mangaId)
  if e and e.last and e.last ~= "" then return e end
  local h = histEntry(mangaId)
  if h and h.last and h.last ~= "" then return h end
  return nil
end

local function recordProgress(manga, chapter, pageIdx, totalPages, countPage)
  if not manga or not chapter then return end
  local now = noctalia.nowMs()
  local chId = chapter.id or ""
  local chNum = tostring(chapter.chapter or "")
  local totalCh = manga.chapters and #manga.chapters or 0

  if countPage then
    S.stats.pagesViewed = S.stats.pagesViewed + 1
    recordDailyActivity(0, 1)
    saveStats()
  end

  local wasRead = isChapterRead(manga.id, chId)
  if not wasRead then
    S.stats.chaptersRead = S.stats.chaptersRead + 1
    recordDailyActivity(1, 0)
    saveStats()
  end

  local e = libEntry(manga.id)
  if e then
    e.last = chId
    e.lastNum = chNum
    e.lastPage = pageIdx or 1
    e.totalPages = totalPages or 0
    e.totalChapters = totalCh > 0 and totalCh or (e.totalChapters or 0)
    e.updatedAt = now
    e.readChapters = type(e.readChapters) == "table" and e.readChapters or {}
    e.readChapters[chId] = true
    saveLibrary()
  end

  local readMap = {}
  for i, h in ipairs(S.history) do
    if h.id == manga.id then
      readMap = type(h.readChapters) == "table" and h.readChapters or {}
      table.remove(S.history, i)
      break
    end
  end
  readMap[chId] = true
  table.insert(S.history, 1, {
    id = manga.id,
    title = manga.title,
    cover = manga.image or "",
    type = manga.type or "",
    last = chId,
    lastNum = chNum,
    lastPage = pageIdx or 1,
    totalPages = totalPages or 0,
    totalChapters = totalCh,
    readChapters = readMap,
    updatedAt = now,
  })
  while #S.history > HISTORY_MAX do table.remove(S.history) end
  saveHistory()
end

local function togglePageBookmark()
  if not S.manga or not S.chapter or #S.pages == 0 then return end
  local idx = clamp(S.pageIdx, 1, #S.pages)
  local key = S.manga.id .. "|" .. S.chapter.id .. "|" .. idx
  for i, b in ipairs(S.bookmarks) do
    if b.key == key then
      table.remove(S.bookmarks, i)
      saveBookmarks()
      noctalia.notify("Bookmark removed", "Ch. " .. (S.chapter.chapter or "?") .. " · Page " .. idx)
      render()
      return
    end
  end
  table.insert(S.bookmarks, 1, {
    key = key,
    id = S.manga.id,
    title = S.manga.title,
    cover = S.manga.image or "",
    type = S.manga.type or "",
    chapterId = S.chapter.id,
    chapterNum = tostring(S.chapter.chapter or "?"),
    page = idx,
    totalPages = #S.pages,
    createdAt = noctalia.nowMs(),
  })
  saveBookmarks()
  noctalia.notify("Page bookmarked", S.manga.title .. " · Ch. " .. (S.chapter.chapter or "?") .. " p." .. idx)
  render()
end

local function isCurrentPageBookmarked()
  if not S.manga or not S.chapter then return false end
  local key = S.manga.id .. "|" .. S.chapter.id .. "|" .. S.pageIdx
  for _, b in ipairs(S.bookmarks) do
    if b.key == key then return true end
  end
  return false
end

-- ───────────────────────── image cache ─────────────────────────

local files, pending, dims = {}, {}, {}

local function jpegDims(path)
  local raw = noctalia.readFile(path)
  if not raw or #raw < 12 then return nil end
  if string.byte(raw, 1) ~= 0xFF or string.byte(raw, 2) ~= 0xD8 then return nil end
  local i, n = 3, #raw
  while i + 8 <= n do
    if string.byte(raw, i) ~= 0xFF then
      i = i + 1
    else
      local m = string.byte(raw, i + 1)
      if m == 0xFF then i = i + 1
      elseif m == 0xD8 or (m >= 0xD0 and m <= 0xD7) or m == 0x01 then i = i + 2
      elseif m == 0xD9 or m == 0xDA then break
      else
        local len = string.byte(raw, i + 2) * 256 + string.byte(raw, i + 3)
        if (m >= 0xC0 and m <= 0xCF) and m ~= 0xC4 and m ~= 0xC8 and m ~= 0xCC then
          local h = string.byte(raw, i + 5) * 256 + string.byte(raw, i + 6)
          local w = string.byte(raw, i + 7) * 256 + string.byte(raw, i + 8)
          if w > 0 and h > 0 then return w, h end
          return nil
        end
        i = i + 2 + len
      end
    end
  end
  return nil
end

local function fetchImage(url, w, wantDims)
  if not url or url == "" then return nil end
  local key = url .. "|" .. w
  if files[key] then
    if noctalia.fileExists(files[key]) then return files[key] end
    files[key] = nil
  end
  if pending[key] then return nil end
  local dest = cacheDir .. "/" .. hash(key) .. ".jpg"
  if noctalia.fileExists(dest) then
    files[key] = dest
    if wantDims and not dims[dest] then
      local okd, dw, dh = pcall(jpegDims, dest)
      if okd and dw then dims[dest] = { dw, dh } end
    end
    return dest
  end
  pending[key] = true
  local full = url .. (string.find(url, "?", 1, true) and "&" or "?") .. "w=" .. w
  noctalia.download(full, dest .. ".part", function(ok)
    pending[key] = nil
    if ok then
      noctalia.renameFile(dest .. ".part", dest)
      files[key] = dest
      if wantDims and not dims[dest] then
        local okd, dw, dh = pcall(jpegDims, dest)
        if okd and dw then dims[dest] = { dw, dh } end
      end
      if S.opened then render() end
    else
      noctalia.removeFile(dest .. ".part")
    end
  end)
  return nil
end

local function dropImage(path)
  noctalia.removeFile(path)
  dims[path] = nil
  for k, v in pairs(files) do if v == path then files[k] = nil end end
end

local function pruneCache(forceAll)
  local names = noctalia.listDir(cacheDir)
  if not names then return 0 end
  if not forceAll and #names <= CACHE_MAX then return 0 end
  local items = {}
  for _, n in ipairs(names) do
    local p = cacheDir .. "/" .. n
    local info = noctalia.fileInfo(p)
    if info then table.insert(items, { path = p, t = info.mtime }) end
  end
  table.sort(items, function(a, b) return a.t < b.t end)
  local limit = forceAll and #items or (#items - CACHE_KEEP)
  for i = 1, limit do dropImage(items[i].path) end
  return math.max(0, limit)
end

-- ───────────────────────── backend server ─────────────────────────

local server = { starting = false, tries = 0, polling = false, waiters = {} }

local function finishStart(ok)
  server.starting = false
  panel.setWantsSecondTicks(false)
  local w = server.waiters
  server.waiters = {}
  for _, cb in ipairs(w) do cb(ok) end
end

local function startServer(cb)
  table.insert(server.waiters, cb)
  if server.starting then return end
  server.starting, server.tries = true, 0
  local py = noctalia.getConfig("python") or "python3"
  local script = noctalia.pluginDir() .. "/manga_server.py"
  noctalia.runStream("exec " .. shq(py) .. " " .. shq(script) .. " 2>&1", function(line)
    noctalia.log("[koma-server] " .. line)
  end)
  panel.setWantsSecondTicks(true)
end

function update()
  -- 1. Server startup polling
  if server.starting and not server.polling then
    server.polling = true
    noctalia.http({ url = API .. "/health" }, function(r)
      server.polling = false
      if not server.starting then return end
      if r.ok and r.status == 200 then
        finishStart(true)
      else
        server.tries = server.tries + 1
        if server.tries >= 20 then finishStart(false) end
      end
    end)
  end

  -- 2. Reader auto-turn timer (paged mode only; strip mode glides smoothly via onFrameTick)
  if S.opened and S.view == "reader" and S.autoScroll and not stripMode() and not S.pagesLoading and #S.pages > 0 then
    local interval = (S.prefs.scrollSpeed == 3) and 2 or ((S.prefs.scrollSpeed == 1) and 6 or 4)
    S.autoScrollTick = (S.autoScrollTick or 0) + 1
    if S.autoScrollTick >= interval then
      S.autoScrollTick = 0
      local step = pageStep()
      if S.pageIdx + step <= #S.pages then
        showPage(S.pageIdx + step, true)
      elseif S.prefs.autoAdvance then
        stepChapter(1, 1)
      else
        S.autoScroll = false
        render()
      end
    end
  end
end

function onFrameTick(delta_ms)
  if not S.opened or S.view ~= "reader" or not S.autoScroll or not stripMode() then return end
  if S.pagesLoading or #S.pages == 0 then return end
  local dt = math.min(0.1, math.max(0, (tonumber(delta_ms) or 16) / 1000))
  local speed = (S.prefs.scrollSpeed == 3) and 150 or ((S.prefs.scrollSpeed == 1) and 40 or 80)
  S.autoScrollY = (S.autoScrollY or 0) + speed * dt

  local maxY = S.autoScrollMaxY or 0
  local n = #S.pages
  -- Preload next pages smoothly as we glide near the bottom of the loaded batch
  local batchEnd = math.min(n, (S.stripBase or 1) + STRIP_BATCH - 1)
  local loadedEnd = math.min(batchEnd, (S.stripBase or 1) + (S.stripShown or STRIP_STEP) - 1)
  if maxY > 0 and S.autoScrollY >= maxY - 700 and loadedEnd < batchEnd then
    S.stripShown = math.min(batchEnd - S.stripBase + 1, (S.stripShown or STRIP_STEP) + STRIP_STEP)
  end

  if maxY > 0 then
    local frac = clamp(S.autoScrollY / maxY, 0, 1)
    local count = math.max(1, loadedEnd - (S.stripBase or 1) + 1)
    S.stripView = clamp((S.stripBase or 1) + math.floor(frac * count), 1, n)
    S.stripProg = clamp(((S.stripBase or 1) - 1 + frac * count) / n, 0, 1)
    if S.autoScrollY >= maxY then
      if loadedEnd < n then
        S.stripBase = loadedEnd + 1
        S.stripShown = math.min(STRIP_STEP, n - S.stripBase + 1)
        S.autoScrollY = 0
        evictPages(false)
      elseif S.prefs.autoAdvance then
        S.autoScrollY = 0
        stepChapter(1, 1)
        return
      else
        S.autoScroll = false
        S.autoScrollY = maxY
      end
    end
  end

  local now = noctalia.nowMs()
  if now - (S.autoScrollLastRender or 0) >= 32 then
    S.autoScrollLastRender = now
    render()
  end
end

local function friendlyApiError(status, body)
  local detail = ""
  if type(body) == "string" and body ~= "" then
    local ok, v = pcall(noctalia.json.decode, body)
    if ok and type(v) == "table" and v.error then
      detail = tostring(v.error)
    end
  end
  local st = tonumber(status) or 0
  if detail ~= "" then
    -- Backend already formats "Friendly message (technical detail)" when classified.
    if string.find(detail, "(", 1, true) then
      if st > 0 then
        return detail:gsub("%)$", " — HTTP " .. tostring(st) .. ")")
      end
      return detail
    end
    local low = lower(detail)
    if string.find(low, "resolve host", 1, true)
        or string.find(low, "name or service not known", 1, true)
        or string.find(low, "network is unreachable", 1, true)
        or string.find(low, "no route to host", 1, true) then
      return "Internet is not connected (" .. detail .. " — HTTP " .. tostring(st) .. ")"
    end
    if string.find(low, "timed out", 1, true) or string.find(low, "timeout", 1, true) then
      return "Connection timed out (" .. detail .. " — HTTP " .. tostring(st) .. ")"
    end
    return "Request failed (" .. detail .. " — HTTP " .. tostring(st) .. ")"
  end
  if st == 0 then return "Internet or backend is unavailable (connection failed)" end
  if st == 403 then return "Source blocked the request (HTTP 403)" end
  if st == 404 then return "Requested content was not found (HTTP 404)" end
  if st == 429 then return "Too many requests — please wait a moment (HTTP 429)" end
  if st == 503 then return "Internet is not connected (HTTP 503)" end
  if st == 504 then return "Connection timed out (HTTP 504)" end
  if st >= 500 then return "Server error — check your internet connection (HTTP " .. tostring(st) .. ")" end
  return "Request failed (HTTP " .. tostring(st) .. ")"
end

local function api(path, cb, retried)
  noctalia.http({ url = API .. path }, function(r)
    if r.ok and r.status == 200 then
      local v = noctalia.json.decode(r.body)
      if type(v) == "table" and v.error then cb(nil, tostring(v.error)) else cb(v, nil) end
    elseif not retried and not r.ok then
      startServer(function(up)
        if up then api(path, cb, true) else cb(nil, "Could not start Koma backend (local server on 127.0.0.1:5155 did not respond)") end
      end)
    else
      cb(nil, friendlyApiError(r.status, r.body))
    end
  end)
end

-- ───────────────────────── reading mode helpers ─────────────────────────

local function mangaType()
  return lower((S.manga and S.manga.type) or (S.sel and S.sel.type) or "")
end

local function activeMode()
  if S.prefs.mode ~= "auto" then return S.prefs.mode end
  local t = mangaType()
  if string.find(t, "manhwa", 1, true) then return "strip" end
  if string.find(t, "manga", 1, true) then return "rtl" end
  return "ltr"
end

stripMode = function() return activeMode() == "strip" end
local function rtlMode() return activeMode() == "rtl" end

local function modeLabel()
  local m = activeMode()
  if m == "strip" then return "STRIP" end
  if m == "rtl" then return "RTL" end
  return "LTR"
end

local function cycleMode()
  local cur = activeMode()
  if cur == "rtl" then S.prefs.mode = "ltr"
  elseif cur == "ltr" then S.prefs.mode = "strip"
  else S.prefs.mode = "rtl" end
  S.panX = 0
  savePrefs()
  render()
end

-- ───────────────────────── data loaders ─────────────────────────

local function loadHome()
  if S.homeLoading then return end
  S.homeLoading, S.homeErr = true, nil
  render()
  api("/hot", function(hot, err)
    if err then
      S.homeLoading, S.homeErr = false, err
      render()
      return
    end
    S.hotList = hot or {}
    api("/latest?page=1", function(lat, err2)
      S.homeLoading = false
      if not err2 and type(lat) == "table" then
        S.latestList = lat.results or {}
      end
      render()
    end)
  end)
end

local function ensureRatings()
  if type(S.prefs.ratings) ~= "table" then
    local legacy = S.prefs.contentRating or "sfw"
    S.prefs.ratings = {
      sfw = (legacy == "sfw"),
      sketchy = (legacy == "sketchy"),
      nsfw = (legacy == "nsfw"),
    }
  end
  local r = S.prefs.ratings
  if not r.sfw and not r.sketchy and not r.nsfw then
    r.sfw = true
  end
  return r
end

local function toggleRating(key)
  local r = ensureRatings()
  r[key] = not r[key]
  if not r.sfw and not r.sketchy and not r.nsfw then
    r[key] = true
    noctalia.notify("Keep at least one rating", "At least one of SFW, Sketchy, or NSFW must stay enabled.")
  end
  savePrefs()
end

local function listHas(tbl, val)
  for _, v in ipairs(tbl or {}) do
    if v == val then return true end
  end
  return false
end

local function listToggle(tbl, val)
  for i, v in ipairs(tbl) do
    if v == val then
      table.remove(tbl, i)
      return
    end
  end
  table.insert(tbl, val)
end

local function contentAdultParam()
  local r = ensureRatings()
  if r.sfw and not r.sketchy and not r.nsfw then return "False" end
  if r.nsfw and not r.sfw and not r.sketchy then return "True" end
  return "Any"
end

local function buildExcludedTags()
  local seen, list = {}, {}
  local function add(t)
    if t and t ~= "" and not seen[t] then seen[t] = true table.insert(list, t) end
  end
  local r = ensureRatings()
  if r.sfw and not r.sketchy and not r.nsfw then
    for _, t in ipairs(SFW_EXCLUDE) do add(t) end
  elseif not r.nsfw then
    -- SFW+Sketchy or Sketchy only: allow suggestive (Ecchi/Mature), exclude explicit
    for _, t in ipairs(SKETCHY_EXCLUDE) do add(t) end
  end
  for tok in tostring(S.prefs.excludedTags or ""):gmatch("[^,]+") do
    add(noctalia.string.trim(tok))
  end
  return table.concat(list, ",")
end

local function loadSourceFilters(force)
  if S.filtersLoading then return end
  if not force and S.sourceFilters.tags and #S.sourceFilters.tags > 0 then return end
  S.filtersLoading, S.filtersErr = true, nil
  api("/filters", function(res, err)
    S.filtersLoading = false
    if err or type(res) ~= "table" then
      S.filtersErr = err or "Could not fetch genres from source"
      if S.opened then render() end
      return
    end
    S.sourceFilters = {
      tags = type(res.tags) == "table" and res.tags or {},
      types = type(res.types) == "table" and res.types or {},
      statuses = type(res.statuses) == "table" and res.statuses or {},
      sorts = type(res.sorts) == "table" and res.sorts or {},
      official = type(res.official) == "table" and res.official or {},
      adult = type(res.adult) == "table" and res.adult or {},
    }
    if S.opened then render() end
  end)
end

local function loadDiscover(reset)
  if not reset and S.loading then return end
  if #S.sourceFilters.tags == 0 and not S.filtersLoading then loadSourceFilters(false) end
  S.discoverReqId = (S.discoverReqId or 0) + 1
  local myReq = S.discoverReqId
  if reset then
    S.list, S.offset, S.hasMore = {}, 0, false
    if S.q and noctalia.string.trim(S.q) ~= "" then pushSearchHistory(S.q) end
  end
  S.loading, S.err = true, nil
  render()
  local qText = (S.q ~= "") and S.q or "a"
  local path = "/search?q=" .. enc(qText) .. "&offset=" .. S.offset
    .. "&sort=" .. enc(S.dSort)
    .. "&adult=" .. enc(contentAdultParam())
    .. "&official=" .. enc(S.dOfficial or "Any")
  if #S.dTypes > 0 then path = path .. "&type=" .. enc(table.concat(S.dTypes, ",")) end
  if #S.dStatuses > 0 then path = path .. "&status=" .. enc(table.concat(S.dStatuses, ",")) end
  if #S.dTags > 0 then path = path .. "&tag=" .. enc(table.concat(S.dTags, ",")) end
  local excl = buildExcludedTags()
  if excl ~= "" then path = path .. "&excluded_tags=" .. enc(excl) end
  api(path, function(v, err)
    if myReq ~= S.discoverReqId then return end -- ignore stale response
    S.loading = false
    if err then S.err = err render() return end
    local items = (v and v.results) or {}
    for _, it in ipairs(items) do
      table.insert(S.list, {
        id = it.id or "",
        title = it.title or "",
        image = it.image or "",
        type = it.type or "",
        status = it.status or "",
        year = it.year or "",
        tags = it.tags or {},
      })
    end
    S.hasMore = (v and v.hasMore) or false
    S.offset = (v and v.nextOffset) or (S.offset + #items)
    render()
  end)
end

local function jumpToGenre(tag)
  S.dTags = { tag }
  S.q = ""
  S.searchNonce = S.searchNonce + 1
  S.tab = "discover"
  S.view = "main"
  loadDiscover(true)
end

local function openManga(it)
  S.sel = { id = it.id, title = it.title, image = it.image or it.cover or "", type = it.type or "" }
  S.manga, S.view, S.detailLoading, S.detailErr = nil, "detail", true, nil
  S.chFilter, S.chShown = "", CH_STEP
  S.editingNote, S.noteDraft = false, ""
  S.showHelp, S.showChapters, S.showReaderOpts = false, false, false
  render()
  api("/info?id=" .. enc(it.id), function(v, err)
    S.detailLoading = false
    if err then S.detailErr = err render() return end
    S.manga = {
      id = v.id or it.id,
      title = v.title or it.title,
      description = v.description or "",
      status = v.status or "",
      year = v.year or "",
      tags = v.tags or {},
      altTitles = v.altTitles or {},
      image = v.image or S.sel.image,
      type = v.type or S.sel.type or "",
      authors = v.authors or {},
      chapters = v.chapters or {},
    }
    local e = libEntry(S.manga.id)
    if e then
      e.totalChapters = #S.manga.chapters
      e.status = S.manga.status
      e.cover = S.manga.image
      saveLibrary()
    end
    render()
  end)
end

local function pickLocalRandom()
  local pool = {}
  for _, it in ipairs(S.hotList) do table.insert(pool, it) end
  for _, it in ipairs(S.list) do table.insert(pool, it) end
  for _, it in ipairs(S.latestList) do table.insert(pool, it) end
  if #pool == 0 then return nil end
  math.randomseed(noctalia.nowMs() % 2147483647)
  return pool[math.random(1, #pool)]
end

local function openRandomSeries()
  api("/random", function(res, err)
    if not err and type(res) == "table" and res.id and res.id ~= "" then
      openManga(res)
      return
    end
    local fallback = pickLocalRandom()
    if fallback then
      openManga(fallback)
    else
      noctalia.notify("No series loaded yet", "Try refreshing Home or Discover first.")
    end
  end)
end

local function processDlQueue()
  if S.dlQueueActive then return end
  local job = table.remove(S.dlQueue, 1)
  if not job then render() return end
  S.dlQueueActive = true
  local m, ch = job.manga, job.ch
  S.downloadingCh[ch.id] = true
  render()
  local chLabel = (ch.chapter and ch.chapter ~= "") and ("Chapter " .. ch.chapter) or (ch.title or "Chapter")
  local fmt = S.prefs.dlFormat or "cbz"
  local url = "/download-chapter?chapterId=" .. enc(ch.id)
    .. "&title=" .. enc(m.title)
    .. "&chapter=" .. enc(chLabel)
    .. "&dir=" .. enc(dlDir)
    .. "&format=" .. enc(fmt)
  api(url, function(res, err)
    S.downloadingCh[ch.id] = nil
    S.dlQueueActive = false
    if err then
      noctalia.notifyError("Download failed", chLabel .. ": " .. err)
    else
      noctalia.notify("Saved " .. string.upper(fmt), (res and res.path) or chLabel)
    end
    render()
    if #S.dlQueue > 0 then processDlQueue() end
  end)
end

local function downloadChapterCBZ(m, ch)
  if not m or not ch then return end
  if S.downloadingCh[ch.id] then return end
  local chLabel = (ch.chapter and ch.chapter ~= "") and ("Chapter " .. ch.chapter) or (ch.title or "Chapter")
  noctalia.notify("Queued " .. chLabel, m.title .. " (" .. string.upper(S.prefs.dlFormat or "cbz") .. ")")
  table.insert(S.dlQueue, { manga = m, ch = ch })
  processDlQueue()
end

local function queueNextChapters(m, count)
  if not m or not m.chapters or #m.chapters == 0 then return end
  local lr = lastReadInfo(m.id)
  local startIdx = 1
  if lr and lr.last then
    for i, c in ipairs(m.chapters) do
      if c.id == lr.last then startIdx = i break end
    end
  end
  local added = 0
  for i = startIdx, math.min(#m.chapters, startIdx + (count or 5) - 1) do
    local ch = m.chapters[i]
    if ch and not S.downloadingCh[ch.id] then
      table.insert(S.dlQueue, { manga = m, ch = ch })
      added = added + 1
    end
  end
  if added > 0 then
    noctalia.notify("Queued " .. added .. " chapter(s)", m.title)
    processDlQueue()
  end
end

local function checkLibraryUpdates()
  if S.updatesLoading then return end
  if #S.library == 0 then
    noctalia.notify("Library is empty", "Save series first to check for new chapters.")
    return
  end
  local ids = {}
  for i = 1, math.min(24, #S.library) do
    table.insert(ids, S.library[i].id)
  end
  S.updatesLoading = true
  render()
  api("/check-updates?ids=" .. enc(table.concat(ids, ",")), function(res, err)
    S.updatesLoading = false
    if err then
      noctalia.notifyError("Update check failed", err)
      render()
      return
    end
    local ups = (res and res.updates) or {}
    local unread = 0
    for sid, info in pairs(ups) do
      if type(info) == "table" and not info.error then
        S.updates[sid] = info
        local e = libEntry(sid)
        if e and (info.totalChapters or 0) > (e.totalChapters or 0) then
          unread = unread + 1
        end
      end
    end
    S.updatesCheckedAt = (res and res.checkedAt) or os.time()
    S.unreadCount = unread
    saveUpdates()
    noctalia.notify("Updates checked", unread > 0 and (unread .. " series have new chapters!") or "Everything is up to date.")
    render()
  end)
end

local function loadLocalLibrary()
  if S.localLoading then return end
  local customDir = noctalia.getConfig("local_dir")
  local root = (customDir and customDir ~= "") and customDir or (dlDir .. "/Manga")
  S.localLoading, S.localErr = true, nil
  render()
  api("/local-library?dir=" .. enc(root), function(res, err)
    S.localLoading = false
    if err then S.localErr = err render() return end
    S.localRoot = (res and res.root) or root
    S.localSeries = (res and res.series) or {}
    render()
  end)
end

local function syncAniList(m)
  local token = noctalia.getConfig("anilist_token") or ""
  if token == "" then
    noctalia.notify("AniList token missing", "Set 'AniList access token' in Koma plugin settings.")
    return
  end
  if not m or S.anilistSyncing then return end
  local lr = lastReadInfo(m.id)
  local prog = lr and tonumber(lr.lastNum) or countReadChapters(m.id)
  S.anilistSyncing = true
  render()
  noctalia.http({
    url = API .. "/anilist-sync",
    method = "POST",
    headers = { ["Content-Type"] = "application/json" },
    body = noctalia.json.encode({ token = token, title = m.title, progress = math.floor(prog or 0) }),
  }, function(r)
    S.anilistSyncing = false
    if r.ok and r.status == 200 then
      local v = noctalia.json.decode(r.body)
      if type(v) == "table" and v.ok then
        noctalia.notify("AniList synced", (v.matchedTitle or m.title) .. " → Ch. " .. tostring(v.progress))
      else
        noctalia.notifyError("AniList sync failed", tostring(v and v.error or "Unknown error"))
      end
    else
      noctalia.notifyError("AniList sync failed", "HTTP " .. tostring(r.status) .. " (check token)")
    end
    render()
  end)
end

local function exportBackup()
  local dest = dlDir .. "/koma-backup.json"
  local payload = {
    version = "3.0.0",
    exportedAt = os.date("%Y-%m-%d %H:%M:%S"),
    prefs = S.prefs,
    library = S.library,
    history = S.history,
    bookmarks = S.bookmarks,
    stats = S.stats,
    collections = S.collections,
    searchHistory = S.searchHistory,
  }
  noctalia.writeFile(dest, noctalia.json.encode(payload))
  noctalia.notify("Backup exported", dest)
end

local function importBackup()
  local src = dlDir .. "/koma-backup.json"
  local raw = noctalia.readFile(src)
  if not raw then
    noctalia.notifyError("Backup not found", "Place backup at " .. src)
    return
  end
  local v = noctalia.json.decode(raw)
  if type(v) ~= "table" then
    noctalia.notifyError("Invalid backup", "Could not parse JSON")
    return
  end
  if type(v.library) == "table" then S.library = v.library saveLibrary() end
  if type(v.history) == "table" then S.history = v.history saveHistory() end
  if type(v.bookmarks) == "table" then S.bookmarks = v.bookmarks saveBookmarks() end
  if type(v.collections) == "table" then S.collections = v.collections saveCollections() end
  if type(v.searchHistory) == "table" then S.searchHistory = v.searchHistory saveSearchHist() end
  if type(v.stats) == "table" then S.stats = v.stats saveStats() end
  noctalia.notify("Backup imported", #S.library .. " series restored from " .. src)
  render()
end

-- ───────────────────────── reader core ─────────────────────────

local pageFile = {}

local function wantPage(idx)
  local p = S.pages[idx]
  if not p then return nil end
  local path = fetchImage(p.img, stripMode() and PAGE_PX or PAGED_PX, true)
  if path then pageFile[idx] = path end
  return path
end

evictPages = function(all)
  local lo, hi = S.pageIdx - 2, S.pageIdx + (S.prefs.preload or 4)
  if stripMode() then lo, hi = S.stripBase - 1, S.stripBase + S.stripShown + 1 end
  for idx, path in pairs(pageFile) do
    if all or idx < lo or idx > hi then
      dropImage(path)
      pageFile[idx] = nil
    end
  end
end

showPage = function(idx, countView)
  if #S.pages == 0 then return end
  S.pageIdx = clamp(idx, 1, #S.pages)
  S.panX = 0
  wantPage(S.pageIdx)
  for ahead = 1, (S.prefs.preload or 4) do
    wantPage(S.pageIdx + ahead)
  end
  evictPages(false)
  recordProgress(S.manga, S.chapter, S.pageIdx, #S.pages, countView)
  render()
end

local function chapterIndex(id)
  if not S.manga then return nil end
  for i, c in ipairs(S.manga.chapters) do
    if c.id == id then return i end
  end
  return nil
end

local function openLocalChapter(seriesTitle, item)
  if not item then return end
  evictPages(true)
  S.isLocalReader = true
  S.sel = { id = "local:" .. item.path, title = seriesTitle, image = "", type = "Manga" }
  S.manga = { id = "local:" .. item.path, title = seriesTitle, type = "Manga", chapters = { { id = item.path, title = item.name, chapter = item.name } } }
  S.chapter = S.manga.chapters[1]
  S.pages = {}
  S.pageIdx = 1
  S.pagesLoading = true
  S.pagesErr = nil
  S.view = "reader"
  S.showChapters = false
  S.showReaderOpts = false
  S.showHelp = false
  S.autoScroll = false
  S.autoScrollY = 0
  S.stripShown = STRIP_STEP
  S.stripProg = 0
  S.stripFocus = 1
  S.stripView = 1
  S.stripBase = 1
  S.panX = 0
  render()
  api("/local-pages?path=" .. enc(item.path), function(v, err)
    S.pagesLoading = false
    if err then S.pagesErr = err render() return end
    if not v or #v == 0 then S.pagesErr = "No images found inside this CBZ/folder." render() return end
    S.pages = v
    showPage(1, false)
  end)
end

local function openChapter(ch, startPageOrEnd)
  if not ch then return end
  evictPages(true)
  S.isLocalReader = false
  S.chapter = ch
  S.pages = {}
  S.pageIdx = 1
  S.pagesLoading = true
  S.pagesErr = nil
  S.view = "reader"
  S.showChapters = false
  S.showReaderOpts = false
  S.showHelp = false
  S.stripShown = STRIP_STEP
  S.stripProg = 0
  S.stripFocus = 1
  S.stripView = 1
  S.stripBase = 1
  S.panX = 0
  render()
  api("/pages?chapterId=" .. enc(ch.id), function(v, err)
    S.pagesLoading = false
    if err then S.pagesErr = err render() return end
    if #v == 0 then S.pagesErr = "No pages found for this chapter." render() return end
    S.pages = v
    local target = 1
    if startPageOrEnd == true then target = #v
    elseif type(startPageOrEnd) == "number" then target = clamp(startPageOrEnd, 1, #v) end
    if stripMode() then
      S.stripBase = target
      S.stripFocus = target
      S.stripView = target
      S.stripProg = target / #v
      S.stripShown = math.min(STRIP_STEP, #v - target + 1)
      recordProgress(S.manga, S.chapter, target, #v, true)
      render()
    else
      showPage(target, true)
    end
  end)
end

stepChapter = function(delta, atEnd)
  local i = S.chapter and chapterIndex(S.chapter.id)
  local ch = i and S.manga and S.manga.chapters[i + delta]
  if ch then openChapter(ch, atEnd) end
end

local function quickResume(item, explicitChapterId, explicitPage)
  S.sel = { id = item.id, title = item.title, image = item.cover or item.image or "", type = item.type or "" }
  S.manga, S.view, S.detailLoading, S.detailErr = nil, "detail", true, nil
  render()
  api("/info?id=" .. enc(item.id), function(v, err)
    S.detailLoading = false
    if err then S.detailErr = err render() return end
    S.manga = {
      id = v.id or item.id, title = v.title or item.title,
      description = v.description or "", status = v.status or "",
      year = v.year or "", tags = v.tags or {}, altTitles = v.altTitles or {},
      image = v.image or S.sel.image, type = v.type or S.sel.type or "",
      authors = v.authors or {}, chapters = v.chapters or {},
    }
    local targetChId = explicitChapterId or item.last
    local targetPage = explicitPage or item.lastPage or 1
    if targetChId and targetChId ~= "" then
      for _, ch in ipairs(S.manga.chapters) do
        if ch.id == targetChId then openChapter(ch, targetPage) return end
      end
    end
    if #S.manga.chapters > 0 then openChapter(S.manga.chapters[1], 1) return end
    render()
  end)
end

local function saveCurrentPage()
  local idx = stripMode() and clamp(S.stripView, 1, #S.pages) or S.pageIdx
  local p = S.pages[idx]
  if not p or not S.sel then return end
  local raw = noctalia.string.urlDecode(p.img or "")
  local ext = lower(raw:match("%.(%a%a%a%a?)[^%./]*$") or "jpg")
  if ext ~= "jpg" and ext ~= "jpeg" and ext ~= "png" and ext ~= "webp" and ext ~= "gif" then ext = "jpg" end
  local dir = dlDir .. "/Manga/" .. safeName(S.sel.title)
  noctalia.mkdirAll(dir)
  local num = S.chapter and S.chapter.chapter
  local chName = (num ~= nil and num ~= "") and ("Ch " .. num) or "Chapter"
  local dest = string.format("%s/%s - p%03d.%s", dir, safeName(chName), idx, ext)
  noctalia.download(p.img, dest .. ".part", function(ok)
    if ok then
      noctalia.renameFile(dest .. ".part", dest)
      noctalia.notify("Page saved", dest)
    else
      noctalia.removeFile(dest .. ".part")
      noctalia.notifyError("Download failed", "Could not save page " .. idx)
    end
  end)
end

-- ───────────────────────── shared UI atoms ─────────────────────────

local function hRule(key)
  return ui.box({
    key = key,
    height = 1,
    flexGrow = 0,
    fill = "outline_variant/0.22",
  })
end

local function panelTopBar(key, eyebrow, title, actions)
  local right = {}
  if actions then
    for _, a in ipairs(actions) do
      table.insert(right, a)
    end
  end
  table.insert(right, ui.button({
    key = key .. "-help",
    glyph = "keyboard",
    variant = S.showHelp and "secondary" or "ghost",
    controlSize = "sm",
    tooltip = "Keyboard shortcuts (?)",
    onClick = function() S.showHelp = not S.showHelp render() end,
  }))
  table.insert(right, ui.button({
    key = key .. "-close",
    glyph = "x",
    variant = "ghost",
    controlSize = "sm",
    tooltip = "Close",
    onClick = function() panel.close() end,
  }))

  local titleColKids = {}
  if eyebrow and eyebrow ~= "" then
    table.insert(titleColKids, ui.label({
      text = string.upper(eyebrow),
      fontSize = 9,
      fontWeight = "bold",
      color = "primary",
      maxLines = 1,
    }))
  end
  table.insert(titleColKids, ui.label({
    text = title,
    fontSize = 15,
    fontWeight = "bold",
    color = "on_surface",
    maxLines = 1,
  }))

  return ui.row({
    key = key .. "-topbar",
    flexGrow = 0,
    height = 50,
    paddingH = PAD,
    gap = 8,
    align = "center",
    fill = "surface_container_low",
  }, {
    ui.column({ flexGrow = 1, minWidth = 0, gap = 0, align = "start", justify = "center" }, titleColKids),
    ui.row({ gap = 4, align = "center", flexGrow = 0 }, right),
  })
end

local function pill(text, fillColor, textColor, key)
  return ui.row({
    key = key,
    paddingH = 7, paddingV = 2, radius = 999,
    fill = fillColor or "on_surface/0.08",
    align = "center", justify = "center",
  }, {
    ui.label({ text = text, fontSize = 10, fontWeight = "bold", color = textColor or "on_surface_variant", maxLines = 1 }),
  })
end

local function coverBox(url, w, h, radius)
  local path = fetchImage(url, COVER_PX)
  if path then
    return ui.image({
      key = "img-" .. hash((url or "") .. w .. h),
      path = path, width = w, height = h, fit = "cover", radius = radius or 8,
    })
  end
  return ui.row({
    key = "ph-" .. hash((url or "") .. w .. h),
    width = w, height = h, radius = radius or 8,
    fill = "surface_container_high", align = "center", justify = "center",
  }, {
    ui.glyph({ name = "book-2", size = math.min(28, math.floor(w / 4)), color = "on_surface_variant/0.35" }),
  })
end

local function skeletonGrid(count)
  local cw, iw, ih, cols = cardW(), coverW(), coverH(), gridCols()
  local items = {}
  for i = 1, count do
    table.insert(items, ui.column({
      key = "skel-" .. i, width = cw, padding = CARD_PAD, gap = 7,
      radius = 12, fill = "surface_container_low",
    }, {
      ui.box({ width = iw, height = ih, radius = 8, fill = "surface_container_high" }),
      ui.box({ width = math.floor(iw * 0.84), height = 11, radius = 4, fill = "surface_container_high" }),
      ui.box({ width = math.floor(iw * 0.48), height = 9, radius = 4, fill = "surface_container_high/0.6" }),
    }))
  end
  local rows, i = {}, 1
  while i <= #items do
    local cells = {}
    for c = 0, cols - 1 do table.insert(cells, items[i + c] or ui.spacer({ width = cw })) end
    table.insert(rows, ui.row({ key = "skel-row-" .. i, gap = GAP, align = "start" }, cells))
    i = i + cols
  end
  return rows
end

local function emptyState(glyphName, title, subtitle, actionLabel, onAction)
  local kids = {
    ui.row({
      width = 60, height = 60, radius = 16,
      fill = "primary/0.14", align = "center", justify = "center",
    }, {
      ui.glyph({ name = glyphName, size = 28, color = "primary" }),
    }),
    ui.label({ text = title, fontSize = 16, fontWeight = "bold", color = "on_surface" }),
    ui.label({ text = subtitle, fontSize = 12, color = "on_surface_variant" }),
  }
  if actionLabel and onAction then
    table.insert(kids, ui.row({ paddingV = 6 }, {
      ui.button({ text = actionLabel, variant = "primary", onClick = onAction }),
    }))
  end
  return ui.column({ flexGrow = 1, align = "center", justify = "center", gap = 10, padding = PAD }, kids)
end

local function errorBanner(msg, onRetry)
  return ui.row({
    key = "err-banner",
    gap = 10, padding = 12, radius = 10, align = "center",
    fill = "error/0.12", border = "error/0.4", borderWidth = 1,
  }, {
    ui.glyph({ name = "alert-circle", size = 18, color = "error" }),
    ui.label({ text = msg, fontSize = 12, color = "error", flexGrow = 1, maxLines = 2 }),
    ui.button({ text = "Retry", variant = "outline", controlSize = "sm", onClick = onRetry }),
  })
end

local function starRow(rating, onRate)
  local stars = {}
  for s = 1, 5 do
    local active = (rating or 0) >= s
    table.insert(stars, ui.button({
      key = "star-" .. s,
      glyph = active and "star-filled" or "star",
      variant = "ghost", controlSize = "sm",
      tooltip = "Rate " .. s .. "/5",
      onClick = function() onRate(s) end,
    }))
  end
  return ui.row({ gap = 0, align = "center" }, stars)
end

local function posterCard(it, onPick, rankBadge, progFrac, subText, widthOverride, footerAction)
  local cw = widthOverride or cardW()
  local iw = cw - CARD_PAD * 2
  local ih = math.floor(iw * 1.40)
  local inLib = libEntry(it.id) ~= nil

  local topRow = {}
  if rankBadge then table.insert(topRow, pill("#" .. rankBadge, "primary/0.20", "primary")) end
  if it.type and it.type ~= "" then table.insert(topRow, pill(string.upper(it.type), "on_surface/0.08", "on_surface_variant")) end
  if inLib then table.insert(topRow, pill("SAVED", "primary/0.14", "primary")) end

  local kids = {
    coverBox(it.image or it.cover, iw, ih, 6),
    ui.label({ text = it.title, fontSize = 12, fontWeight = "bold", maxLines = 2, maxWidth = iw, color = "on_surface" }),
  }
  if progFrac and progFrac > 0 then
    table.insert(kids, ui.progress({
      progress = clamp(progFrac, 0, 1), height = 3, width = iw,
      fill = "primary", track = "surface_container_high", radius = 2,
    }))
  end
  if #topRow > 0 then
    table.insert(kids, ui.row({ gap = 4, align = "center" }, topRow))
  end
  if subText and subText ~= "" then
    table.insert(kids, ui.label({ text = subText, fontSize = 10, color = "on_surface_variant", maxLines = 1, maxWidth = iw }))
  end
  if footerAction then
    table.insert(kids, footerAction)
  end
  return ui.column({
    key = "card-" .. (rankBadge or "x") .. "-" .. it.id,
    width = cw, padding = CARD_PAD, gap = 6, align = "start",
    radius = 14, fill = "surface_container_low",
    onClick = function() onPick(it) end,
  }, kids)
end

local function buildGrid(items, renderCard)
  local cw, cols = cardW(), gridCols()
  local rows, i = {}, 1
  while i <= #items do
    local cells = {}
    for c = 0, cols - 1 do
      local it = items[i + c]
      table.insert(cells, it and renderCard(it, i + c) or ui.spacer({ width = cw }))
    end
    table.insert(rows, ui.row({ key = "grid-row-" .. i, gap = GAP, align = "start" }, cells))
    i = i + cols
  end
  return rows
end

-- ───────────────────────── help overlay ─────────────────────────

local function helpCard()
  local function krow(k, desc)
    return ui.row({ gap = 8, align = "center", width = 260 }, {
      ui.row({
        minWidth = 86, paddingH = 6, paddingV = 3, radius = 6,
        fill = "surface_container_high", justify = "center",
      }, { ui.label({ text = k, fontSize = 10, fontWeight = "bold", color = "on_surface" }) }),
      ui.label({ text = desc, fontSize = 11, color = "on_surface_variant", flexGrow = 1, maxLines = 1 }),
    })
  end
  return ui.column({
    key = "help-overlay",
    flexGrow = 0,
    margin = PAD, padding = 14, gap = 10, radius = 12,
    fill = "surface_container", border = "on_surface/0.14", borderWidth = 1,
  }, {
    ui.row({ align = "center", gap = 8 }, {
      ui.glyph({ name = "keyboard", size = 16, color = "primary" }),
      ui.label({ text = "Keyboard Shortcuts", fontSize = 14, fontWeight = "bold", color = "on_surface", flexGrow = 1 }),
      ui.button({ glyph = "x", variant = "ghost", controlSize = "sm", onClick = function() S.showHelp = false render() end }),
    }),
    hRule("help-rule"),
    ui.row({ gap = 20, align = "start" }, {
      ui.column({ gap = 5 }, {
        krow("b / Esc", "Back / close overlay"),
        krow("j / k", "Page or strip step"),
        krow("← / → / Space", "Turn page"),
        krow("Home / End", "First / last page"),
        krow("n / p", "Next / prev chapter"),
        krow("g", "Chapters drawer"),
      }),
      ui.column({ gap = 5 }, {
        krow("m / f", "Mode / Width-Page fit"),
        krow("o", "Reader options"),
        krow("Shift+B", "Bookmark current page"),
        krow("Ctrl +/- / 0", "Zoom in / out / reset"),
        krow("Ctrl + ← / →", "Pan zoomed page"),
        krow("d / l / 1–5", "Save / Library / Rate"),
      }),
    }),
  })
end

-- ───────────────────────── left rail sidebar ─────────────────────────

local function sideRail()
  local navW = RAIL_W - 20
  local function navItem(id, label, glyph, count)
    local active = (S.view == "main" and S.tab == id)
    local text = (count and count > 0) and (label .. "  ·  " .. count) or label
    return ui.button({
      key = "rail-" .. id,
      width = navW,
      text = text, glyph = glyph, contentAlign = "start", controlSize = "sm",
      variant = active and "primary" or "ghost",
      onClick = function()
        S.tab, S.view, S.showHelp, S.showChapters, S.showReaderOpts = id, "main", false, false, false
        if id == "discover" and #S.list == 0 and not S.loading then loadDiscover(true) end
        if id == "local" and #S.localSeries == 0 and not S.localLoading then loadLocalLibrary() end
        render()
      end,
    })
  end

  local shelfButtons = {}
  local shortShelfNames = { reading = "Reading", planned = "Planned", completed = "Done", on_hold = "On Hold" }
  for _, sh in ipairs(SHELVES) do
    if sh.id ~= "all" then
      local c = countShelf(sh.id)
      local active = (S.view == "main" and S.tab == "library" and S.libShelf == sh.id)
      table.insert(shelfButtons, ui.button({
        key = "rshelf-" .. sh.id,
        width = navW,
        text = (shortShelfNames[sh.id] or sh.label) .. " (" .. c .. ")",
        glyph = sh.glyph, contentAlign = "start", controlSize = "sm",
        variant = active and "secondary" or "ghost",
        onClick = function()
          S.tab, S.view, S.libShelf = "library", "main", sh.id
          render()
        end,
      }))
    end
  end

  local shelfCol = {
    ui.label({ text = "SHELVES", fontSize = 10, fontWeight = "bold", color = "on_surface_variant", paddingH = 6 }),
  }
  for _, b in ipairs(shelfButtons) do table.insert(shelfCol, b) end

  return ui.column({
    key = "sidebar",
    width = RAIL_W, flexGrow = 0, gap = 10, padding = 10,
    fill = "surface_container_low",
  }, {
    -- Brand
    ui.row({ gap = 8, align = "center", paddingV = 6, paddingH = 4 }, {
      ui.row({
        width = 30, height = 30, radius = 8,
        fill = "primary/0.18", align = "center", justify = "center",
      }, { ui.glyph({ name = "book-2", size = 17, color = "primary" }) }),
      ui.column({ gap = 0, flexGrow = 1 }, {
        ui.label({ text = "Koma", fontSize = 15, fontWeight = "bold", color = "on_surface" }),
        ui.label({ text = "Manga Studio", fontSize = 10, color = "on_surface_variant" }),
      }),
    }),
    hRule("rail-rule-1"),

    -- Primary Nav
    ui.column({ gap = 3 }, {
      ui.label({ text = "BROWSE", fontSize = 10, fontWeight = "bold", color = "on_surface_variant", paddingH = 6 }),
      navItem("home", "Home", "home"),
      navItem("discover", "Discover", "compass"),
      navItem("updates", "Updates", "bell", S.unreadCount),
      navItem("library", "Library", "bookmark", #S.library),
      navItem("local", "Local CBZ", "folder-open", #S.localSeries),
      navItem("history", "History", "history", #S.history),
      navItem("bookmarks", "Bookmarks", "star", #S.bookmarks),
    }),

    hRule("rail-rule-2"),

    -- Shelves
    ui.column({ gap = 3 }, shelfCol),

    ui.spacer({ flexGrow = 1 }),

    -- Mini stats card
    ui.column({
      width = navW, padding = 10, gap = 4, radius = 10,
      fill = "surface_container",
    }, {
      ui.label({ text = "READING STATS", fontSize = 10, fontWeight = "bold", color = "primary" }),
      ui.label({ text = S.stats.chaptersRead .. " chapters read", fontSize = 11, color = "on_surface" }),
      ui.label({ text = S.stats.pagesViewed .. " pages viewed", fontSize = 11, color = "on_surface_variant" }),
      ui.label({ text = (S.stats.currentStreak or 0) .. " day streak" .. ((S.dlQueueActive or #S.dlQueue > 0) and (" · DL:" .. (#S.dlQueue + (S.dlQueueActive and 1 or 0))) or ""), fontSize = 10, color = (S.dlQueueActive or #S.dlQueue > 0) and "primary" or "on_surface_variant" }),
    }),

    hRule("rail-rule-3"),
    ui.column({ gap = 3 }, {
      navItem("settings", "Settings", "settings"),
      ui.row({ gap = 4, width = navW }, {
        ui.button({
          key = "rail-help", text = "Shortcuts", glyph = "keyboard", flexGrow = 1, controlSize = "sm",
          variant = S.showHelp and "secondary" or "ghost",
          tooltip = "Keyboard shortcuts (?)",
          onClick = function() S.showHelp = not S.showHelp render() end,
        }),
        ui.button({
          key = "rail-close", glyph = "x", controlSize = "sm", variant = "ghost",
          tooltip = "Close Koma Reader",
          onClick = function() panel.close() end,
        }),
      }),
    }),
  })
end

-- ───────────────────────── HOME DASHBOARD ─────────────────────────

local function homeView()
  local scrollKids = {}

  if S.homeErr then
    table.insert(scrollKids, errorBanner(S.homeErr, loadHome))
  end

  -- Spotlight Hero (most recent history item OR top hot series)
  local recent = S.history[1]
  local topHot = S.hotList[1]
  if recent then
    local chLabel = (recent.lastNum and recent.lastNum ~= "") and ("Chapter " .. recent.lastNum) or "Last chapter"
    local pgLabel = (recent.totalPages and recent.totalPages > 0)
      and ("Page " .. (recent.lastPage or 1) .. " of " .. recent.totalPages) or ""
    local frac = (recent.totalPages and recent.totalPages > 0) and ((recent.lastPage or 1) / recent.totalPages) or 0
    table.insert(scrollKids, ui.row({
      key = "home-hero",
      gap = 16, padding = 14, radius = 14, align = "center",
      fill = "surface_container_low", border = "primary/0.25", borderWidth = 1,
    }, {
      coverBox(recent.cover, 108, 152, 8),
      ui.column({ flexGrow = 1, gap = 8, align = "start" }, {
        pill("CONTINUE READING", "primary/0.18", "primary"),
        ui.label({ text = recent.title, fontSize = 20, fontWeight = "bold", color = "on_surface", maxLines = 2 }),
        ui.label({ text = chLabel .. (pgLabel ~= "" and ("  ·  " .. pgLabel) or ""), fontSize = 12, color = "on_surface_variant" }),
        ui.progress({ progress = clamp(frac, 0, 1), height = 4, width = 300, fill = "primary", track = "surface_container_high", radius = 2 }),
        ui.row({ gap = 8, paddingV = 2 }, {
          ui.button({ text = "Resume Reading", glyph = "player-play", variant = "primary", onClick = function() quickResume(recent) end }),
          ui.button({ text = "Series Details", variant = "outline", onClick = function() openManga(recent) end }),
        }),
      }),
    }))
  elseif topHot then
    local inLib = libEntry(topHot.id) ~= nil
    table.insert(scrollKids, ui.row({
      key = "home-hero-hot",
      gap = 18, padding = 16, radius = 14, align = "center",
      fill = "surface_container_low", border = "primary/0.25", borderWidth = 1,
    }, {
      coverBox(topHot.image, 108, 152, 10),
      ui.column({ flexGrow = 1, gap = 8, align = "start" }, {
        pill("#1 TRENDING NOW", "primary/0.20", "primary"),
        ui.label({ text = topHot.title, fontSize = 20, fontWeight = "bold", color = "on_surface", maxLines = 2 }),
        ui.label({ text = (topHot.type and topHot.type ~= "" and (topHot.type .. " · ") or "") .. "Popular right now on WeebCentral", fontSize = 12, color = "on_surface_variant" }),
        ui.row({ gap = 8, paddingV = 2 }, {
          ui.button({ text = "Open Series", glyph = "book-open", variant = "primary", onClick = function() openManga(topHot) end }),
          ui.button({ text = inLib and "Saved" or "Save to Library", glyph = inLib and "bookmark-filled" or "bookmark", variant = "outline", onClick = function() addOrToggleLibrary(topHot) render() end }),
        }),
      }),
    }))
  end

  -- Recent Continue Strip (items 2..5)
  if #S.history > 1 then
    table.insert(scrollKids, ui.label({ text = "Recent Sessions", fontSize = 15, fontWeight = "bold", color = "on_surface" }))
    local miniCards = {}
    local maxMini = math.min(#S.history, 1 + gridCols())
    for i = 2, maxMini do
      local h = S.history[i]
      local f = (h.totalPages and h.totalPages > 0) and ((h.lastPage or 1) / h.totalPages) or 0
      table.insert(miniCards, posterCard(h, function() quickResume(h) end, nil, f, "Ch. " .. (h.lastNum or "?") .. " · p." .. (h.lastPage or 1)))
    end
    table.insert(scrollKids, ui.row({ gap = GAP, align = "start" }, miniCards))
  end

  -- Trending Now (4-column shelf)
  table.insert(scrollKids, ui.row({ align = "center" }, {
    ui.label({ text = "Trending Now", fontSize = 15, fontWeight = "bold", color = "on_surface", flexGrow = 1 }),
    ui.button({ text = "View all", variant = "ghost", controlSize = "sm", onClick = function() S.tab, S.dSort, S.dTags, S.q = "discover", "Popularity", {}, "" loadDiscover(true) end }),
  }))
  if S.homeLoading and #S.hotList == 0 then
    for _, r in ipairs(skeletonGrid(4)) do table.insert(scrollKids, r) end
  else
    local hotTop = {}
    for i = 1, math.min(8, #S.hotList) do table.insert(hotTop, S.hotList[i]) end
    for _, r in ipairs(buildGrid(hotTop, function(it, idx)
      return posterCard(it, openManga, idx, 0, "")
    end)) do table.insert(scrollKids, r) end
  end

  -- Latest Updates (2-column compact rows)
  if #S.latestList > 0 then
    table.insert(scrollKids, ui.row({ align = "center", paddingV = 4 }, {
      ui.label({ text = "Fresh Updates", fontSize = 15, fontWeight = "bold", color = "on_surface", flexGrow = 1 }),
      ui.button({ text = "Browse latest", variant = "ghost", controlSize = "sm", onClick = function() S.tab, S.dSort, S.dTags, S.q = "discover", "Latest Updates", {}, "" loadDiscover(true) end }),
    }))
    local pw = pairW()
    local i = 1
    while i <= math.min(8, #S.latestList) do
      local cells = {}
      for c = 0, 1 do
        local it = S.latestList[i + c]
        if it then
          local metaKids = {}
          if it.type and it.type ~= "" then table.insert(metaKids, pill(string.upper(it.type), "primary/0.14", "primary")) end
          if it.status and it.status ~= "" then table.insert(metaKids, ui.label({ text = it.status, fontSize = 10, color = "on_surface_variant" })) end
          table.insert(cells, ui.row({
            key = "lat-" .. it.id, width = pw, gap = 10, padding = 8, radius = 10,
            fill = "surface_container_low", align = "center",
            onClick = function() openManga(it) end,
          }, {
            coverBox(it.image, 44, 62, 6),
            ui.column({ flexGrow = 1, gap = 4, align = "start" }, {
              ui.label({ text = it.title, fontSize = 12, fontWeight = "bold", color = "on_surface", maxLines = 1 }),
              ui.row({ gap = 6, align = "center" }, metaKids),
            }),
            ui.glyph({ name = "chevron-right", size = 14, color = "on_surface_variant/0.5" }),
          }))
        end
      end
      table.insert(scrollKids, ui.row({ key = "lat-row-" .. i, gap = GAP }, cells))
      i = i + 2
    end
  end

  local topbar = panelTopBar("home", "Koma Studio", "Home", {
    ui.button({
      key = "home-random", text = "Surprise Me", glyph = "sparkles", variant = "ghost", controlSize = "sm",
      tooltip = "Open a random series",
      onClick = openRandomSeries,
    }),
    ui.button({
      key = "home-refresh", glyph = "refresh", variant = "ghost", controlSize = "sm",
      tooltip = "Refresh Home feeds",
      onClick = loadHome,
    }),
    ui.button({
      key = "home-explore", text = "Explore", glyph = "compass", variant = "secondary", controlSize = "sm",
      onClick = function() S.tab = "discover" if #S.list == 0 then loadDiscover(true) else render() end end,
    }),
  })

  local kids = { topbar, hRule("home-rule") }
  if S.showHelp then table.insert(kids, helpCard()) end
  table.insert(kids, ui.scroll({
    key = "scroll-home",
    flexGrow = 1, minHeight = 0, gap = 14, padding = PAD,
    align = "stretch", justify = "start",
  }, scrollKids))
  return ui.column({
    key = "view-home",
    flexGrow = 1, gap = 0, align = "stretch", justify = "start",
  }, kids)
end

-- ───────────────────────── DISCOVER EXPLORER ─────────────────────────

local function discoverView()
  local sfTypes = (#S.sourceFilters.types > 0) and S.sourceFilters.types or { "Manga", "Manhwa", "Manhua", "OEL" }
  local typePills = {
    ui.button({
      key = "dt-all", text = "All", controlSize = "sm",
      variant = (#S.dTypes == 0) and "primary" or "ghost",
      onClick = function() S.dTypes = {} loadDiscover(true) end,
    }),
  }
  for _, t in ipairs(sfTypes) do
    local sel = listHas(S.dTypes, t)
    table.insert(typePills, ui.button({
      key = "dt-" .. t, text = t, controlSize = "sm",
      variant = sel and "primary" or "ghost",
      onClick = function() listToggle(S.dTypes, t) loadDiscover(true) end,
    }))
  end

  local sfStatuses = (#S.sourceFilters.statuses > 0) and S.sourceFilters.statuses or { "Ongoing", "Complete", "Hiatus", "Canceled" }
  local statusPills = {
    ui.button({
      key = "ds-all", text = "Any", controlSize = "sm",
      variant = (#S.dStatuses == 0) and "secondary" or "ghost",
      onClick = function() S.dStatuses = {} loadDiscover(true) end,
    }),
  }
  for _, st in ipairs(sfStatuses) do
    local sel = listHas(S.dStatuses, st)
    table.insert(statusPills, ui.button({
      key = "ds-" .. st, text = st, controlSize = "sm",
      variant = sel and "secondary" or "ghost",
      onClick = function() listToggle(S.dStatuses, st) loadDiscover(true) end,
    }))
  end

  local officialPills = {}
  for _, o in ipairs({ { "Any", "Any" }, { "True", "Official" }, { "False", "Unofficial" } }) do
    table.insert(officialPills, ui.button({
      key = "dof-" .. o[1], text = o[2], controlSize = "sm",
      variant = (S.dOfficial == o[1]) and "secondary" or "ghost",
      onClick = function() S.dOfficial = o[1] loadDiscover(true) end,
    }))
  end

  local shortSort = {
    ["Popularity"] = "Popular",
    ["Latest Updates"] = "Updated",
    ["Best Match"] = "Match",
    ["Alphabet"] = "A–Z",
    ["Subscribers"] = "Subs",
    ["Recently Added"] = "New",
  }
  local sfSorts = (#S.sourceFilters.sorts > 0) and S.sourceFilters.sorts or { "Popularity", "Subscribers", "Latest Updates", "Recently Added", "Best Match", "Alphabet" }
  local sortPills = {}
  for _, so in ipairs(sfSorts) do
    table.insert(sortPills, ui.button({
      key = "do-" .. so, text = shortSort[so] or so, controlSize = "sm",
      variant = (S.dSort == so) and "outline" or "ghost",
      onClick = function() S.dSort = so loadDiscover(true) end,
    }))
  end

  -- Build dynamic genre rows directly from live WeebCentral tags (6 per row)
  local genreRows = {}
  local tags = S.sourceFilters.tags or {}
  local perRow = 6
  local ri = 1
  while ri <= #tags do
    local rowBtns = {}
    for ci = 0, perRow - 1 do
      local g = tags[ri + ci]
      if g then
        local sel = listHas(S.dTags, g)
        table.insert(rowBtns, ui.button({
          key = "dg-" .. g, text = g, controlSize = "sm",
          variant = sel and "primary" or "ghost",
          onClick = function() listToggle(S.dTags, g) loadDiscover(true) end,
        }))
      end
    end
    table.insert(genreRows, ui.row({ key = "dgr-" .. ri, gap = 3, flexGrow = 0 }, rowBtns))
    ri = ri + perRow
  end

  local searchKids = {
    ui.input({
      key = "d-search-" .. S.searchNonce, placeholder = "Search titles, authors, or series…", flexGrow = 1,
      onChange = function(v) S.q = v end,
      onSubmit = function(v) S.q = v or S.q loadDiscover(true) end,
    }),
  }
  if S.q ~= "" or #S.dTags > 0 or #S.dTypes > 0 or #S.dStatuses > 0 or S.dOfficial ~= "Any" then
    table.insert(searchKids, ui.button({
      key = "d-reset", text = "Reset", glyph = "x", variant = "ghost", controlSize = "sm",
      onClick = function()
        S.q, S.dTags, S.dTypes, S.dStatuses, S.dOfficial, S.dSort = "", {}, {}, {}, "Any", "Popularity"
        S.searchNonce = S.searchNonce + 1
        loadDiscover(true)
      end,
    }))
  end
  table.insert(searchKids, ui.button({
    key = "d-go", text = "Search", glyph = "search", variant = "primary", controlSize = "sm",
    onClick = function() loadDiscover(true) end,
  }))

  local scrollKids = {}
  if S.err then table.insert(scrollKids, errorBanner(S.err, function() loadDiscover(true) end)) end

  local bodyNode
  if S.loading and #S.list == 0 then
    for _, r in ipairs(skeletonGrid(8)) do table.insert(scrollKids, r) end
  elseif #S.list == 0 and not S.loading and not S.err then
    bodyNode = emptyState(
      "search-off", "No matching titles",
      "Try clearing a genre or status filter to broaden results.",
      "Reset Filters", function()
        S.q, S.dTags, S.dTypes, S.dStatuses = "", {}, {}, {}
        S.searchNonce = S.searchNonce + 1
        loadDiscover(true)
      end
    )
  else
    for _, r in ipairs(buildGrid(S.list, function(it)
      local metaParts = {}
      if it.status and it.status ~= "" then table.insert(metaParts, it.status) end
      if it.year and it.year ~= "" then table.insert(metaParts, tostring(it.year)) end
      local sub = table.concat(metaParts, " · ")
      return posterCard(it, openManga, nil, 0, sub)
    end)) do table.insert(scrollKids, r) end
    if S.loading then
      table.insert(scrollKids, ui.row({ justify = "center", paddingV = 10 }, {
        ui.label({ text = "Loading more results…", fontSize = 12, color = "on_surface_variant" }),
      }))
    elseif S.hasMore then
      table.insert(scrollKids, ui.row({ justify = "center", paddingV = 10 }, {
        ui.button({ key = "d-more", text = "Load more titles", variant = "outline", onClick = function() loadDiscover(false) end }),
      }))
    end
  end

  local activeFilters = 0
  if S.q ~= "" then activeFilters = activeFilters + 1 end
  activeFilters = activeFilters + #S.dTypes + #S.dStatuses + #S.dTags
  if S.dOfficial ~= "Any" then activeFilters = activeFilters + 1 end

  local headerKids = {
    ui.row({ gap = 8, align = "center", flexGrow = 0 }, searchKids),
  }

  -- Search history quick chips
  if #S.searchHistory > 0 then
    local shChips = { ui.label({ text = "Recent:", fontSize = 10, color = "on_surface_variant" }) }
    for i = 1, math.min(6, #S.searchHistory) do
      local term = S.searchHistory[i]
      table.insert(shChips, ui.button({
        key = "shist-" .. i, text = term, controlSize = "sm", variant = "ghost",
        onClick = function() S.q = term S.searchNonce = S.searchNonce + 1 loadDiscover(true) end,
      }))
    end
    table.insert(shChips, ui.spacer({ flexGrow = 1 }))
    table.insert(shChips, ui.button({
      key = "shist-clr", text = "Clear", controlSize = "sm", variant = "ghost",
      onClick = function() S.searchHistory = {} saveSearchHist() render() end,
    }))
    table.insert(headerKids, ui.row({ gap = 2, align = "center", flexGrow = 0 }, shChips))
  end

  local ratings = ensureRatings()
  local ratingBtns = {}
  for _, rt in ipairs({ { "sfw", "SFW" }, { "sketchy", "Sketchy" }, { "nsfw", "NSFW" } }) do
    table.insert(ratingBtns, ui.button({
      key = "drt-" .. rt[1], text = rt[2], controlSize = "sm",
      variant = ratings[rt[1]] and "primary" or "ghost",
      tooltip = "Toggle " .. rt[2] .. " (multi-select allowed)",
      onClick = function() toggleRating(rt[1]) loadDiscover(true) end,
    }))
  end

  local trayCount = #S.dStatuses + #S.dTags + (S.dOfficial ~= "Any" and 1 or 0)
  table.insert(headerKids, ui.row({ gap = 8, align = "center", flexGrow = 0 }, {
    ui.row({ gap = 2, flexGrow = 0 }, typePills),
    ui.spacer({ flexGrow = 1 }),
    ui.row({ gap = 2, flexGrow = 0, padding = 2, radius = 8, fill = "surface_container_low" }, ratingBtns),
    ui.button({
      key = "d-filters-toggle",
      text = (trayCount > 0) and ("Filters (" .. trayCount .. ")") or "Filters",
      glyph = "adjustments-horizontal", controlSize = "sm",
      variant = (S.showFilters or trayCount > 0) and "secondary" or "outline",
      tooltip = "Show/hide sort, status, official, and multi-select genres",
      onClick = function()
        S.showFilters = not S.showFilters
        if S.showFilters and #S.sourceFilters.tags == 0 then loadSourceFilters(true) end
        render()
      end,
    }),
  }))

  -- Active filter pills with individual × clear
  if activeFilters > 0 and not S.showFilters then
    local chips = { ui.label({ text = "Active:", fontSize = 10, fontWeight = "bold", color = "on_surface_variant" }) }
    if S.q ~= "" then
      table.insert(chips, ui.button({
        key = "af-q", text = "\"" .. S.q .. "\" ×", variant = "outline", controlSize = "sm",
        onClick = function() S.q = "" S.searchNonce = S.searchNonce + 1 loadDiscover(true) end,
      }))
    end
    for _, ty in ipairs(S.dTypes) do
      table.insert(chips, ui.button({
        key = "af-ty-" .. ty, text = ty .. " ×", variant = "secondary", controlSize = "sm",
        onClick = function() listToggle(S.dTypes, ty) loadDiscover(true) end,
      }))
    end
    for _, st in ipairs(S.dStatuses) do
      table.insert(chips, ui.button({
        key = "af-st-" .. st, text = st .. " ×", variant = "secondary", controlSize = "sm",
        onClick = function() listToggle(S.dStatuses, st) loadDiscover(true) end,
      }))
    end
    for _, tg in ipairs(S.dTags) do
      table.insert(chips, ui.button({
        key = "af-tg-" .. tg, text = tg .. " ×", variant = "primary", controlSize = "sm",
        onClick = function() listToggle(S.dTags, tg) loadDiscover(true) end,
      }))
    end
    table.insert(headerKids, ui.row({ gap = 6, align = "center", flexGrow = 0 }, chips))
  end

  if S.showFilters then
    local genreSection = {
      ui.row({ gap = 8, align = "center" }, {
        ui.label({ text = "GENRES (" .. #tags .. " FROM SOURCE)", fontSize = 10, fontWeight = "bold", color = "on_surface_variant", flexGrow = 1 }),
        ui.button({ key = "d-ref-tags", text = S.filtersLoading and "Loading…" or "Refresh Tags", glyph = "refresh", variant = "ghost", controlSize = "sm", enabled = not S.filtersLoading, onClick = function() loadSourceFilters(true) end }),
      }),
    }
    if #genreRows > 0 then
      for _, gr in ipairs(genreRows) do table.insert(genreSection, gr) end
    elseif S.filtersErr then
      table.insert(genreSection, ui.label({ text = "Could not load genres: " .. tostring(S.filtersErr), fontSize = 11, color = "error" }))
    else
      table.insert(genreSection, ui.label({ text = "Loading genres from WeebCentral…", fontSize = 11, color = "on_surface_variant" }))
    end

    table.insert(headerKids, ui.column({
      key = "d-filters-box",
      flexGrow = 0,
      padding = 10, gap = 8, radius = 10,
      fill = "surface_container_low",
    }, {
      ui.row({ gap = 8, align = "center" }, {
        ui.label({ text = "SORT", fontSize = 10, fontWeight = "bold", color = "on_surface_variant" }),
        ui.row({ gap = 2 }, sortPills),
      }),
      ui.row({ gap = 8, align = "center" }, {
        ui.label({ text = "STATUS", fontSize = 10, fontWeight = "bold", color = "on_surface_variant" }),
        ui.row({ gap = 2 }, statusPills),
        ui.spacer({ flexGrow = 1 }),
        ui.label({ text = "OFFICIAL", fontSize = 10, fontWeight = "bold", color = "on_surface_variant" }),
        ui.row({ gap = 2 }, officialPills),
      }),
      ui.column({ gap = 3 }, genreSection),
    }))
  end

  local topbar = panelTopBar("discover", "Catalog", "Discover", {
    ui.button({
      key = "d-random", text = "Surprise Me", glyph = "sparkles", variant = "ghost", controlSize = "sm",
      tooltip = "Open a random series",
      onClick = openRandomSeries,
    }),
    ui.button({
      key = "d-refresh", glyph = "refresh", variant = "ghost", controlSize = "sm",
      tooltip = "Refresh results",
      onClick = function() loadDiscover(true) end,
    }),
  })

  local kids = {
    topbar,
    hRule("discover-top-rule"),
    ui.column({ key = "d-header", flexGrow = 0, paddingH = PAD, paddingV = 10, gap = 8, align = "stretch" }, headerKids),
    hRule("discover-rule"),
  }
  if S.showHelp then table.insert(kids, helpCard()) end
  if bodyNode then
    table.insert(kids, bodyNode)
  else
    table.insert(kids, ui.scroll({
      key = "scroll-discover",
      flexGrow = 1, minHeight = 0, gap = GAP, padding = PAD,
      align = "stretch", justify = "start",
      onScroll = function(off, max)
        if (tonumber(max) or 0) - (tonumber(off) or 0) < 550 and S.hasMore and not S.loading then
          loadDiscover(false)
        end
      end,
    }, scrollKids))
  end
  return ui.column({
    key = "view-discover",
    flexGrow = 1, gap = 0, align = "stretch", justify = "start",
  }, kids)
end

-- ───────────────────────── LIBRARY & SHELVES ─────────────────────────

local function libraryView()
  local shelfTabs = {}
  for _, sh in ipairs(SHELVES) do
    local c = countShelf(sh.id)
    table.insert(shelfTabs, ui.button({
      key = "lt-" .. sh.id, text = sh.label .. " (" .. c .. ")", controlSize = "sm",
      variant = (S.libShelf == sh.id) and "primary" or "ghost",
      onClick = function() S.libShelf = sh.id render() end,
    }))
  end

  local sortTabs = {}
  for _, so in ipairs({ { "recent", "Recent" }, { "title", "A–Z" }, { "progress", "Progress" }, { "rating", "Rating" } }) do
    table.insert(sortTabs, ui.button({
      key = "lso-" .. so[1], text = so[2], controlSize = "sm",
      variant = (S.libSort == so[1]) and "secondary" or "ghost",
      onClick = function() S.libSort = so[1] render() end,
    }))
  end

  local topbar = panelTopBar("library", "Collection", "Library (" .. #S.library .. ")", {
    ui.button({
      key = "lib-view-toggle-top",
      glyph = (S.libView == "grid") and "list" or "layout-grid",
      variant = "ghost", controlSize = "sm",
      tooltip = "Toggle Grid / List view",
      onClick = function() S.libView = (S.libView == "grid") and "list" or "grid" render() end,
    }),
  })

  if #S.library == 0 then
    local kids = { topbar, hRule("lib-empty-rule") }
    if S.showHelp then table.insert(kids, helpCard()) end
    table.insert(kids, emptyState(
      "books", "Your library is empty",
      "Bookmark series to organize them into shelves, rate them, and track every chapter.",
      "Explore Discover", function() S.tab = "discover" if #S.list == 0 then loadDiscover(true) else render() end end
    ))
    return ui.column({ key = "view-library", flexGrow = 1, gap = 0, align = "stretch", justify = "start" }, kids)
  end

  local needle = lower(S.libQ)
  local filtered = {}
  for _, e in ipairs(S.library) do
    local okShelf = (S.libShelf == "all") or ((e.shelf or "reading") == S.libShelf)
    local okCol = (S.libCollection == "") or seriesInCollection(S.libCollection, e.id)
    local okQ = (needle == "") or (string.find(lower(e.title), needle, 1, true) ~= nil)
    if okShelf and okCol and okQ then table.insert(filtered, e) end
  end

  table.sort(filtered, function(a, b)
    if S.libSort == "title" then return lower(a.title) < lower(b.title)
    elseif S.libSort == "rating" then return (a.rating or 0) > (b.rating or 0)
    elseif S.libSort == "progress" then
      local pa = (a.totalChapters and a.totalChapters > 0) and (countReadChapters(a.id) / a.totalChapters) or 0
      local pb = (b.totalChapters and b.totalChapters > 0) and (countReadChapters(b.id) / b.totalChapters) or 0
      return pa > pb
    else return (a.updatedAt or 0) > (b.updatedAt or 0) end
  end)

  local topActions = {
    ui.button({
      key = "lib-view-toggle-top2",
      glyph = (S.libView == "grid") and "list" or "layout-grid",
      variant = "ghost", controlSize = "sm",
      tooltip = "Toggle Grid / List view",
      onClick = function() S.libView = (S.libView == "grid") and "list" or "grid" render() end,
    }),
  }
  if #filtered > 0 and S.libShelf ~= "completed" then
    table.insert(topActions, ui.button({
      key = "lib-mark-shelf",
      text = "Mark shelf read",
      glyph = "circle-check",
      variant = "outline",
      controlSize = "sm",
      tooltip = "Move shown series to Completed",
      onClick = function()
        local now = noctalia.nowMs()
        for _, item in ipairs(filtered) do
          item.shelf = "completed"
          item.updatedAt = now
        end
        saveLibrary()
        noctalia.notify("Shelf updated", #filtered .. " series marked Completed")
        render()
      end,
    }))
  end
  topbar = panelTopBar("library", "Collection", "Library (" .. #S.library .. ")", topActions)

  local bodyNode
  local bodyKids = {}
  if #filtered == 0 then
    bodyNode = emptyState("filter-off", "No series in this shelf", "Try another shelf or clear your search filter.", "Show All", function() S.libShelf, S.libQ = "all", "" render() end)
  elseif S.libView == "list" then
    for _, e in ipairs(filtered) do
      local readC = countReadChapters(e.id)
      local totalC = e.totalChapters or 0
      local frac = (totalC > 0) and (readC / totalC) or 0
      local metaRow = {
        ui.label({ text = e.title, fontSize = 13, fontWeight = "bold", color = "on_surface", maxLines = 1 }),
        pill(string.upper(shelfLabel(e.shelf or "reading")), "primary/0.14", "primary"),
      }
      local subRow = {}
      if e.rating and e.rating > 0 then
        table.insert(subRow, ui.glyph({ name = "star-filled", size = 11, color = "primary" }))
        table.insert(subRow, ui.label({ text = tostring(e.rating) .. "/5  ·", fontSize = 11, color = "primary" }))
      end
      table.insert(subRow, ui.label({ text = readC .. (totalC > 0 and (" / " .. totalC) or "") .. " chapters read", fontSize = 11, color = "on_surface_variant" }))
      table.insert(bodyKids, ui.row({
        key = "ll-" .. e.id, gap = 12, padding = 10, radius = 12, align = "center",
        fill = "surface_container_low",
        onClick = function() openManga(e) end,
      }, {
        coverBox(e.cover, 48, 68, 6),
        ui.column({ flexGrow = 1, gap = 4, align = "start" }, {
          ui.row({ gap = 6, align = "center" }, metaRow),
          ui.row({ gap = 4, align = "center" }, subRow),
          ui.progress({ progress = clamp(frac, 0, 1), height = 3, width = 260, fill = "primary", track = "surface_container_high", radius = 2 }),
        }),
        ui.button({
          key = "ll-cont-" .. e.id,
          text = (e.lastNum and e.lastNum ~= "") and ("Ch. " .. e.lastNum) or "Continue",
          glyph = "player-play", variant = "primary", controlSize = "sm",
          onClick = function() quickResume(e) end,
        }),
      }))
    end
  else
    bodyKids = buildGrid(filtered, function(e)
      local readC = countReadChapters(e.id)
      local totalC = e.totalChapters or 0
      local frac = (totalC > 0) and (readC / totalC) or 0
      local sub = (totalC > 0 and (readC .. "/" .. totalC .. " ch") or (e.lastNum and e.lastNum ~= "" and ("Ch. " .. e.lastNum) or "Not started"))
      if e.rating and e.rating > 0 then sub = e.rating .. "/5 · " .. sub end
      local btnText = (e.lastNum and e.lastNum ~= "") and ("Continue Ch. " .. e.lastNum) or "Read"
      local footerBtn = ui.button({
        key = "lg-cont-" .. e.id,
        width = coverW(),
        text = btnText,
        glyph = "player-play",
        variant = "secondary",
        controlSize = "sm",
        onClick = function() quickResume(e) end,
      })
      return posterCard(e, openManga, nil, frac, sub, nil, footerBtn)
    end)
  end

  local searchRowKids = {
    ui.input({ key = "lib-q", placeholder = "Filter library titles…", flexGrow = 1, onChange = function(v) S.libQ = v render() end }),
  }
  if S.libQ ~= "" then
    table.insert(searchRowKids, ui.button({
      key = "lib-q-clear", text = "Clear", glyph = "x", variant = "ghost", controlSize = "sm",
      onClick = function() S.libQ = "" render() end,
    }))
  end

  local kids = {
    topbar,
    hRule("library-top-rule"),
    ui.column({ key = "library-header", flexGrow = 0, paddingH = PAD, paddingV = 10, gap = 8, align = "stretch" }, {
      ui.row({ gap = 8, align = "center", flexGrow = 0 }, searchRowKids),
      ui.row({ gap = 4, align = "center", flexGrow = 0 }, shelfTabs),
      ui.row({ gap = 6, align = "center", flexGrow = 0 }, {
        ui.label({ text = "Sort:", fontSize = 11, color = "on_surface_variant" }),
        ui.row({ gap = 2 }, sortTabs),
        ui.spacer({ flexGrow = 1 }),
        ui.label({ text = #filtered .. " shown", fontSize = 11, color = "on_surface_variant" }),
      }),
    }),
    hRule("library-rule"),
  }
  if S.showHelp then table.insert(kids, helpCard()) end
  if bodyNode then
    table.insert(kids, bodyNode)
  else
    table.insert(kids, ui.scroll({
      key = "scroll-library",
      flexGrow = 1, minHeight = 0, gap = (S.libView == "list") and 8 or GAP, padding = PAD,
      align = "stretch", justify = "start",
    }, bodyKids))
  end
  return ui.column({
    key = "view-library",
    flexGrow = 1, gap = 0, align = "stretch", justify = "start",
  }, kids)
end

-- ───────────────────────── HISTORY & BOOKMARKS ─────────────────────────

local function historyView()
  local topActions = {}
  if #S.history > 0 then
    table.insert(topActions, ui.button({
      key = "hist-clear", text = "Clear All", glyph = "trash", variant = "ghost", controlSize = "sm",
      onClick = function() S.history = {} saveHistory() render() end,
    }))
  end
  local topbar = panelTopBar("history", "Recent", "Reading History (" .. #S.history .. ")", topActions)
  if #S.history == 0 then
    local kids = { topbar, hRule("history-empty-rule") }
    if S.showHelp then table.insert(kids, helpCard()) end
    table.insert(kids, emptyState("history", "No reading history yet", "Every chapter and page you read will be tracked here for instant resume.", "Go Home", function() S.tab = "home" render() end))
    return ui.column({ key = "view-history", flexGrow = 1, gap = 0, align = "stretch", justify = "start" }, kids)
  end
  local rows = {}
  local lastGroup = ""
  local todayStr = os.date("%Y-%m-%d")
  local yestStr = os.date("%Y-%m-%d", os.time() - 86400)
  local weekCutoff = (os.time() - 7 * 86400) * 1000
  for i, h in ipairs(S.history) do
    local tsMs = tonumber(h.updatedAt) or 0
    local grp = "Older"
    if tsMs > 0 then
      local ds = os.date("%Y-%m-%d", math.floor(tsMs / 1000))
      if ds == todayStr then grp = "Today"
      elseif ds == yestStr then grp = "Yesterday"
      elseif tsMs >= weekCutoff then grp = "This Week" end
    end
    if grp ~= lastGroup then
      lastGroup = grp
      table.insert(rows, ui.label({
        key = "hgrp-" .. grp,
        text = string.upper(grp),
        fontSize = 10, fontWeight = "bold", color = "primary",
        paddingV = 4,
      }))
    end
    local chLabel = (h.lastNum and h.lastNum ~= "") and ("Chapter " .. h.lastNum) or "Chapter"
    local pgLabel = (h.totalPages and h.totalPages > 0) and ("Page " .. (h.lastPage or 1) .. " / " .. h.totalPages) or ""
    local frac = (h.totalPages and h.totalPages > 0) and ((h.lastPage or 1) / h.totalPages) or 0
    table.insert(rows, ui.row({
      key = "h-" .. h.id .. "-" .. i, gap = 12, padding = 10, radius = 10, align = "center",
      fill = "surface_container_low",
      onClick = function() openManga(h) end,
    }, {
      coverBox(h.cover, 48, 68, 6),
      ui.column({ flexGrow = 1, gap = 4, align = "start" }, {
        ui.label({ text = h.title, fontSize = 13, fontWeight = "bold", color = "on_surface", maxLines = 1 }),
        ui.label({ text = chLabel .. (pgLabel ~= "" and ("  ·  " .. pgLabel) or ""), fontSize = 11, color = "on_surface_variant" }),
        ui.progress({ progress = clamp(frac, 0, 1), height = 3, width = 240, fill = "primary", track = "surface_container_high", radius = 2 }),
      }),
      ui.button({ text = "Resume", glyph = "player-play", variant = "primary", controlSize = "sm", onClick = function() quickResume(h) end }),
      ui.button({ glyph = "trash", variant = "ghost", controlSize = "sm", tooltip = "Remove", onClick = function() table.remove(S.history, i) saveHistory() render() end }),
    }))
  end
  local kids = { topbar, hRule("history-rule") }
  if S.showHelp then table.insert(kids, helpCard()) end
  table.insert(kids, ui.scroll({
    key = "scroll-history",
    flexGrow = 1, minHeight = 0, gap = 8, padding = PAD,
    align = "stretch", justify = "start",
  }, rows))
  return ui.column({
    key = "view-history",
    flexGrow = 1, gap = 0, align = "stretch", justify = "start",
  }, kids)
end

local function bookmarksView()
  local topActions = {}
  if #S.bookmarks > 0 then
    table.insert(topActions, ui.button({
      key = "bm-clear", text = "Clear All", glyph = "trash", variant = "ghost", controlSize = "sm",
      onClick = function() S.bookmarks = {} saveBookmarks() render() end,
    }))
  end
  local topbar = panelTopBar("bookmarks", "Saved Panels", "Bookmarks (" .. #S.bookmarks .. ")", topActions)
  if #S.bookmarks == 0 then
    local kids = { topbar, hRule("bookmarks-empty-rule") }
    if S.showHelp then table.insert(kids, helpCard()) end
    table.insert(kids, emptyState("star", "No bookmarked pages yet", "While reading any chapter, press Shift+B or click the Bookmark button to save favorite panels.", "Explore Home", function() S.tab = "home" render() end))
    return ui.column({ key = "view-bookmarks", flexGrow = 1, gap = 0, align = "stretch", justify = "start" }, kids)
  end
  local rows = {}
  for i, b in ipairs(S.bookmarks) do
    table.insert(rows, ui.row({
      key = "bm-" .. b.key, gap = 12, padding = 10, radius = 10, align = "center",
      fill = "surface_container_low",
    }, {
      coverBox(b.cover, 48, 68, 6),
      ui.column({ flexGrow = 1, gap = 4, align = "start" }, {
        ui.label({ text = b.title, fontSize = 13, fontWeight = "bold", color = "on_surface", maxLines = 1 }),
        pill("CH. " .. b.chapterNum .. "  ·  PAGE " .. b.page .. (b.totalPages > 0 and (" / " .. b.totalPages) or ""), "primary/0.16", "primary"),
      }),
      ui.button({ text = "Jump", glyph = "arrow-up-right", variant = "primary", controlSize = "sm", onClick = function() quickResume(b, b.chapterId, b.page) end }),
      ui.button({ glyph = "trash", variant = "ghost", controlSize = "sm", tooltip = "Remove bookmark", onClick = function() table.remove(S.bookmarks, i) saveBookmarks() render() end }),
    }))
  end
  local kids = { topbar, hRule("bookmarks-rule") }
  if S.showHelp then table.insert(kids, helpCard()) end
  table.insert(kids, ui.scroll({
    key = "scroll-bookmarks",
    flexGrow = 1, minHeight = 0, gap = 8, padding = PAD,
    align = "stretch", justify = "start",
  }, rows))
  return ui.column({
    key = "view-bookmarks",
    flexGrow = 1, gap = 0, align = "stretch", justify = "start",
  }, kids)
end

-- ───────────────────────── SETTINGS & STATS ─────────────────────────

-- ───────────────────────── UPDATES & LOCAL CBZ ─────────────────────────

local function updatesView()
  local topbar = panelTopBar("updates", "Library Feed", "Chapter Updates", {
    ui.button({
      key = "upd-check", text = S.updatesLoading and "Checking…" or "Check Now",
      glyph = "refresh", variant = "primary", controlSize = "sm",
      enabled = not S.updatesLoading,
      onClick = checkLibraryUpdates,
    }),
    ui.button({
      key = "upd-clear", text = "Mark Seen", variant = "ghost", controlSize = "sm",
      onClick = function()
        for sid, info in pairs(S.updates) do
          local e = libEntry(sid)
          if e and (info.totalChapters or 0) > (e.totalChapters or 0) then
            e.totalChapters = info.totalChapters
          end
        end
        saveLibrary()
        S.unreadCount = 0
        saveUpdates()
        render()
      end,
    }),
  })

  local rows = {}
  for _, e in ipairs(S.library) do
    local u = S.updates[e.id]
    local isNew = u and (u.totalChapters or 0) > (e.totalChapters or 0)
    local sub = u and ("Latest: Ch. " .. tostring(u.latestNum or "?") .. "  ·  " .. tostring(u.totalChapters or 0) .. " total" .. (shortDate(u.publishAt) ~= "" and ("  ·  " .. shortDate(u.publishAt)) or "")) or "Not checked yet"
    table.insert(rows, ui.row({
      key = "up-" .. e.id, gap = 12, padding = 10, radius = 12, align = "center",
      fill = isNew and "primary/0.10" or "surface_container_low",
      onClick = function() openManga(e) end,
    }, {
      coverBox(e.cover, 48, 68, 6),
      ui.column({ flexGrow = 1, gap = 4, align = "start" }, {
        ui.row({ gap = 6, align = "center" }, {
          ui.label({ text = e.title, fontSize = 13, fontWeight = "bold", color = "on_surface", maxLines = 1 }),
          isNew and pill("NEW", "primary/0.22", "primary") or pill("UP TO DATE", "on_surface/0.08", "on_surface_variant"),
        }),
        ui.label({ text = sub, fontSize = 11, color = "on_surface_variant" }),
      }),
      ui.button({
        text = isNew and "Read New" or "Open", glyph = "player-play",
        variant = isNew and "primary" or "outline", controlSize = "sm",
        onClick = function()
          if isNew and u.latestId then quickResume(e, u.latestId, 1) else openManga(e) end
        end,
      }),
    }))
  end

  local kids = { topbar, hRule("upd-rule") }
  if S.showHelp then table.insert(kids, helpCard()) end
  if #S.library == 0 then
    table.insert(kids, emptyState("bell", "Nothing to track yet", "Save series to your library, then hit Check Now to detect new chapters.", "Explore Discover", function() S.tab = "discover" if #S.list == 0 then loadDiscover(true) else render() end end))
  else
    table.insert(kids, ui.scroll({
      key = "scroll-updates", flexGrow = 1, minHeight = 0, gap = 8, padding = PAD,
      align = "stretch", justify = "start",
    }, rows))
  end
  return ui.column({ key = "view-updates", flexGrow = 1, gap = 0, align = "stretch", justify = "start" }, kids)
end

local function localView()
  local topbar = panelTopBar("local", "Offline Reader", "Local CBZ & Folders", {
    ui.button({
      key = "loc-refresh", text = S.localLoading and "Scanning…" or "Rescan",
      glyph = "refresh", variant = "primary", controlSize = "sm",
      enabled = not S.localLoading,
      onClick = loadLocalLibrary,
    }),
  })
  local kids = { topbar, hRule("loc-rule") }
  if S.showHelp then table.insert(kids, helpCard()) end
  if S.localErr then
    table.insert(kids, ui.column({ padding = PAD, flexGrow = 0 }, { errorBanner(S.localErr, loadLocalLibrary) }))
  end
  if #S.localSeries == 0 and not S.localLoading then
    table.insert(kids, emptyState(
      "folder-open", "No local CBZ or chapter folders found",
      "Download chapters from Series Detail or place .cbz files in " .. (S.localRoot ~= "" and S.localRoot or (dlDir .. "/Manga")),
      "Scan Folder", loadLocalLibrary
    ))
  else
    local rows = {}
    for _, ser in ipairs(S.localSeries) do
      local itemRows = {}
      for idx, it in ipairs(ser.items or {}) do
        local meta = (it.kind == "cbz") and ("CBZ · " .. math.floor((it.size or 0) / 1024) .. " KB") or ("Folder · " .. tostring(it.pages or 0) .. " pages")
        table.insert(itemRows, ui.row({
          key = "li-" .. idx .. "-" .. it.path, gap = 8, paddingH = 10, paddingV = 6, radius = 8,
          fill = "surface_container", align = "center",
        }, {
          ui.glyph({ name = (it.kind == "cbz") and "file-zip" or "folder", size = 14, color = "primary" }),
          ui.label({ text = it.name, fontSize = 12, color = "on_surface", flexGrow = 1, maxLines = 1 }),
          ui.label({ text = meta, fontSize = 10, color = "on_surface_variant" }),
          ui.button({ text = "Read", glyph = "player-play", variant = "primary", controlSize = "sm", onClick = function() openLocalChapter(ser.title, it) end }),
        }))
      end
      table.insert(rows, ui.column({
        key = "ls-" .. ser.title, gap = 6, padding = 12, radius = 12, fill = "surface_container_low",
      }, {
        ui.row({ gap = 8, align = "center" }, {
          ui.glyph({ name = "books", size = 16, color = "primary" }),
          ui.label({ text = ser.title, fontSize = 14, fontWeight = "bold", color = "on_surface", flexGrow = 1 }),
          pill(#(ser.items or {}) .. " FILES", "on_surface/0.08", "on_surface_variant"),
        }),
        ui.column({ gap = 4 }, itemRows),
      }))
    end
    table.insert(kids, ui.scroll({
      key = "scroll-local", flexGrow = 1, minHeight = 0, gap = 10, padding = PAD,
      align = "stretch", justify = "start",
    }, rows))
  end
  return ui.column({ key = "view-local", flexGrow = 1, gap = 0, align = "stretch", justify = "start" }, kids)
end

local function settingsView()
  local function optRow(title, desc, buttons)
    return ui.row({
      gap = 12, padding = 14, radius = 12, align = "center",
      fill = "surface_container_low",
    }, {
      ui.column({ flexGrow = 1, gap = 2 }, {
        ui.label({ text = title, fontSize = 13, fontWeight = "bold", color = "on_surface" }),
        ui.label({ text = desc, fontSize = 11, color = "on_surface_variant" }),
      }),
      ui.row({ gap = 4 }, buttons),
    })
  end

  local function choiceBtns(field, choices)
    local out = {}
    for _, c in ipairs(choices) do
      table.insert(out, ui.button({
        key = "pref-" .. field .. "-" .. tostring(c[1]),
        text = c[2], controlSize = "sm",
        variant = (S.prefs[field] == c[1]) and "primary" or "ghost",
        onClick = function() S.prefs[field] = c[1] savePrefs() render() end,
      }))
    end
    return out
  end

  local function statBox(label, value, glyph)
    return ui.column({ flexGrow = 1, padding = 14, gap = 6, radius = 12, fill = "surface_container_low", align = "start" }, {
      ui.glyph({ name = glyph, size = 18, color = "primary" }),
      ui.label({ text = tostring(value), fontSize = 22, fontWeight = "bold", color = "on_surface" }),
      ui.label({ text = label, fontSize = 11, color = "on_surface_variant" }),
    })
  end

  -- 7-day reading activity bar chart
  local chartCols = {}
  local maxPg = 1
  local now = os.time()
  local days = {}
  for d = 6, 0, -1 do
    local dk = os.date("%Y-%m-%d", now - d * 86400)
    local de = (S.stats.daily and S.stats.daily[dk]) or { ch = 0, pg = 0 }
    local pg = de.pg or 0
    if pg > maxPg then maxPg = pg end
    table.insert(days, { label = os.date("%a", now - d * 86400), pg = pg, ch = de.ch or 0 })
  end
  for i, day in ipairs(days) do
    local barH = math.max(4, math.floor((day.pg / maxPg) * 56))
    table.insert(chartCols, ui.column({ key = "day-" .. i, flexGrow = 1, gap = 4, align = "center", justify = "end" }, {
      ui.label({ text = (day.pg > 0) and tostring(day.pg) or "", fontSize = 9, color = "on_surface_variant" }),
      ui.box({ width = 28, height = barH, radius = 4, fill = (day.pg > 0) and "primary" or "surface_container_high" }),
      ui.label({ text = day.label, fontSize = 10, color = "on_surface_variant" }),
    }))
  end

  local colChips = {}
  for i, c in ipairs(S.collections) do
    table.insert(colChips, ui.button({
      key = "scol-" .. i, text = c.name .. " ×", controlSize = "sm", variant = "secondary",
      tooltip = "Delete collection",
      onClick = function() table.remove(S.collections, i) saveCollections() render() end,
    }))
  end

  local content = {
    ui.row({ gap = 12 }, {
      statBox("Chapters Read", S.stats.chaptersRead, "book-open"),
      statBox("Pages Viewed", S.stats.pagesViewed, "file-text"),
      statBox("Day Streak", (S.stats.currentStreak or 0) .. "d", "flame"),
      statBox("Best Streak", (S.stats.bestStreak or 0) .. "d", "trophy"),
    }),
    ui.column({ padding = 14, gap = 8, radius = 12, fill = "surface_container_low" }, {
      ui.label({ text = "7-Day Reading Activity (pages)", fontSize = 12, fontWeight = "bold", color = "on_surface" }),
      ui.row({ gap = 8, height = 92, align = "end", justify = "space_between" }, chartCols),
    }),
    ui.label({ text = "Reader Preferences", fontSize = 14, fontWeight = "bold", color = "on_surface" }),
    optRow("Default Reading Mode", "Auto picks Strip for Manhwa, RTL for Manga, LTR otherwise.", choiceBtns("mode", { { "auto", "Auto" }, { "rtl", "RTL" }, { "ltr", "LTR" }, { "strip", "Strip" } })),
    optRow("Side-by-Side Pages", "Number of pages shown side-by-side in paged mode (1 to 5).", {
      ui.label({ text = tostring(pageStep()), fontSize = 12, fontWeight = "bold", color = "primary", width = 18 }),
      ui.slider({
        key = "set-ppv", min = 1, max = 5, step = 1, value = pageStep(), width = 180,
        onChange = function(v)
          local nv = clamp(math.floor(tonumber(v) + 0.5), 1, 5)
          if nv ~= S.prefs.pagesPerView then
            S.prefs.pagesPerView = nv
            S.prefs.spread = (nv > 1)
            savePrefs()
            render()
          end
        end,
      }),
    }),
    optRow("Auto-Advance Chapter", "Jump automatically to the next chapter at the end of a chapter.", choiceBtns("autoAdvance", { { true, "On" }, { false, "Off" } })),
    optRow("Auto-Scroll Speed", "Interval between auto-turns when Auto-Scroll (a) is enabled.", choiceBtns("scrollSpeed", { { 1, "Slow" }, { 2, "Medium" }, { 3, "Fast" } })),
    optRow("Click Zone Hints", "Show subtle left / center / right turn guide in paged mode.", choiceBtns("clickHints", { { false, "Off" }, { true, "On" } })),
    optRow("Default Page Fit", "Fit page edge-to-edge width or whole page inside viewport.", choiceBtns("fit", { { "width", "Width" }, { "page", "Page" } })),
    optRow("Strip Page Gap", "Vertical spacing between images in continuous strip mode.", choiceBtns("stripGap", { { 0, "0px" }, { 8, "8px" }, { 16, "16px" } })),
    optRow("Reader Backdrop", "Background tone behind manga pages.", choiceBtns("backdrop", { { "theme", "Theme" }, { "dim", "Dim" }, { "black", "Black" } })),
    optRow("Preload Window", "How many upcoming pages to cache ahead.", choiceBtns("preload", { { 2, "2" }, { 4, "4" }, { 6, "6" } })),
    optRow("Default Chapter Order", "Sort order when opening series details.", choiceBtns("chSort", { { "desc", "Newest" }, { "asc", "Oldest" } })),
    optRow("Chapter Download Format", "Choose comic archive (.cbz) or folder of raw images.", choiceBtns("dlFormat", { { "cbz", "CBZ" }, { "folder", "Folder" } })),
    optRow("Content Rating", "Multi-select rating filter: toggle any combination of SFW, Sketchy, and NSFW.", (function()
      local r, out = ensureRatings(), {}
      for _, rt in ipairs({ { "sfw", "SFW" }, { "sketchy", "Sketchy" }, { "nsfw", "NSFW" } }) do
        table.insert(out, ui.button({
          key = "set-rt-" .. rt[1], text = rt[2], controlSize = "sm",
          variant = r[rt[1]] and "primary" or "ghost",
          onClick = function() toggleRating(rt[1]) render() end,
        }))
      end
      return out
    end)()),
    optRow("Grid Density", "Columns shown in Home, Discover, and Library grids (always fits flush inside the panel).", choiceBtns("gridCols", { { 3, "3 (Large)" }, { 4, "4 (Balanced)" }, { 5, "5 (Compact)" } })),
    optRow("Reader Width", "Maximum manga page width in the reader. Keeps comfortable margins on wide panels.", choiceBtns("readerWidth", { { 720, "720" }, { 860, "860" }, { 980, "980" }, { 0, "Full" } })),
    ui.label({ text = "Custom Collections", fontSize = 14, fontWeight = "bold", color = "on_surface" }),
    ui.column({ padding = 14, gap = 8, radius = 12, fill = "surface_container_low" }, {
      ui.row({ gap = 8, align = "center" }, {
        ui.input({ key = "new-col", placeholder = "New collection name (e.g. Peak, Re-read)…", flexGrow = 1, onChange = function(v) S.newCollectionText = v end, onSubmit = function(v) addCollection(v or S.newCollectionText) S.newCollectionText = "" render() end }),
        ui.button({ text = "Add", glyph = "plus", variant = "primary", controlSize = "sm", onClick = function() addCollection(S.newCollectionText) S.newCollectionText = "" render() end }),
      }),
      (#colChips > 0) and ui.row({ gap = 4, align = "center" }, colChips) or ui.label({ text = "No custom collections yet.", fontSize = 11, color = "on_surface_variant" }),
    }),
    ui.label({ text = "Backup & Maintenance", fontSize = 14, fontWeight = "bold", color = "on_surface" }),
    optRow("Library Backup (JSON)", "Export or restore library, shelves, ratings, notes, bookmarks & history.", {
      ui.button({ text = "Export", glyph = "download", variant = "outline", controlSize = "sm", onClick = exportBackup }),
      ui.button({ text = "Import", glyph = "upload", variant = "outline", controlSize = "sm", onClick = importBackup }),
    }),
    optRow("Image Cache & Data", "Free cached images or reset reading statistics.", {
      ui.button({ text = "Clear Cache", variant = "outline", controlSize = "sm", onClick = function() local n = pruneCache(true) noctalia.notify("Cache cleared", n .. " cached images removed") end }),
      ui.button({ text = "Reset Stats", variant = "ghost", controlSize = "sm", onClick = function() S.stats = { chaptersRead = 0, pagesViewed = 0, daily = {}, currentStreak = 0, bestStreak = 0 } saveStats() render() end }),
    }),
  }
  local topbar = panelTopBar("settings", "Preferences", "Settings & Reading Stats", {
    ui.button({
      key = "set-clear-cache", text = "Clear Cache", glyph = "trash", variant = "ghost", controlSize = "sm",
      onClick = function() local n = pruneCache(true) noctalia.notify("Cache cleared", n .. " cached images removed") end,
    }),
  })
  local kids = { topbar, hRule("settings-rule") }
  if S.showHelp then table.insert(kids, helpCard()) end
  table.insert(kids, ui.scroll({
    key = "scroll-settings",
    flexGrow = 1, minHeight = 0, gap = 10, padding = PAD,
    align = "stretch", justify = "start",
  }, content))
  return ui.column({
    key = "view-settings",
    flexGrow = 1, gap = 0, align = "stretch", justify = "start",
  }, kids)
end

-- ───────────────────────── SERIES DETAIL VIEW ─────────────────────────

local function detailView()
  local sel = S.sel
  local m = S.manga
  local e = m and libEntry(m.id) or nil
  local inLib = e ~= nil

  local headerRight = {}
  if m then
    table.insert(headerRight, ui.button({
      key = "d-lib",
      text = inLib and "In Library" or "Save to Library",
      glyph = inLib and "bookmark-filled" or "bookmark",
      variant = inLib and "primary" or "outline", controlSize = "sm",
      onClick = function()
        local added = addOrToggleLibrary(m)
        noctalia.notify(added and "Saved to library" or "Removed from library", m.title)
        render()
      end,
    }))
  end
  table.insert(headerRight, ui.button({
    key = "d-help", glyph = "keyboard",
    variant = S.showHelp and "secondary" or "ghost", controlSize = "sm",
    tooltip = "Keyboard shortcuts (?)",
    onClick = function() S.showHelp = not S.showHelp render() end,
  }))
  table.insert(headerRight, ui.button({
    key = "d-close", glyph = "x", variant = "ghost", controlSize = "sm",
    tooltip = "Close",
    onClick = function() panel.close() end,
  }))

  local header = ui.row({
    key = "detail-header",
    flexGrow = 0, height = 50,
    gap = 8, paddingH = PAD, align = "center", fill = "surface_container_low",
  }, {
    ui.button({ key = "d-back", text = "Back", glyph = "arrow-left", variant = "ghost", controlSize = "sm", onClick = function() S.view, S.manga = "main", nil render() end }),
    ui.label({ text = sel and sel.title or "", fontSize = 14, fontWeight = "bold", color = "on_surface", flexGrow = 1, maxLines = 1 }),
    ui.row({ gap = 4, align = "center", flexGrow = 0 }, headerRight),
  })

  if S.detailLoading then
    return ui.column({ key = "view-detail", flexGrow = 1, gap = 0, align = "stretch", justify = "start" }, {
      header, hRule("detail-load-rule"),
      ui.row({ gap = 18, padding = PAD, align = "start", flexGrow = 0 }, {
        ui.box({ width = 144, height = 204, radius = 10, fill = "surface_container_high" }),
        ui.column({ flexGrow = 1, gap = 10 }, {
          ui.box({ width = 360, height = 24, radius = 6, fill = "surface_container_high" }),
          ui.box({ width = 200, height = 14, radius = 5, fill = "surface_container_high" }),
          ui.box({ width = 520, height = 80, radius = 10, fill = "surface_container_high/0.6" }),
        }),
      }),
    })
  end

  if S.detailErr or not m then
    return ui.column({ key = "view-detail", flexGrow = 1, gap = 0, align = "stretch", justify = "start" }, {
      header, hRule("detail-err-rule"),
      ui.column({ padding = PAD, flexGrow = 0 }, { errorBanner(S.detailErr or "Failed to load series", function() openManga(sel) end) }),
    })
  end

  local lr = lastReadInfo(m.id)
  local lastId = lr and lr.last or ""
  local readCount = countReadChapters(m.id)
  local totalCh = #m.chapters
  local progFrac = (totalCh > 0) and (readCount / totalCh) or 0

  -- Badges
  local badges = {}
  if m.type and m.type ~= "" then table.insert(badges, pill(string.upper(m.type), "primary/0.18", "primary")) end
  if m.status and m.status ~= "" then table.insert(badges, pill(string.upper(m.status), "tertiary/0.18", "tertiary")) end
  if m.year and m.year ~= "" then table.insert(badges, pill(m.year, "on_surface/0.08", "on_surface_variant")) end
  table.insert(badges, pill(totalCh .. " CHAPTERS", "on_surface/0.08", "on_surface_variant"))

  -- Genre chips (max 5 so they stay cleanly inside the hero card width)
  local tagBtns = {}
  for i = 1, math.min(5, #(m.tags or {})) do
    local tag = m.tags[i]
    table.insert(tagBtns, ui.button({
      key = "mtag-" .. i, text = tag, variant = "ghost", controlSize = "sm",
      onClick = function() jumpToGenre(tag) end,
    }))
  end

  -- Compact shelf pills
  local compactShelf = { reading = "Reading", planned = "Plan", completed = "Done", on_hold = "Hold" }
  local shelfPills = {}
  for _, sh in ipairs(SHELVES) do
    if sh.id ~= "all" then
      local active = e and ((e.shelf or "reading") == sh.id)
      table.insert(shelfPills, ui.button({
        key = "sh-" .. sh.id, text = compactShelf[sh.id] or sh.label, controlSize = "sm",
        variant = active and "secondary" or "ghost",
        onClick = function() addOrToggleLibrary(m, sh.id) render() end,
      }))
    end
  end

  -- CTAs (split into two neat rows so nothing overflows the hero card)
  local ctas = {
    ui.button({
      key = "cta-go",
      text = (lr and lr.lastNum and lr.lastNum ~= "") and ("Continue Ch. " .. lr.lastNum) or "Start Reading",
      glyph = "player-play", variant = "primary", enabled = totalCh > 0, controlSize = "sm",
      onClick = function()
        if lr and lr.last then
          for _, ch in ipairs(m.chapters) do if ch.id == lr.last then openChapter(ch, lr.lastPage or 1) return end end
        end
        if totalCh > 0 then openChapter(m.chapters[1], 1) end
      end,
    }),
  }
  if lr and lr.last ~= "" and totalCh > 0 and m.chapters[1] and m.chapters[1].id ~= lr.last then
    table.insert(ctas, ui.button({ key = "cta-first", text = "First Ch.", variant = "outline", controlSize = "sm", onClick = function() openChapter(m.chapters[1], 1) end }))
  end
  table.insert(ctas, ui.button({ key = "cta-mode", text = "Mode: " .. modeLabel(), variant = "ghost", controlSize = "sm", onClick = cycleMode }))

  local heroInfo = {
    ui.label({ text = m.title, fontSize = 20, fontWeight = "bold", color = "on_surface", maxLines = 2 }),
  }
  if #m.authors > 0 then
    table.insert(heroInfo, ui.label({ text = table.concat(m.authors, " · "), fontSize = 12, color = "on_surface_variant", maxLines = 1 }))
  end
  table.insert(heroInfo, ui.row({ gap = 6, align = "center" }, badges))
  table.insert(heroInfo, ui.row({ gap = 8, align = "center", paddingV = 2 }, ctas))
  table.insert(heroInfo, ui.row({ gap = 8, align = "center" }, {
    starRow(e and e.rating or 0, function(r) setSeriesRating(m, r) end),
    ui.spacer({ flexGrow = 1 }),
    ui.row({ gap = 2, align = "center" }, shelfPills),
  }))
  if #S.collections > 0 then
    local colRow = { ui.label({ text = "Collections:", fontSize = 10, color = "on_surface_variant" }) }
    for ci, col in ipairs(S.collections) do
      local active = seriesInCollection(col.name, m.id)
      table.insert(colRow, ui.button({
        key = "dcol-" .. ci, text = col.name, controlSize = "sm",
        variant = active and "primary" or "ghost",
        onClick = function() toggleSeriesInCollection(ci, m.id) end,
      }))
    end
    table.insert(heroInfo, ui.row({ gap = 3, align = "center" }, colRow))
  end
  if #tagBtns > 0 then table.insert(heroInfo, ui.row({ gap = 3, align = "center" }, tagBtns)) end
  if m.description ~= "" then
    table.insert(heroInfo, ui.label({ text = m.description, fontSize = 11, color = "on_surface_variant", maxLines = 3, maxWidth = innerW() - 190 }))
  end

  local hero = ui.row({
    key = "detail-hero",
    flexGrow = 0,
    gap = 14, padding = 12, radius = 12, align = "start", fill = "surface_container_low",
  }, {
    coverBox(m.image, 124, 176, 8),
    ui.column({ flexGrow = 1, gap = 5, align = "start" }, heroInfo),
  })

  -- Personal reading note (display / inline edit using setSeriesNote)
  local currentNote = (e and e.note) or ""
  local noteCard
  if S.editingNote then
    noteCard = ui.row({
      key = "detail-note-edit",
      flexGrow = 0,
      gap = 8, paddingH = 12, paddingV = 8, radius = 10, align = "center",
      fill = "surface_container_low", border = "primary/0.3", borderWidth = 1,
    }, {
      ui.glyph({ name = "note", size = 14, color = "primary" }),
      ui.input({
        key = "detail-note-input",
        placeholder = "Write a personal note about this series…",
        value = S.noteDraft,
        controlSize = "sm",
        flexGrow = 1,
        onChange = function(v) S.noteDraft = v end,
        onSubmit = function(v)
          setSeriesNote(m, v or S.noteDraft)
          S.editingNote = false
          noctalia.notify("Note saved", m.title)
          render()
        end,
      }),
      ui.button({
        key = "detail-note-save", text = "Save", variant = "primary", controlSize = "sm",
        onClick = function()
          setSeriesNote(m, S.noteDraft)
          S.editingNote = false
          noctalia.notify("Note saved", m.title)
          render()
        end,
      }),
      ui.button({
        key = "detail-note-cancel", text = "Cancel", variant = "ghost", controlSize = "sm",
        onClick = function() S.editingNote = false render() end,
      }),
    })
  else
    noteCard = ui.row({
      key = "detail-note-view",
      flexGrow = 0,
      gap = 8, paddingH = 12, paddingV = 7, radius = 10, align = "center",
      fill = "surface_container_low",
    }, {
      ui.glyph({ name = "note", size = 14, color = (currentNote ~= "") and "primary" or "on_surface_variant/0.6" }),
      ui.label({
        text = (currentNote ~= "") and currentNote or "No personal note yet.",
        fontSize = 11,
        color = (currentNote ~= "") and "on_surface" or "on_surface_variant",
        flexGrow = 1,
        maxLines = 2,
      }),
      ui.button({
        key = "detail-note-edit-btn",
        text = (currentNote ~= "") and "Edit Note" or "Add Note",
        glyph = "pencil",
        variant = "ghost",
        controlSize = "sm",
        onClick = function()
          S.noteDraft = currentNote
          S.editingNote = true
          render()
        end,
      }),
    })
  end

  -- Progress strip + batch actions
  local progCard = ui.row({
    key = "detail-prog",
    flexGrow = 0,
    gap = 12, paddingH = 12, paddingV = 8, radius = 10, align = "center",
    fill = "surface_container_low",
  }, {
    ui.column({ flexGrow = 1, gap = 4 }, {
      ui.label({ text = "Progress: " .. readCount .. " / " .. totalCh .. " chapters (" .. math.floor(progFrac * 100 + 0.5) .. "%)", fontSize = 11, fontWeight = "bold", color = "primary" }),
      ui.progress({ progress = clamp(progFrac, 0, 1), height = 4, width = 280, fill = "primary", track = "surface_container_high", radius = 2 }),
    }),
    ui.button({ text = "Queue 5", glyph = "download", controlSize = "sm", variant = "outline", tooltip = "Download next 5 chapters as " .. string.upper(S.prefs.dlFormat or "cbz"), onClick = function() queueNextChapters(m, 5) end }),
    ui.button({ text = S.anilistSyncing and "Syncing…" or "AniList", glyph = "refresh", controlSize = "sm", variant = "ghost", tooltip = "Sync progress to AniList (requires token in plugin settings)", enabled = not S.anilistSyncing, onClick = function() syncAniList(m) end }),
    ui.button({ text = "Mark all read", controlSize = "sm", variant = "outline", onClick = function() markAllChapters(m, true) end }),
    ui.button({ text = "Clear read", controlSize = "sm", variant = "ghost", onClick = function() markAllChapters(m, false) end }),
  })

  -- Chapters
  local ordered = {}
  if S.prefs.chSort == "desc" then
    for i = #m.chapters, 1, -1 do table.insert(ordered, m.chapters[i]) end
  else
    for i = 1, #m.chapters do table.insert(ordered, m.chapters[i]) end
  end

  local needle = lower(S.chFilter)
  local chRows, totalMatch, shown = {}, 0, 0
  for _, ch in ipairs(ordered) do
    local label = (ch.title and ch.title ~= "") and ch.title or ("Chapter " .. (ch.chapter or "?"))
    if needle == "" or string.find(lower(label), needle, 1, true) then
      totalMatch = totalMatch + 1
      if shown < S.chShown then
        shown = shown + 1
        local isCurrent = (ch.id == lastId)
        local isRead = isChapterRead(m.id, ch.id)
        local dateTxt = shortDate(ch.publishAt)
        local rowRight = {}
        if dateTxt ~= "" then table.insert(rowRight, ui.label({ text = dateTxt, fontSize = 10, color = "on_surface_variant" })) end
        if isCurrent then table.insert(rowRight, pill("CURRENT", "primary/0.22", "primary"))
        elseif isRead then table.insert(rowRight, pill("READ", "on_surface/0.08", "on_surface_variant")) end
        table.insert(rowRight, ui.button({
          key = "chk-" .. ch.id, glyph = isRead and "check" or "circle",
          variant = "ghost", controlSize = "sm", tooltip = isRead and "Mark unread" or "Mark read",
          onClick = function() toggleChapterRead(m, ch) end,
        }))
        if S.downloadingCh[ch.id] then
          table.insert(rowRight, pill("SAVING…", "primary/0.16", "primary"))
        end
        table.insert(rowRight, ui.button({
          key = "dl-" .. ch.id,
          glyph = S.downloadingCh[ch.id] and "loader" or "download",
          variant = "ghost", controlSize = "sm",
          tooltip = S.downloadingCh[ch.id] and "Downloading…" or ("Download chapter as " .. string.upper(S.prefs.dlFormat or "cbz")),
          enabled = not S.downloadingCh[ch.id],
          onClick = function() downloadChapterCBZ(m, ch) end,
        }))
        table.insert(chRows, ui.row({
          key = "ch-" .. ch.id, gap = 8, paddingH = 12, paddingV = 6, radius = 8, align = "center",
          fill = isCurrent and "primary/0.12" or "surface_container_low",
          onClick = function() openChapter(ch, isCurrent and (lr.lastPage or 1) or 1) end,
        }, {
          ui.label({
            text = label, fontSize = 12,
            fontWeight = isCurrent and "bold" or "normal",
            color = isCurrent and "primary" or (isRead and "on_surface_variant" or "on_surface"),
            flexGrow = 1, maxLines = 1,
          }),
          ui.row({ gap = 6, align = "center" }, rowRight),
        }))
      end
    end
  end
  if totalMatch > shown then
    table.insert(chRows, ui.row({ justify = "center", paddingV = 8 }, {
      ui.button({ text = "Show more (" .. (totalMatch - shown) .. " left)", variant = "outline", onClick = function() S.chShown = S.chShown + CH_STEP render() end }),
    }))
  end

  local chToolbar = ui.row({ key = "detail-ch-toolbar", flexGrow = 0, gap = 8, align = "center" }, {
    ui.label({ text = "Chapters (" .. totalMatch .. ")", fontSize = 14, fontWeight = "bold", color = "on_surface" }),
    ui.spacer({ flexGrow = 1 }),
    ui.input({ key = "ch-flt", placeholder = "Filter chapters…", controlSize = "sm", width = 220, onChange = function(v) S.chFilter, S.chShown = v, CH_STEP render() end }),
    ui.button({
      key = "ch-sort", text = (S.prefs.chSort == "desc") and "Newest" or "Oldest",
      glyph = (S.prefs.chSort == "desc") and "sort-descending" or "sort-ascending",
      variant = "outline", controlSize = "sm",
      onClick = function() S.prefs.chSort = (S.prefs.chSort == "desc") and "asc" or "desc" savePrefs() render() end,
    }),
  })

  local kids = { header, hRule("detail-rule") }
  if S.showHelp then table.insert(kids, helpCard()) end
  table.insert(kids, ui.column({
    key = "detail-body",
    padding = PAD, paddingV = 10, gap = 8, flexGrow = 1, minHeight = 0, align = "stretch", justify = "start",
  }, {
    hero, noteCard, progCard, chToolbar,
    ui.scroll({
      key = "scroll-detail-chapters",
      flexGrow = 1, minHeight = 0, gap = 4, align = "stretch", justify = "start",
    }, chRows),
  }))
  return ui.column({
    key = "view-detail",
    flexGrow = 1, gap = 0, align = "stretch", justify = "start",
  }, kids)
end

-- ───────────────────────── THEATER READER ─────────────────────────

local lastProgMs = 0

local function refreshOutput()
  local ok, outs = pcall(noctalia.outputs)
  if not ok or type(outs) ~= "table" then return end
  local pick
  for _, o in ipairs(outs) do if o.focused then pick = o break end end
  pick = pick or outs[1]
  if pick then
    if pick.width and pick.width > 400 then outW = pick.width end
    if pick.height and pick.height > 300 then outH = pick.height end
  end
end

local function backdropFill()
  if S.prefs.backdrop == "black" then return "#000000" end
  if S.prefs.backdrop == "dim" then return "surface_container_lowest" end
  return "surface"
end

local function viewportH()
  local bar = BAR_H + (stripMode() and 0 or SCRUB_H)
  return math.max(320, outH - PANEL_MARGIN - 3 - bar)
end

local function maxPan()
  return math.max(0, math.floor((S.curW - (contentW() - 2 * EDGE)) / 2))
end

local function clampPan()
  local m = maxPan()
  if S.panX > m then S.panX = m elseif S.panX < -m then S.panX = -m end
end

local function setZoom(z) S.zoom = math.floor(clamp(z, ZOOM_MIN, ZOOM_MAX) * 100 + 0.5) / 100 clampPan() render() end
local function zoomStep(d) setZoom(S.zoom + d) end
local function resetZoom() S.zoom, S.panX = 1, 0 render() end
local function panBy(dx) if maxPan() > 0 then S.panX = S.panX + dx clampPan() render() end end
local function toggleFit() S.prefs.fit = (S.prefs.fit == "width") and "page" or "width" savePrefs() render() end

pageStep = function()
  return clamp(math.floor(tonumber(S.prefs.pagesPerView) or 1), 1, 5)
end

local function nextPageOrChapter()
  local step = pageStep()
  if S.pageIdx + step - 1 >= #S.pages then stepChapter(1, 1) else showPage(S.pageIdx + step, true) end
end
local function prevPageOrChapter()
  local step = pageStep()
  if S.pageIdx <= 1 then stepChapter(-1, true) else showPage(math.max(1, S.pageIdx - step), true) end
end

local function chapterDrawer()
  local m = S.manga
  if not m then return nil end
  local curId = S.chapter and S.chapter.id or ""
  local needle = lower(S.drawerFilter)
  local rows = {}
  for i = #m.chapters, 1, -1 do
    local ch = m.chapters[i]
    local label = (ch.title and ch.title ~= "") and ch.title or ("Chapter " .. (ch.chapter or "?"))
    if needle == "" or string.find(lower(label), needle, 1, true) then
      table.insert(rows, ui.button({
        key = "dr-" .. ch.id, text = label, contentAlign = "start", controlSize = "sm",
        variant = (ch.id == curId) and "primary" or "ghost",
        onClick = function() openChapter(ch, 1) end,
      }))
    end
  end
  return ui.column({
    key = "chapter-drawer", width = 250, flexGrow = 0, gap = 6, padding = 10, fill = "surface_container_low",
    align = "stretch", justify = "start",
  }, {
    ui.row({ align = "center", flexGrow = 0 }, {
      ui.label({ text = "Jump to Chapter", fontSize = 13, fontWeight = "bold", color = "on_surface", flexGrow = 1 }),
      ui.button({ glyph = "x", variant = "ghost", controlSize = "sm", onClick = function() S.showChapters = false render() end }),
    }),
    ui.input({ key = "dr-flt", placeholder = "Filter…", controlSize = "sm", flexGrow = 0, onChange = function(v) S.drawerFilter = v render() end }),
    hRule("drawer-rule"),
    ui.scroll({ key = "scroll-drawer", flexGrow = 1, minHeight = 0, gap = 2, align = "stretch", justify = "start" }, rows),
  })
end

local function readerOptsPanel()
  local function grp(label, field, opts)
    local bs = {}
    for _, o in ipairs(opts) do
      table.insert(bs, ui.button({
        key = "ro-" .. field .. "-" .. tostring(o[1]), text = o[2], controlSize = "sm",
        variant = (S.prefs[field] == o[1]) and "primary" or "ghost",
        onClick = function() S.prefs[field] = o[1] savePrefs() render() end,
      }))
    end
    return ui.row({ gap = 6, align = "center" }, {
      ui.label({ text = label, fontSize = 11, fontWeight = "bold", color = "on_surface_variant" }),
      ui.row({ gap = 2 }, bs),
    })
  end
  local pct = math.floor(S.zoom * 100 + 0.5)
  local ppv = pageStep()
  return ui.column({
    key = "reader-opts", flexGrow = 0, gap = 8, paddingH = 14, paddingV = 10,
    fill = "surface_container", border = "on_surface/0.12", borderWidth = 1,
  }, {
    ui.row({ gap = 16, align = "center" }, {
      grp("Mode", "mode", { { "auto", "Auto" }, { "rtl", "RTL" }, { "ltr", "LTR" }, { "strip", "Strip" } }),
      grp("Fit", "fit", { { "width", "Width" }, { "page", "Page" } }),
      grp("Backdrop", "backdrop", { { "theme", "Theme" }, { "dim", "Dim" }, { "black", "Black" } }),
      ui.spacer({ flexGrow = 1 }),
      ui.button({ glyph = "x", variant = "ghost", controlSize = "sm", tooltip = "Close options (o)", onClick = function() S.showReaderOpts = false render() end }),
    }),
    ui.row({ gap = 14, align = "center" }, {
      ui.row({ gap = 8, align = "center", width = 220 }, {
        ui.label({ text = "Pages: " .. ppv, fontSize = 11, fontWeight = "bold", color = "on_surface_variant" }),
        ui.slider({
          key = "ro-ppv", min = 1, max = 5, step = 1, value = ppv, flexGrow = 1,
          onChange = function(v)
            local nv = clamp(math.floor(tonumber(v) + 0.5), 1, 5)
            if nv ~= S.prefs.pagesPerView then
              S.prefs.pagesPerView = nv
              S.prefs.spread = (nv > 1)
              savePrefs()
              render()
            end
          end,
        }),
      }),
      grp("Auto-Adv", "autoAdvance", { { true, "On" }, { false, "Off" } }),
      grp("Speed", "scrollSpeed", { { 1, "Slow" }, { 2, "Med" }, { 3, "Fast" } }),
      grp("Hints", "clickHints", { { false, "Off" }, { true, "On" } }),
    }),
    ui.row({ gap = 16, align = "center" }, {
      grp("Gap", "stripGap", { { 0, "0px" }, { 8, "8px" }, { 16, "16px" } }),
      ui.row({ gap = 4, align = "center" }, {
        ui.label({ text = "Zoom", fontSize = 11, fontWeight = "bold", color = "on_surface_variant" }),
        ui.button({ key = "ro-zo", glyph = "minus", variant = "ghost", controlSize = "sm", tooltip = "Zoom out (Ctrl+-)", enabled = S.zoom > ZOOM_MIN + 0.001, onClick = function() zoomStep(-ZOOM_STEP) end }),
        ui.button({ key = "ro-zr", text = pct .. "%", variant = "outline", controlSize = "sm", tooltip = "Reset zoom (Ctrl+0)", onClick = resetZoom }),
        ui.button({ key = "ro-zi", glyph = "plus", variant = "ghost", controlSize = "sm", tooltip = "Zoom in (Ctrl++)", enabled = S.zoom < ZOOM_MAX - 0.001, onClick = function() zoomStep(ZOOM_STEP) end }),
      }),
      ui.spacer({ flexGrow = 1 }),
      ui.button({ key = "ro-dl", text = "Save Page", glyph = "download", variant = "outline", controlSize = "sm", onClick = saveCurrentPage }),
      ui.button({ key = "ro-help", text = "Shortcuts", glyph = "keyboard", variant = S.showHelp and "secondary" or "ghost", controlSize = "sm", onClick = function() S.showHelp = not S.showHelp render() end }),
    }),
  })
end

local function pageBody(bodyW)
  local path = wantPage(S.pageIdx)
  if not path then
    return ui.column({ flexGrow = 1, width = bodyW, align = "center", justify = "center", gap = 8, fill = backdropFill() }, {
      ui.glyph({ name = "photo", size = 34, color = "on_surface_variant/0.4" }),
      ui.label({ text = "Loading page " .. S.pageIdx .. " / " .. #S.pages .. "…", fontSize = 13, color = "on_surface_variant" }),
    })
  end

  local maxArtW = bodyW - 2 * EDGE - 16
  local base = (S.prefs.readerWidth and S.prefs.readerWidth > 0) and math.min(maxArtW, S.prefs.readerWidth) or maxArtW
  local kids = {}

  -- Subtle click-zone guide when enabled
  if S.prefs.clickHints then
    local leftTxt = rtlMode() and "← Next page" or "← Prev page"
    local rightTxt = rtlMode() and "Prev page →" or "Next page →"
    table.insert(kids, ui.row({ key = "click-hints", gap = 12, paddingH = 16, paddingV = 3, justify = "space_between", fill = "surface_container/0.4" }, {
      ui.label({ text = leftTxt, fontSize = 10, color = "on_surface_variant" }),
      ui.label({ text = "o: Options  ·  a: Auto-scroll  ·  g: Chapters", fontSize = 10, color = "on_surface_variant" }),
      ui.label({ text = rightTxt, fontSize = 10, color = "on_surface_variant" }),
    }))
  end

  -- Multi-page side-by-side rendering (1 to 5 pages, respects RTL vs LTR)
  local ppv = pageStep()
  local available = math.max(0, #S.pages - S.pageIdx + 1)
  local count = math.min(ppv, available)
  if count > 1 then
    local gapPx = 6
    local totalGap = gapPx * (count - 1)
    local slotW = math.max(80, math.floor((base - totalGap) / count))
    local imgs = {}
    for k = 0, count - 1 do
      local idx = S.pageIdx + k
      local p = wantPage(idx)
      local d = p and dims[p] or nil
      local r = (d and d[1] > 0) and (d[2] / d[1]) or 1.45
      local wEach = math.max(60, math.floor(slotW * S.zoom))
      if S.prefs.fit == "page" then
        local maxByH = math.floor(viewportH() / r)
        if maxByH < wEach then wEach = maxByH end
      end
      local hEach = math.max(1, math.floor(wEach * r))
      if p then
        table.insert(imgs, ui.image({
          key = "page-" .. idx, path = p, width = wEach, height = hEach,
          fit = d and "stretch" or "contain",
          onClick = nextPageOrChapter,
        }))
      else
        table.insert(imgs, ui.box({
          key = "page-ph-" .. idx, width = wEach, height = hEach,
          radius = 4, fill = "surface_container_high",
        }))
      end
    end
    if rtlMode() then
      local rev = {}
      for i = #imgs, 1, -1 do table.insert(rev, imgs[i]) end
      imgs = rev
    end
    S.curW = slotW * count + totalGap
    clampPan()
    table.insert(kids, ui.row({ key = "multi-page-row", gap = gapPx, align = "center", translateX = S.panX }, imgs))
  else
    local d = dims[path]
    local ratio = (d and d[1] > 0) and (d[2] / d[1]) or 1.45
    if S.prefs.fit == "page" then base = math.min(base, math.floor(viewportH() / ratio)) end
    local w = math.max(40, math.floor(base * S.zoom))
    local h = math.max(1, math.floor(w * ratio))
    S.curW = w
    clampPan()
    table.insert(kids, ui.image({
      key = "page", path = path, width = w, height = h,
      fit = d and "stretch" or "contain", translateX = S.panX,
      onClick = nextPageOrChapter,
    }))
  end

  return ui.scroll({
    key = "pg-" .. tostring(S.chapter and S.chapter.id or "") .. "-" .. S.pageIdx .. "-n" .. count,
    flexGrow = 1, minHeight = 0, gap = 0, align = "center", fill = backdropFill(),
  }, kids)
end

local function stripBody(bodyW)
  local maxArtW = bodyW - 2 * EDGE - 16
  local base = (S.prefs.readerWidth and S.prefs.readerWidth > 0) and math.min(maxArtW, S.prefs.readerWidth) or maxArtW
  local w = math.max(1, math.floor(base * S.zoom))
  S.curW = w
  clampPan()
  local n = #S.pages
  local base = clamp(S.stripBase, 1, n)
  local batchEnd = math.min(n, base + STRIP_BATCH - 1)
  local count = math.max(0, math.min(S.stripShown, batchEnd - base + 1))
  local gap = S.prefs.stripGap or 0
  local totalStripH = 0
  local kids = {}
  local i = base
  while i < base + count do
    local chunk, last = {}, math.min(base + count - 1, i + STRIP_CHUNK - 1)
    for j = i, last do
      local path = wantPage(j)
      if path then
        local d = dims[path]
        local h = (d and d[1] > 0) and math.max(1, math.floor(w * d[2] / d[1])) or math.floor(w * 1.6)
        totalStripH = totalStripH + h + gap
        table.insert(chunk, ui.image({ key = "strip-" .. j, path = path, width = w, height = h, fit = d and "stretch" or "contain", translateX = S.panX }))
      else
        local h = math.floor(w * 1.6)
        totalStripH = totalStripH + h + gap
        table.insert(chunk, ui.box({ key = "strip-" .. j, width = w, height = h, radius = 4, fill = "surface_container_high", translateX = S.panX }))
      end
    end
    table.insert(kids, ui.column({ key = "sc-" .. i, gap = gap, align = "center" }, chunk))
    i = last + 1
  end
  S.autoScrollMaxY = math.max(0, totalStripH - viewportH())

  local moreInBatch = base + count - 1 < batchEnd
  if moreInBatch then
    table.insert(kids, ui.row({ justify = "center", paddingV = 12 }, { ui.label({ text = "Loading more pages…", fontSize = 11, color = "on_surface_variant" }) }))
  elseif base + count - 1 < n then
    local nextPg = base + count
    table.insert(kids, ui.row({ justify = "center", padding = PAD }, {
      ui.button({
        text = "Load next pages (" .. nextPg .. " / " .. n .. ")", variant = "primary",
        onClick = function()
          S.stripBase, S.stripFocus, S.stripView = nextPg, nextPg, nextPg
          S.stripShown = math.min(STRIP_STEP, n - nextPg + 1)
          S.stripProg = nextPg / n
          evictPages(false)
          recordProgress(S.manga, S.chapter, nextPg, n, true)
          render()
        end,
      }),
    }))
  elseif chapterIndex(S.chapter and S.chapter.id) and S.manga and S.manga.chapters[chapterIndex(S.chapter.id) + 1] then
    table.insert(kids, ui.row({ justify = "center", padding = 20 }, {
      ui.button({ text = "Next Chapter", glyph = "arrow-right", variant = "primary", onClick = function() stepChapter(1, 1) end }),
    }))
  end

  local consumedBase = base - 1
  local flow = ui.column({
    key = "strip-flow", gap = gap, align = "center",
    translateY = S.autoScroll and -math.floor(S.autoScrollY or 0) or 0,
  }, kids)

  return ui.scroll({
    key = "strip-" .. tostring(S.chapter and S.chapter.id or "") .. "-" .. base,
    width = bodyW, flexGrow = 1, gap = 0, paddingH = EDGE, align = "center", fill = backdropFill(),
    revealKey = S.autoScroll and nil or ("strip-" .. S.stripFocus),
    onScroll = function(off, max)
      if S.autoScroll then return end
      off, max = tonumber(off) or 0, tonumber(max) or 0
      local f = max > 0 and off / max or 0
      local g = math.min(1, (consumedBase + f * count) / n)
      if count > 0 then S.stripView = clamp(base + math.floor(f * count), base, base + count - 1) end
      local now = noctalia.nowMs()
      if math.abs(g - S.stripProg) >= 0.015 and now - lastProgMs > 80 then
        S.stripProg, lastProgMs = g, now
        render()
      end
      if moreInBatch and max - off < 900 then
        S.stripShown = math.min(batchEnd - base + 1, S.stripShown + STRIP_STEP)
        render()
      end
    end,
  }, { flow })
end

local function readerBar()
  local ch = S.chapter
  local chText = (ch and ch.chapter and ch.chapter ~= "") and ("Ch. " .. ch.chapter) or "Chapter"
  local curIdx = ch and chapterIndex(ch.id)
  local hasPrevCh = curIdx and curIdx > 1
  local hasNextCh = curIdx and S.manga and curIdx < #S.manga.chapters
  local curPage = stripMode() and clamp(S.stripView, 1, math.max(1, #S.pages)) or S.pageIdx
  local ppv = pageStep()
  local endPage = stripMode() and curPage or math.min(#S.pages, curPage + ppv - 1)
  local pageBadge = (#S.pages > 0) and ((endPage > curPage) and (curPage .. "–" .. endPage .. " / " .. #S.pages) or (curPage .. " / " .. #S.pages)) or "—"
  local bmActive = isCurrentPageBookmarked()

  -- Lean, spacious primary bar — stretches naturally to panel width
  local kids = {
    ui.button({ key = "r-back", text = "Back", glyph = "arrow-left", variant = "ghost", controlSize = "sm", tooltip = "Back (b)", onClick = function() S.autoScroll = false evictPages(true) S.view = S.isLocalReader and "main" or "detail" render() end }),
    ui.label({ text = S.sel and S.sel.title or "", fontSize = 13, fontWeight = "bold", color = "on_surface", maxLines = 1, flexGrow = 1 }),
    pill(chText, "primary/0.18", "primary"),
    ui.button({ key = "r-pch", glyph = "player-skip-back", variant = "ghost", controlSize = "sm", enabled = hasPrevCh, tooltip = "Prev chapter (p)", onClick = function() stepChapter(-1, 1) end }),
  }
  if not stripMode() then
    table.insert(kids, ui.button({ key = "r-ppg", glyph = "chevron-left", variant = "ghost", controlSize = "sm", enabled = #S.pages > 0, tooltip = "Prev page", onClick = prevPageOrChapter }))
  end
  table.insert(kids, pill(pageBadge, "surface_container_high", "on_surface"))
  if not stripMode() then
    table.insert(kids, ui.button({ key = "r-npg", glyph = "chevron-right", variant = "ghost", controlSize = "sm", enabled = #S.pages > 0, tooltip = "Next page", onClick = nextPageOrChapter }))
  end
  table.insert(kids, ui.button({ key = "r-nch", glyph = "player-skip-forward", variant = "ghost", controlSize = "sm", enabled = hasNextCh, tooltip = "Next chapter (n)", onClick = function() stepChapter(1, 1) end }))
  table.insert(kids, ui.button({ key = "r-auto", glyph = S.autoScroll and "player-pause" or "player-play", variant = S.autoScroll and "primary" or "ghost", controlSize = "sm", tooltip = "Auto-scroll (a)", onClick = function() S.autoScroll = not S.autoScroll S.autoScrollTick = 0 panel.setWantsSecondTicks(S.autoScroll or server.starting) render() end }))
  table.insert(kids, ui.button({ key = "r-dr", glyph = "list", variant = S.showChapters and "secondary" or "ghost", controlSize = "sm", tooltip = "Chapters drawer (g)", onClick = function() S.showChapters = not S.showChapters render() end }))
  table.insert(kids, ui.button({ key = "r-bm", glyph = bmActive and "star-filled" or "star", variant = bmActive and "secondary" or "ghost", controlSize = "sm", tooltip = "Bookmark page (Shift+B)", onClick = togglePageBookmark }))
  table.insert(kids, ui.button({ key = "r-mode", text = modeLabel(), variant = "outline", controlSize = "sm", tooltip = "Cycle RTL/LTR/STRIP (m)", onClick = cycleMode }))
  table.insert(kids, ui.button({ key = "r-opts", glyph = "adjustments-horizontal", variant = S.showReaderOpts and "secondary" or "ghost", controlSize = "sm", tooltip = "Reader options: zoom, fit, spread, auto-scroll, save (o)", onClick = function() S.showReaderOpts = not S.showReaderOpts render() end }))
  table.insert(kids, ui.button({ key = "r-close", glyph = "x", variant = "ghost", controlSize = "sm", tooltip = "Close Koma Reader", onClick = function() S.autoScroll = false panel.close() end }))
  return ui.row({ key = "reader-bar", flexGrow = 0, gap = 5, paddingH = 12, height = BAR_H, align = "center", fill = "surface_container_low" }, kids)
end

local function pageScrubber()
  if stripMode() or #S.pages <= 1 then return nil end
  return ui.row({
    key = "scrubber", flexGrow = 0, gap = 8, paddingH = 16, height = SCRUB_H,
    align = "center", fill = "surface_container_low",
  }, {
    ui.label({ text = "1", fontSize = 10, color = "on_surface_variant" }),
    ui.slider({
      key = "pg-slider", min = 1, max = #S.pages, step = 1, value = S.pageIdx, flexGrow = 1,
      onChange = function(v)
        local target = math.floor(tonumber(v) + 0.5)
        if target ~= S.pageIdx then showPage(target, false) end
      end,
    }),
    ui.label({ text = tostring(#S.pages), fontSize = 10, color = "on_surface_variant" }),
    ui.input({
      key = "pg-jump", placeholder = "Go", width = 48, controlSize = "sm",
      onChange = function(v) S.pageJumpText = v end,
      onSubmit = function(v)
        local n = tonumber(v or S.pageJumpText)
        if n then showPage(clamp(math.floor(n), 1, #S.pages), true) end
      end,
    }),
  })
end

local function readerView()
  local cw = contentW()
  local bodyW = S.showChapters and (cw - 250) or cw
  local frac, content
  if S.pagesLoading then
    frac = 0
    content = ui.column({ flexGrow = 1, width = bodyW, align = "center", justify = "center", gap = 8, fill = backdropFill() }, {
      ui.glyph({ name = "book-2", size = 34, color = "primary/0.6" }),
      ui.label({ text = "Loading chapter pages…", fontSize = 13, color = "on_surface_variant" }),
    })
  elseif S.pagesErr then
    frac = 0
    content = ui.column({ flexGrow = 1, width = bodyW, padding = PAD }, { errorBanner(S.pagesErr, function() openChapter(S.chapter, 1) end) })
  elseif stripMode() then
    frac = S.stripProg
    content = stripBody(bodyW)
  else
    frac = (#S.pages > 0) and (S.pageIdx / #S.pages) or 0
    content = pageBody(bodyW)
  end

  local prog = ui.progress({
    key = "r-prog", flexGrow = 0, progress = clamp(frac, 0, 1), height = 3,
    fill = "primary", track = "surface_container_high", radius = 0,
  })
  local mainArea = S.showChapters and ui.row({ key = "reader-split", flexGrow = 1, minHeight = 0, gap = 0, align = "stretch" }, { chapterDrawer(), content }) or content
  local kids = { prog, readerBar() }
  local scr = pageScrubber()
  if scr then table.insert(kids, scr) end
  if S.showReaderOpts then table.insert(kids, readerOptsPanel()) end
  if S.showHelp then table.insert(kids, helpCard()) end
  table.insert(kids, mainArea)
  return ui.column({ key = "view-reader", flexGrow = 1, gap = 0, align = "stretch", justify = "start" }, kids)
end

-- ───────────────────────── root render ─────────────────────────

render = function()
  if not S.opened then return end
  local root
  if S.view == "reader" then
    root = readerView()
  else
    local mainContent
    if S.view == "detail" then mainContent = detailView()
    elseif S.tab == "discover" then mainContent = discoverView()
    elseif S.tab == "updates" then mainContent = updatesView()
    elseif S.tab == "library" then mainContent = libraryView()
    elseif S.tab == "local" then mainContent = localView()
    elseif S.tab == "history" then mainContent = historyView()
    elseif S.tab == "bookmarks" then mainContent = bookmarksView()
    elseif S.tab == "settings" then mainContent = settingsView()
    else mainContent = homeView() end
    root = ui.row({ key = "root-main", flexGrow = 1, gap = 0, align = "stretch" }, {
      sideRail(),
      ui.column({ key = "main-pane", flexGrow = 1, gap = 0, align = "stretch", justify = "start" }, { mainContent }),
    })
  end
  local ok, err = pcall(panel.render, root)
  if not ok then noctalia.log("[koma] render error: " .. tostring(err)) end
end

-- ───────────────────────── keyboard shortcuts ─────────────────────────

local function zoomChordDir(chord)
  if chord == "ctrl+plus" or chord == "ctrl+shift+plus" or chord == "ctrl+equal" or chord == "ctrl+shift+equal" or chord == "ctrl+KP_Add" then return 1 end
  if chord == "ctrl+minus" or chord == "ctrl+KP_Subtract" then return -1 end
  return 0
end

local function goBack()
  if S.showHelp then S.showHelp = false render() return end
  if S.showReaderOpts then S.showReaderOpts = false render() return end
  if S.showChapters then S.showChapters = false render() return end
  if S.view == "reader" then evictPages(true) S.view = "detail"
  elseif S.view == "detail" then S.manga, S.view = nil, "main"
  else panel.close() return end
  render()
end

function onKey(chord, pressed, repeated)
  if not pressed then return end
  if chord == "question" or chord == "shift+slash" then S.showHelp = not S.showHelp render() return end
  if chord == "Escape" then goBack() return end

  if S.view == "detail" then
    if chord == "b" then goBack() return end
    if chord == "l" and S.manga then addOrToggleLibrary(S.manga) render() return end
    if chord == "m" then cycleMode() return end
    if chord == "1" or chord == "2" or chord == "3" or chord == "4" or chord == "5" then
      if S.manga then setSeriesRating(S.manga, tonumber(chord)) end
      return
    end
    return
  end

  if S.view ~= "reader" then
    if chord == "b" then panel.close() end
    return
  end

  if chord == "b" then goBack() return end
  if chord == "l" and S.manga then addOrToggleLibrary(S.manga) render() return end
  if chord == "shift+b" or chord == "B" then togglePageBookmark() return end
  if chord == "m" then cycleMode() return end
  if chord == "a" then
    S.autoScroll = not S.autoScroll
    S.autoScrollTick = 0
    panel.setWantsSecondTicks(S.autoScroll or server.starting)
    render()
    return
  end
  if chord == "o" then S.showReaderOpts = not S.showReaderOpts render() return end
  if chord == "g" then S.showChapters = not S.showChapters render() return end
  if chord == "f" and not stripMode() then toggleFit() return end
  if chord == "n" then stepChapter(1, 1) return end
  if chord == "p" then stepChapter(-1, true) return end

  local zd = zoomChordDir(chord)
  if zd ~= 0 then zoomStep(zd * ZOOM_STEP) return end
  if chord == "ctrl+0" then resetZoom() return end
  if chord == "ctrl+Left" then panBy(PAN_STEP) return end
  if chord == "ctrl+Right" then panBy(-PAN_STEP) return end

  if S.pagesLoading or #S.pages == 0 then return end
  if chord == "d" then saveCurrentPage() return end

  local n = #S.pages
  if stripMode() then
    local cur = clamp(S.stripView, 1, n)
    local focus
    if chord == "k" or chord == "Up" or chord == "Page_Up" then focus = math.max(1, cur - 1)
    elseif chord == "j" or chord == "Down" or chord == "Page_Down" or chord == "space" then focus = math.min(n, cur + 1)
    elseif chord == "Home" then focus = 1
    elseif chord == "End" then focus = n
    else return end
    if focus < S.stripBase or focus > S.stripBase + STRIP_BATCH - 1 then
      S.stripBase, S.stripShown = focus, math.min(STRIP_STEP, n - focus + 1)
      evictPages(false)
    else
      S.stripShown = math.min(STRIP_BATCH, math.max(S.stripShown, focus - S.stripBase + 1))
    end
    S.stripFocus, S.stripView = focus, focus
    recordProgress(S.manga, S.chapter, focus, n, true)
    render()
    return
  end

  if chord == "Home" then showPage(1, true) return end
  if chord == "End" then showPage(n, true) return end
  local isFwd = (chord == "space") or (chord == "Page_Down") or (rtlMode() and (chord == "j" or chord == "Left") or (chord == "k" or chord == "Right"))
  local isBack = (chord == "Page_Up") or (rtlMode() and (chord == "k" or chord == "Right") or (chord == "j" or chord == "Left"))
  if isFwd then nextPageOrChapter()
  elseif isBack then prevPageOrChapter() end
end

-- ───────────────────────── lifecycle ─────────────────────────

loadAllData()

local lastResumeMs = 0
noctalia.state.watch("koma_quick_resume", function(val)
  local ts = tonumber(val) or 0
  if ts > lastResumeMs and #S.history > 0 then
    lastResumeMs = ts
    quickResume(S.history[1])
  end
end)

function onOpen(context)
  S.opened = true
  noctalia.state.set("koma_panel_open", true)
  noctalia.state.set("koma_unread_count", S.unreadCount or 0)
  refreshOutput()
  pruneCache(false)
  render()
  if #S.hotList == 0 and not S.homeLoading then loadHome() end
end

function onClose()
  S.opened = false
  S.autoScroll = false
  panel.setWantsSecondTicks(server.starting)
  noctalia.state.set("koma_panel_open", false)
  evictPages(true)
end
