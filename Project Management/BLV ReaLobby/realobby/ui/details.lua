-- The right column: pinned song heading at the top, pinned Open / Open safely /
-- Open folder actions at the bottom, and one generous vertical scroll region in
-- between holding the 3x2 metric tiles, missing-item warnings, and collapsible
-- Latest bounces, Backups, Versions and Notes sections.
--
-- Bounces and backups are listed only for the selected song, once it has
-- rested for M.SETTLE seconds (and again when its newest version changes).
-- Nothing here waits for a folder listing: the lists and checks run as stepped
-- coroutines so a slow or sleeping drive never holds up a frame.
local theme = require("realobby.ui.theme")
local draw = require("realobby.ui.draw")
local search = require("realobby.search")
local format = require("realobby.ui.format")
local bounces = require("realobby.bounces")
local backups = require("realobby.backups")
local cleanup = require("realobby.cleanup")

local M = {}

M.SECTIONS = { "Bounces", "Backups", "Versions", "Notes" }
M.MAX_BOUNCES = 5
M.FX_OFFLINE_NOTE = "Needs REAPER 7.74 or newer."
M.CLOUD_NOTE = "Not downloaded: open it in REAPER to download it."

local GAP = 10
local SECTION_H = 24
local menu_rows = {}   -- list id -> { song, path } of the row whose right-click menu is open
M.SETTLE = 0.15        -- seconds a selection rests before its lists load
M.CLEANUP_BUDGET = 0.006   -- seconds of the unused-audio check per frame
M.LISTS_BUDGET = 0.004     -- seconds of sorting the lists per frame
M.READ_BLOCK = 1 << 20     -- bytes of a project file read per step of a check
M.WAIT = {}                -- what a coroutine yields while a folder listing is on its way
local loaded = {}          -- { key, id, since, ready, bounces, backups } for the selected song

function M.ensure_open(state, saved)
  if type(state.details_open) ~= "table" then
    local open = { Bounces = true, Backups = true, Versions = true, Notes = true }
    if type(saved) == "table" then
      for _, k in ipairs(M.SECTIONS) do
        if saved[k] == false then open[k] = false end
      end
    end
    state.details_open = open
  else
    for _, k in ipairs(M.SECTIONS) do
      state.details_open[k] = state.details_open[k] ~= false
    end
  end
  return state.details_open
end

function M.toggle_section(state, name)
  local open = M.ensure_open(state, state.data and state.data.details_open)
  open[name] = not open[name]
  state.data_changed = true
  return open[name]
end

local function patient_list(P, dir)
  if not coroutine.isyieldable() then return P.list_dir(dir) or {} end
  local job = P.list_dir_start and P.list_dir_start(dir)
  if not job then
    local entries = P.list_dir(dir) or {}
    coroutine.yield(M.WAIT)
    return entries
  end
  while true do
    local entries = job.poll()
    if entries then return entries end
    coroutine.yield(M.WAIT)
  end
end

function M.step(co, clock, budget)
  local started = clock()
  while true do
    local r = table.pack(coroutine.resume(co))
    if not r[1] then return true, false, r[2] end
    if coroutine.status(co) == "dead" then return true, true, table.unpack(r, 2, r.n) end
    if r[2] == M.WAIT or clock() - started >= budget then return false end
  end
end

function M.lists(state, song, now)
  local id = song.key .. "\0" .. tostring(song.newest) .. "\0" .. tostring(song.mtime)
  if loaded.id ~= id then
    if loaded.key ~= song.key then state.notice = nil end
    loaded = { key = song.key, id = id, since = now, ready = false, bounces = {}, backups = {},
      checked = loaded.key == song.key and loaded.checked }
  end
  if loaded.ready or now - loaded.since < M.SETTLE then return loaded end
  local mine = loaded
  if not mine.lists_co then
    mine.lists_co = coroutine.create(function()
      local P = M.view_P(state)
      if not mine.checked and state.library then state.library:check_media(song.key, P and P.list_dir) end
      mine.checked = true
      if not P then return {}, {} end
      local extra = state.data and state.data.bounce_folders or nil
      return bounces.list(song.info or {}, song.newest, P, extra), backups.list(song.newest, P, state.backup_dir)
    end)
  end
  local done, ok, b, k = M.step(mine.lists_co, state.clock or os.clock, M.LISTS_BUDGET)
  if done then
    mine.lists_co = nil
    mine.checked = true
    if ok then mine.bounces, mine.backups = b or {}, k or {} end
    mine.ready = true
  end
  return loaded
