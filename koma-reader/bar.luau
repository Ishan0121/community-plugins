-- Koma Manga Reader bar widget for Noctalia.
-- Left-click: toggle Koma panel. Right-click: quick-resume last read chapter/page.
-- Shows live unread chapter count badge when updates are detected.

local PANEL_ID     = "ishan0121/koma-reader:reader"
local STATE_OPEN   = "koma_panel_open"
local STATE_UNREAD = "koma_unread_count"
local STATE_RESUME = "koma_quick_resume"

local isOpen = false
local lastSummary = ""
local unreadCount = 0

local function readLastHistory()
  local raw = noctalia.readFile(noctalia.pluginDataDir() .. "/history.json")
  if not raw then return "" end
  local ok, data = pcall(noctalia.json.decode, raw)
  if not ok or type(data) ~= "table" or not data[1] then return "" end
  local h = data[1]
  local title = tostring(h.title or "")
  if title == "" then return "" end
  local ch = (h.lastNum and h.lastNum ~= "") and ("Ch. " .. tostring(h.lastNum)) or ""
  local pg = (h.totalPages and tonumber(h.totalPages) and tonumber(h.totalPages) > 0)
    and ("p." .. tostring(h.lastPage or 1) .. "/" .. tostring(h.totalPages)) or ""
  local meta = ch
  if pg ~= "" then meta = (meta ~= "") and (meta .. " " .. pg) or pg end
  return (meta ~= "") and (title .. " · " .. meta) or title
end

local function readUnreadFile()
  local raw = noctalia.readFile(noctalia.pluginDataDir() .. "/updates.json")
  if not raw then return 0 end
  local ok, data = pcall(noctalia.json.decode, raw)
  if not ok or type(data) ~= "table" then return 0 end
  return tonumber(data.unreadCount) or 0
end

local function render()
  local glyph = noctalia.getConfig("glyph")
  if not glyph or glyph == "" then glyph = "book-2" end
  barWidget.setGlyph(glyph)

  if isOpen then
    barWidget.setGlyphColor("primary")
    barWidget.setColor("primary")
  elseif unreadCount > 0 then
    barWidget.setGlyphColor("tertiary")
    barWidget.setColor("tertiary")
  else
    barWidget.setGlyphColor("on_surface")
    barWidget.setColor("on_surface")
  end

  local showLabel = noctalia.getConfig("show_label")
  local labelText = noctalia.getConfig("text") or "Koma"
  if unreadCount > 0 then
    barWidget.setText((showLabel == true) and (labelText .. " (" .. unreadCount .. ")") or tostring(unreadCount))
  else
    barWidget.setText((showLabel == true) and labelText or "")
  end

  local baseTip = noctalia.getConfig("tooltip")
  if not baseTip or baseTip == "" then baseTip = "Koma Manga Reader" end
  local tip = baseTip
  if unreadCount > 0 then
    tip = tip .. " · " .. unreadCount .. " new update" .. (unreadCount == 1 and "" or "s")
  end
  if lastSummary ~= "" then
    tip = tip .. "\nContinue: " .. lastSummary
  end
  tip = tip .. "\nLeft-click: Open · Right-click: Quick Resume"
  barWidget.setTooltip(tip)
end

noctalia.state.watch(STATE_OPEN, function(value)
  isOpen = value == true
  lastSummary = readLastHistory()
  unreadCount = readUnreadFile()
  render()
end)

noctalia.state.watch(STATE_UNREAD, function(value)
  unreadCount = tonumber(value) or 0
  render()
end)

function update()
  lastSummary = readLastHistory()
  unreadCount = readUnreadFile()
  render()
end

function onClick()
  noctalia.togglePanel(PANEL_ID)
end

function onRightClick()
  noctalia.state.set(STATE_RESUME, noctalia.nowMs())
  if not isOpen then
    noctalia.togglePanel(PANEL_ID)
  end
end

lastSummary = readLastHistory()
unreadCount = readUnreadFile()
render()