end

function M.cleanup_ctx(state, yield)
  local function read(path)
    local f = io.open(path, "rb")
    if not f then return nil end
    if not yield then
      local text = f:read("a")
      f:close()
      return text
    end
    local parts = {}
    while true do
      local block = f:read(M.READ_BLOCK)
      if not block then break end
      parts[#parts + 1] = block
      yield()
    end
    f:close()
    return table.concat(parts)
  end
  return { P = M.fresh_P(state), read = read, backup_dir = state.backup_dir,
    bounce_folders = state.data and state.data.bounce_folders or nil,
    refs = state.library and state.library.media_refs and state.library:media_refs() or nil, yield = yield }
end

function M.library_partial(state)
  local L = state.library
  return state.scanning == true or (L ~= nil and L.first_walk ~= nil and L:first_walk())
end

local function cleanup_step(state, song, clock)
  if not loaded.ready or loaded.cleanup or not state.P or M.library_partial(state) then return end
  if not loaded.cleanup_co then
    loaded.cleanup_co = coroutine.create(function()
      local ctx = M.cleanup_ctx(state, coroutine.yield)
      ctx.P = M.view_P(state) or ctx.P
      return cleanup.scan(song, ctx)
    end)
  end
  local done, ok, res, err = M.step(loaded.cleanup_co, clock, M.CLEANUP_BUDGET)
  if not done then return end
  loaded.cleanup_co = nil
  if not ok then
    loaded.cleanup = { error = tostring(res) }
  else
    loaded.cleanup = res and { result = res } or { error = err }
  end
end

M.MAX_BACKUPS = 8
local BACKUP_KIND = { bak = "Previous save", timestamped = "Timestamped" }

function M.backup_rows(list)
  local out = {}
  for i = 1, math.min(M.MAX_BACKUPS, #list) do
    local b = list[i]
    out[i] = { path = b.path, mtime = b.mtime,
      kind = b.realobby and "Before a ReaLobby edit" or BACKUP_KIND[b.kind] or b.kind }
  end
  return out
end

function M.version_rows(song)
  local out = {}
  for i = 2, #(song.versions or {}) do
    local v = song.versions[i]
    out[#out + 1] = { path = v.path, mtime = v.mtime,
      label = v.number and ("Version " .. v.number) or "Original" }
  end
  return out
end

function M.reset()
  loaded = {}
  M.forget_listings()
end

M.LISTING_TTL = 10
local listings = {}
function M.forget_listings() listings = {} end

function M.view_P(state)
  local P = state.P
  if not P then return nil end
  local clock = state.clock or os.clock
  local V = setmetatable({}, { __index = P })
  function V.list_dir(dir)
    local hit = listings[dir]
    if hit and clock() - hit.t < M.LISTING_TTL then return hit.entries end
    local entries = patient_list(P, dir)
    if not entries.failed then listings[dir] = { t = clock(), entries = entries } end
    return entries
  end
  return V
end

function M.fresh_P(state)
  local P = state.P
  if not P then return nil end
  local F = setmetatable({}, { __index = P })
  function F.list_dir(dir) return patient_list(P, dir) end
  return F
end

-- Buttons ---------------------------------------------------------------------

local function button(ctx, label, primary, explicit_w, explicit_h)
  local ImGui, c = theme.ImGui, theme.colors
  theme.push_font(ctx, "ui_bold", theme.sizes.button)
  local n = 0
  if primary then
    ImGui.PushStyleColor(ctx, ImGui.Col_Button, c.teal)
    ImGui.PushStyleColor(ctx, ImGui.Col_ButtonHovered, 0x6BE0D0FF)
    ImGui.PushStyleColor(ctx, ImGui.Col_ButtonActive, 0x45BFAEFF)
    ImGui.PushStyleColor(ctx, ImGui.Col_Text, c.button_text)
    n = 4
  else
    ImGui.PushStyleColor(ctx, ImGui.Col_Button, c.tile)
    ImGui.PushStyleColor(ctx, ImGui.Col_ButtonHovered, c.tile_hover or c.row_hover)
    ImGui.PushStyleColor(ctx, ImGui.Col_Border, c.control_border)
    ImGui.PushStyleColor(ctx, ImGui.Col_Text, c.button2_text)
    n = 4
  end
  ImGui.PushStyleVar(ctx, ImGui.StyleVar_FramePadding, explicit_w and 6 or 12, primary and 7 or 6)
  ImGui.PushStyleVar(ctx, ImGui.StyleVar_FrameRounding, 9)
  ImGui.PushStyleVar(ctx, ImGui.StyleVar_FrameBorderSize, primary and 0 or 1)
  local clicked
  if explicit_w then
    clicked = ImGui.Button(ctx, label, explicit_w, explicit_h or 0)
  else
    clicked = ImGui.Button(ctx, label)
  end
  if ImGui.IsItemHovered(ctx) then ImGui.SetMouseCursor(ctx, ImGui.MouseCursor_Hand) end
  ImGui.PopStyleVar(ctx, 3)
  ImGui.PopStyleColor(ctx, n)
  theme.pop_font(ctx)
  return clicked
end

M.button = function(ctx, label, primary) return button(ctx, label, primary) end

local function button_h(ctx)
  local _, h = draw.measure(ctx, "ui_bold", theme.sizes.button, "Open")
  return h + 14
end

-- Pieces ----------------------------------------------------------------------

local function note_row_h(ctx)
  local _, h = draw.measure(ctx, "ui", theme.sizes.small, "A")
  return h + 12
end

local function note_row(ctx, dl, x, y, w, s, color)
  local size = theme.sizes.small
  local rh = note_row_h(ctx)
  theme.ImGui.DrawList_AddRectFilled(dl, x, y, x + w, y + rh, theme.colors.bounce_bg, 7)
  draw.text_fit(ctx, dl, "ui", size, x + 9, y + 6, color or theme.colors.meta, s, w - 18)
  return rh
end

local function heading(ctx, dl, x, y, w, title, sub)
  local ImGui, c = theme.ImGui, theme.colors
  local _, th = draw.measure(ctx, "ui_bold", theme.sizes.title, "A")
  local fit_t = draw.fit(ctx, "ui_bold", theme.sizes.title, title, w)
  draw.text(dl, "ui_bold", theme.sizes.title, x, y, c.ink, fit_t)
  local _, sh = draw.measure(ctx, "ui", theme.sizes.meta, "A")
  local fit_s = draw.fit(ctx, "ui", theme.sizes.meta, sub, w)
  draw.text(dl, "ui", theme.sizes.meta, x, y + th + 3, c.meta, fit_s)
  local total = th + 3 + sh
  if (fit_t ~= title or fit_s ~= sub) and ImGui.IsMouseHoveringRect(ctx, x, y, x + w, y + total) then
    ImGui.SetTooltip(ctx, title .. "\n" .. sub)
  end
  return total
end

local function tile_h(ctx)
  local _, vh = draw.measure(ctx, "ui_bold", theme.sizes.tile_value, "A")
  local _, lh = draw.measure(ctx, "ui", theme.sizes.tile_label, "A")
  return 7 + vh + 2 + lh + 7
end

local function tile(ctx, dl, x, y, w, value, label, hovered)
  local ImGui, c = theme.ImGui, theme.colors
  local _, vh = draw.measure(ctx, "ui_bold", theme.sizes.tile_value, "A")
  local h = tile_h(ctx)
  ImGui.DrawList_AddRectFilled(dl, x, y, x + w, y + h, hovered and (c.tile_hover or c.row_hover) or c.tile, 9)
  ImGui.DrawList_AddRect(dl, x + 0.5, y + 0.5, x + w - 0.5, y + h - 0.5, c.line, 9, 0, 1)
  draw.text_fit(ctx, dl, "ui_bold", theme.sizes.tile_value, x + 10, y + 7, c.ink, value, w - 20)
  draw.text_fit(ctx, dl, "ui", theme.sizes.tile_label, x + 10, y + 7 + vh + 2, c.mono, label, w - 20)
  return h
end

local function warning_h(ctx)
  local _, th = draw.measure(ctx, "ui", theme.sizes.small, "A")
  return th + 14
end

local function warning(ctx, dl, x, y, w, s, names, id)
  local ImGui, c = theme.ImGui, theme.colors
  local size = theme.sizes.small
  local h = warning_h(ctx)
  ImGui.SetCursorScreenPos(ctx, x, y)
  ImGui.InvisibleButton(ctx, id, w, h)
  ImGui.DrawList_AddRectFilled(dl, x, y, x + w, y + h, c.warn_bg, 9)
  ImGui.DrawList_AddRect(dl, x + 0.5, y + 0.5, x + w - 0.5, y + h - 0.5, c.warn_border, 9, 0, 1)
  draw.text_fit(ctx, dl, "ui", size, x + 10, y + 7, c.warn, s, w - 20)
  if ImGui.IsItemHovered(ctx) and #names > 0 then
    ImGui.SetTooltip(ctx, table.concat(names, "\n"))
  end
  return h
end

local function draw_chevron(dl, cx, cy, expanded, color)
  local ImGui = theme.ImGui
  if expanded then
    ImGui.DrawList_AddLine(dl, cx - 3.5, cy - 1.5, cx, cy + 2, color, 1.5)
    ImGui.DrawList_AddLine(dl, cx, cy + 2, cx + 3.5, cy - 1.5, color, 1.5)
  else
    ImGui.DrawList_AddLine(dl, cx - 1.5, cy - 3.5, cx + 2, cy, color, 1.5)
    ImGui.DrawList_AddLine(dl, cx + 2, cy, cx - 1.5, cy + 3.5, color, 1.5)
  end
end

local function section_header(ctx, dl, state, key, label, count_str, expanded, x, y, w)
  local ImGui, c = theme.ImGui, theme.colors
  ImGui.SetCursorScreenPos(ctx, x, y)
  if ImGui.InvisibleButton(ctx, "##dsec_" .. key, w, SECTION_H) then
    M.toggle_section(state, key)
  end
  local hovered = ImGui.IsItemHovered(ctx)
  if hovered then
    ImGui.SetMouseCursor(ctx, ImGui.MouseCursor_Hand)
    ImGui.DrawList_AddRectFilled(dl, x, y, x + w, y + SECTION_H, c.section_hover or c.row_hover, 6)
  end
  local fg = hovered and c.ink or (expanded and (c.section_open or c.ink) or c.group)
  local cy = y + SECTION_H / 2
  draw_chevron(dl, x + 6, cy, expanded, fg)

  local up = label:upper()
  local lw, lh = draw.measure(ctx, "ui_bold", theme.sizes.group, up)
  local lx = x + 16
  draw.text(dl, "ui_bold", theme.sizes.group, lx, cy - lh / 2, fg, up)

  local right_limit = x + w - 4
  if count_str and count_str ~= "" then
    local cw, ch = draw.measure(ctx, "mono", theme.sizes.bounce_date, count_str)
    local count_col = count_str == "0" and (c.count_zero or c.count) or c.count
    draw.text(dl, "mono", theme.sizes.bounce_date, x + w - 6 - cw, cy - ch / 2, count_col, count_str)
    right_limit = x + w - 12 - cw
  end
  if expanded and right_limit > lx + lw + 12 then
    local ly = math.floor(cy) + 0.5
    ImGui.DrawList_AddLine(dl, lx + lw + 8, ly, right_limit, ly, c.line, 1)
  end
  return SECTION_H
end

local function item_row_h(ctx)
  local _, lh = draw.measure(ctx, "ui", theme.sizes.small, "A")
  return lh + 12
end

local function bounce_rows(ctx, dl, state, x, y, w, list)
  local ImGui, c = theme.ImGui, theme.colors
  local rh = item_row_h(ctx)
  local n = math.min(M.MAX_BOUNCES, #list)
  for i = 1, n do
    local b = list[i]
    local ry = y + (i - 1) * (rh + 3)
    ImGui.SetCursorScreenPos(ctx, x, ry)
    local clicked = ImGui.InvisibleButton(ctx, "##bounce" .. i, w, rh)
    local hovered = ImGui.IsItemHovered(ctx)
    if hovered then ImGui.SetMouseCursor(ctx, ImGui.MouseCursor_Hand) end
    ImGui.DrawList_AddRectFilled(dl, x, ry, x + w, ry + rh, hovered and c.row_hover or c.bounce_bg, 7)
    ImGui.DrawList_AddRect(dl, x + 0.5, ry + 0.5, x + w - 0.5, ry + rh - 0.5, c.row_line, 7, 0, 1)
    local right = b.cloud_only and "not downloaded" or format.date(b.mtime)
    local rf = b.cloud_only and "ui" or "mono"
    local rs = b.cloud_only and theme.sizes.small or theme.sizes.bounce_date
    local rw, rhh = draw.measure(ctx, rf, rs, right)
    draw.text(dl, rf, rs, x + w - 9 - rw, ry + (rh - rhh) / 2, b.cloud_only and c.faint or c.mono, right)
    local lcol = b.cloud_only and c.faint or (hovered and c.ink or c.cell)
    draw.text_fit(ctx, dl, "ui", theme.sizes.small, x + 9, ry + 6, lcol, format.bounce_label(b), w - 26 - rw)
    if hovered then
      ImGui.SetTooltip(ctx, b.name .. "\nClick to show it in " .. (state.file_manager or "the file manager") .. ".")
    end
    if clicked and state.P then state.P.reveal(b.path) end
  end
  if n == 0 then
    return note_row(ctx, dl, x, y, w, "No bounces found", c.faint)
  end
  return n * (rh + 3) - 3
end

local function open_rows(ctx, dl, state, song, x, y, w, list, id, empty)
  local ImGui, c = theme.ImGui, theme.colors
  local rh = item_row_h(ctx)
  for i, r in ipairs(list) do
    local ry = y + (i - 1) * (rh + 3)
    ImGui.SetCursorScreenPos(ctx, x, ry)
    local clicked = ImGui.InvisibleButton(ctx, id .. i, w, rh)
    local hovered = ImGui.IsItemHovered(ctx)
    ImGui.DrawList_AddRectFilled(dl, x, ry, x + w, ry + rh, hovered and c.row_hover or c.bounce_bg, 7)
    ImGui.DrawList_AddRect(dl, x + 0.5, ry + 0.5, x + w - 0.5, ry + rh - 0.5, c.row_line, 7, 0, 1)
    local right = format.date(r.mtime)
    local rw, rhh = draw.measure(ctx, "mono", theme.sizes.bounce_date, right)
    draw.text(dl, "mono", theme.sizes.bounce_date, x + w - 9 - rw, ry + (rh - rhh) / 2, c.mono, right)
    draw.text_fit(ctx, dl, "ui", theme.sizes.small, x + 9, ry + 6, hovered and c.ink or c.cell, r.kind or r.label, w - 26 - rw)
    if hovered then
      ImGui.SetMouseCursor(ctx, ImGui.MouseCursor_Hand)
      ImGui.SetTooltip(ctx, format.file_name(r.path)
        .. "\nClick to open it. Shift-click opens it with FX offline. Right-click to open it in a new tab.")
    end
    if clicked and state.open then
      state.open(song, { fx_offline = ImGui.IsKeyDown(ctx, ImGui.Mod_Shift) }, r.path)
    end
    if ImGui.IsItemClicked(ctx, ImGui.MouseButton_Right) then
      menu_rows[id] = { song = song, path = r.path }
      ImGui.OpenPopup(ctx, id .. "menu")
    end
  end
  ImGui.PushStyleVar(ctx, ImGui.StyleVar_WindowPadding, 8, 8)
  ImGui.PushStyleVar(ctx, ImGui.StyleVar_ItemSpacing, 8, 6)
  local menu_open = ImGui.BeginPopup(ctx, id .. "menu")
  ImGui.PopStyleVar(ctx, 2)
  if menu_open then
    local m = menu_rows[id]
    if m and ImGui.MenuItem(ctx, "Open in new tab") and state.open then
      state.open(m.song, { fx_offline = false, new_tab = true }, m.path)
    end
    ImGui.EndPopup(ctx)
  end
  if #list == 0 then return note_row(ctx, dl, x, y, w, empty, c.faint) end
  return #list * (rh + 3) - 3
end

local function list_section_h(ctx, count)
  if count == 0 then return note_row_h(ctx) end
  local rh = item_row_h(ctx)
  return count * (rh + 3) - 3
end

-- Bottom of the column: divider, optional notice/note, and the action buttons
-- sized cleanly to fit within w. Returns the top y of the bottom block.
local function actions(ctx, dl, state, song, x, bottom, w, template_kind)
  local ImGui, c = theme.ImGui, theme.colors
  local bh = button_h(ctx)
  local by = bottom - bh
  local supported = state.fx_offline_supported ~= false
  ImGui.SetCursorScreenPos(ctx, x, by)
  if template_kind then
    if template_kind == "project" then
      local tw = math.min(w, (draw.measure(ctx, "ui_bold", theme.sizes.button, "New from this template")) + 26)
      if button(ctx, "New from this template", true, tw, bh) and state.use_template then
        state.use_template(song, template_kind)
      end
    end
  else
    local gap = 6
    local w1 = draw.measure(ctx, "ui_bold", theme.sizes.button, "Open") + 22
    local w2 = draw.measure(ctx, "ui_bold", theme.sizes.button, "Open safely") + 20
    local w3 = draw.measure(ctx, "ui_bold", theme.sizes.button, "Open folder") + 20
    local total = w1 + gap + w2 + gap + w3
    if total > w then
      local scale = (w - 2 * gap) / (w1 + w2 + w3)
      w1 = math.floor(w1 * scale)
      w2 = math.floor(w2 * scale)
      w3 = math.max(40, w - 2 * gap - w1 - w2)
    end
    if button(ctx, "Open", true, w1, bh) and state.open then state.open(song, nil) end
    ImGui.SameLine(ctx, 0, gap)
    if not supported then ImGui.BeginDisabled(ctx) end
    if button(ctx, "Open safely", false, w2, bh) and state.open then state.open(song, { fx_offline = true }) end
    if not supported then ImGui.EndDisabled(ctx) end
    ImGui.SameLine(ctx, 0, gap)
    if button(ctx, "Open folder", false, w3, bh) and state.P and song.newest then state.P.open_folder(song.newest) end
  end
  local top = by
  local nh = note_row_h(ctx)
  if not template_kind and not supported then
    top = top - nh - 6
    note_row(ctx, dl, x, top, w, M.FX_OFFLINE_NOTE, c.faint)
  end
  if state.notice then
    top = top - nh - 6
    note_row(ctx, dl, x, top, w, state.notice, c.warn)
  end
  local div_y = top - 7.5
  ImGui.DrawList_AddLine(dl, x, div_y, x + w, div_y, c.line, 1)
  return top - 14
end

M.WAIT_NOTE = "Waiting until ReaLobby has read every folder, so audio other songs use is known."
M.TIME_TIP = "Time worked on this song in REAPER: it counts while the song is the open tab,\n"
  .. "and pauses after 5 minutes without mouse movement, edits or playback."

function M.unused_tile(ctx, dl, state, song, x, y, w)
  local ImGui = theme.ImGui
  local cu = loaded.cleanup
  local value, label, tip = "…", "unused audio", "Checking the song's media folders…"
  if M.library_partial(state) then tip = M.WAIT_NOTE end
  local can = false
  if cu and cu.result then
    local n = #cu.result.files
    if n == 0 then
      value, tip = "None", "No unused audio in the song's media folders."
    else
      value = format.size(cu.result.total)
      label = "unused · " .. format.count(n, "file")
      tip = "Audio in the song's media folders that no project or backup uses.\nClick to review it and move it to the Trash."
      can = true
    end
  elseif cu then
    value, tip = "—", cu.error or "Could not check."
  end
  ImGui.SetCursorScreenPos(ctx, x, y)
  local clicked = ImGui.InvisibleButton(ctx, "##unused", w, tile_h(ctx))
  local hov = ImGui.IsItemHovered(ctx)
  local h = tile(ctx, dl, x, y, w, value, label, can and hov)
  if hov then
    if can then ImGui.SetMouseCursor(ctx, ImGui.MouseCursor_Hand) end
    ImGui.SetTooltip(ctx, tip)
  end
  if clicked and can and state.cleanup then state.cleanup(song) end
  return h
end

-- Exact vertical height of the scrollable song body for width cw.
local function measure_song_body(ctx, song, L, open, cw)
  local info = song.info or {}
  local y = 2
  if search.no_artist(song) then y = y + button_h(ctx) + GAP end
  if song.archived then y = y + note_row_h(ctx) + GAP end
  if song.cloud_only then y = y + note_row_h(ctx) + GAP end

  local th = tile_h(ctx)
  y = y + 3 * th + 2 * 6 + GAP

  local fx, media = song.missing_fx or {}, song.missing_media or {}
  if #fx > 0 then y = y + warning_h(ctx) + 6 end
  if #media > 0 then y = y + warning_h(ctx) + 6 end
  if #fx > 0 or #media > 0 then y = y + GAP - 6 end

  -- Latest bounces
  y = y + SECTION_H
  if open.Bounces ~= false then
    y = y + 5 + (L.ready and list_section_h(ctx, math.min(M.MAX_BOUNCES, #L.bounces)) or note_row_h(ctx)) + GAP
  else
    y = y + 6
  end

  -- Backups
  local bk_count = L.ready and math.min(M.MAX_BACKUPS, #L.backups) or 0
  y = y + SECTION_H
  if open.Backups ~= false then
    y = y + 5 + (L.ready and list_section_h(ctx, bk_count) or note_row_h(ctx)) + GAP
  else
    y = y + 6
  end

  -- Older versions
  local older = M.version_rows(song)
  y = y + SECTION_H
  if open.Versions ~= false then
    y = y + 5 + list_section_h(ctx, #older) + GAP
  else
    y = y + 6
  end

  -- Notes (when present)
  local notes = info.notes or ""
  if notes:find("%S") then
    y = y + SECTION_H
    if open.Notes ~= false then
      local size = theme.sizes.small
      local _, lh = draw.measure(ctx, "ui", size, "A")
      local lines = draw.wrap(ctx, "ui", size, notes, math.max(40, cw - 20), 400)
      y = y + 5 + (#lines * (lh + 4) - 4 + 16) + 4
    else
      y = y + 4
    end
  end
  return y + 2
end

-- Panels ----------------------------------------------------------------------

local function template_panel(ctx, dl, state, row, x, y0, w, h)
  local kind = state.view and state.view.value or "project"
  local hh = heading(ctx, dl, x, y0, w, row.name, format.file_name(row.path))
  local div_y = y0 + hh + 7.5
  theme.ImGui.DrawList_AddLine(dl, x, div_y, x + w, div_y, theme.colors.line, 1)
  note_row(ctx, dl, x, math.floor(div_y + 8), w, row.path)
  actions(ctx, dl, state, row, x, y0 + h, w, kind)
end

local function song_panel(ctx, dl, state, song, x, y0, w, h)
  local ImGui, c = theme.ImGui, theme.colors
  local info = song.info or {}
  local L = M.lists(state, song, (state.clock or os.clock)())
  local open = M.ensure_open(state, state.data and state.data.details_open)

  local sub = format.file_name(song.newest) .. " · " .. format.size(song.size)
  if (song.display_author or "") ~= "" then sub = song.display_author .. " · " .. sub end
  local hh = heading(ctx, dl, x, y0, w, song.display_title or "", sub)
  local top_div_y = y0 + hh + 7.5
  ImGui.DrawList_AddLine(dl, x, top_div_y, x + w, top_div_y, c.line, 1)

  cleanup_step(state, song, state.clock or os.clock)
  local body_bottom = actions(ctx, dl, state, song, x, y0 + h, w)
  local body_y = math.floor(top_div_y + 7.5)
  local body_h = body_bottom - body_y
  if body_h < 24 then return end

  local sb_var = rawget(ImGui, "StyleVar_ScrollbarSize")
  local get_var = rawget(ImGui, "GetStyleVar")
  local sb_w = (sb_var and get_var) and ImGui.GetStyleVar(ctx, sb_var) or 10
  local content_h = measure_song_body(ctx, song, L, open, w)
  local scrolls = content_h > body_h
  if scrolls then content_h = measure_song_body(ctx, song, L, open, math.max(60, w - sb_w - 3)) end

  ImGui.SetCursorScreenPos(ctx, x, body_y)
  ImGui.SetNextWindowContentSize(ctx, 0, content_h)
  if ImGui.BeginChild(ctx, "##details_body", w, body_h, ImGui.ChildFlags_None, ImGui.WindowFlags_NoBackground) then
    local cdl = ImGui.GetWindowDrawList(ctx)
    local cx, cy0 = ImGui.GetCursorScreenPos(ctx)
    local avail_cw = select(1, ImGui.GetContentRegionAvail(ctx))
    local cw = scrolls and math.max(60, avail_cw - 3) or avail_cw
    local cy = cy0 + 2

    if search.no_artist(song) then
      ImGui.SetCursorScreenPos(ctx, cx, cy)
      if button(ctx, "Add artist…", false) then state.add_artist(song) end
      cy = cy + button_h(ctx) + GAP
    end
    if song.archived then cy = cy + note_row(ctx, cdl, cx, cy, cw, "Archived", c.warn) + GAP end
    if song.cloud_only then cy = cy + note_row(ctx, cdl, cx, cy, cw, M.CLOUD_NOTE, c.faint) + GAP end

    local tw = (cw - 6) / 2
    local bpm_label = info.timesig and ("BPM · " .. info.timesig) or "BPM"
    local th = tile(ctx, cdl, cx, cy, tw, format.bpm(info.tempo), bpm_label)
    tile(ctx, cdl, cx + tw + 6, cy, tw, format.length(info.length), "length")
    cy = cy + th + 6
    tile(ctx, cdl, cx, cy, tw, tostring(info.track_count or 0), "tracks")
    tile(ctx, cdl, cx + tw + 6, cy, tw, tostring(#(info.fx or {})), "plug-ins")
    cy = cy + th + 6
    local wt = tile(ctx, cdl, cx, cy, tw, format.worked(song.time_worked), "time worked")
    if ImGui.IsMouseHoveringRect(ctx, cx, cy, cx + tw, cy + wt) then
      ImGui.SetTooltip(ctx, M.TIME_TIP)
    end
    M.unused_tile(ctx, cdl, state, song, cx + tw + 6, cy, tw)
    cy = cy + th + GAP

    local fx, media = song.missing_fx or {}, song.missing_media or {}
    if #fx > 0 then
      cy = cy + warning(ctx, cdl, cx, cy, cw, format.count(#fx, "plug-in") .. " not installed", fx, "##warn_fx") + 6
    end
    if #media > 0 then
      local names = {}
      for i, p in ipairs(media) do names[i] = format.file_name(p) end
      cy = cy + warning(ctx, cdl, cx, cy, cw, format.count(#media, "media file") .. " missing", names, "##warn_media") + 6
    end
    if #fx > 0 or #media > 0 then cy = cy + GAP - 6 end

    -- Latest bounces
    local b_cnt = L.ready and tostring(math.min(M.MAX_BOUNCES, #L.bounces)) or "…"
    cy = cy + section_header(ctx, cdl, state, "Bounces", "Latest bounces", b_cnt, open.Bounces ~= false, cx, cy, cw)
    if open.Bounces ~= false then
      cy = cy + 5
      if L.ready then
        cy = cy + bounce_rows(ctx, cdl, state, cx, cy, cw, L.bounces) + GAP
      else
        cy = cy + note_row(ctx, cdl, cx, cy, cw, "Loading…", c.faint) + GAP
      end
    else
      cy = cy + 6
    end

    -- Backups
    local bk_rows = L.ready and M.backup_rows(L.backups) or {}
    local bk_cnt = L.ready and tostring(#L.backups) or "…"
    cy = cy + section_header(ctx, cdl, state, "Backups", "Backups", bk_cnt, open.Backups ~= false, cx, cy, cw)
    if open.Backups ~= false then
      cy = cy + 5
      if L.ready then
        cy = cy + open_rows(ctx, cdl, state, song, cx, cy, cw, bk_rows, "##backup", "No backups found") + GAP
      else
        cy = cy + note_row(ctx, cdl, cx, cy, cw, "Loading…", c.faint) + GAP
      end
    else
      cy = cy + 6
    end

    -- Versions
    local older = M.version_rows(song)
    local ver_total = #(song.versions or {})
    cy = cy + section_header(ctx, cdl, state, "Versions", "Versions", tostring(ver_total), open.Versions ~= false, cx, cy, cw)
    if open.Versions ~= false then
      cy = cy + 5
      cy = cy + open_rows(ctx, cdl, state, song, cx, cy, cw, older, "##version", "No older versions") + GAP
    else
      cy = cy + 6
    end

    -- Notes
    local notes = info.notes or ""
    if notes:find("%S") then
      cy = cy + section_header(ctx, cdl, state, "Notes", "Notes", nil, open.Notes ~= false, cx, cy, cw)
      if open.Notes ~= false then
        cy = cy + 5
        local size = theme.sizes.small
        local _, lh = draw.measure(ctx, "ui", size, "A")
        local lines = draw.wrap(ctx, "ui", size, notes, math.max(40, cw - 20), 400)
        local nh = #lines * (lh + 4) - 4 + 16
        draw.tile(cdl, cx, cy, cw, nh, 9)
        for i, line in ipairs(lines) do
          draw.text(cdl, "ui", size, cx + 10, cy + 8 + (i - 1) * (lh + 4), c.cell, line)
        end
        cy = cy + nh + 4
      end
    end

    ImGui.SetCursorScreenPos(ctx, cx, cy0)
    ImGui.Dummy(ctx, cw, math.max(1, content_h))
    ImGui.EndChild(ctx)
  end
end

function M.draw(ctx, state, song, w, h)
  local ImGui = theme.ImGui
  local dl = ImGui.GetWindowDrawList(ctx)
  local x, y = ImGui.GetCursorScreenPos(ctx)
  if not w or not h then w, h = ImGui.GetContentRegionAvail(ctx) end
  if not song then
    loaded = {}
    note_row(ctx, dl, x, y, w, state.view and state.view.group == "templates"
      and "Select a template to see it here." or "Select a song to see its details.")
    return
  end
  if song.info == nil and song.path then
    template_panel(ctx, dl, state, song, x, y, w, h)
  else
    song_panel(ctx, dl, state, song, x, y, w, h)
  end
end

return M
