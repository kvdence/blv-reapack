-- The left column: Library (Recent, Pinned, All projects), Status (one row
-- per status), Artists (one row per author), Templates (Project, Track) and
-- Hidden at the bottom, each with its count. Clicking a row sets state.view.
local theme = require("realobby.ui.theme")
local draw = require("realobby.ui.draw")
local rows = require("realobby.ui.rows")

local M = {}

local ROW_H = 29
local ROW_GAP = 2

local memo = {}

-- Counts are recomputed only when the songs table or the status list changes.
local function counts(songs, statuses)
  local sig = table.concat(statuses or {}, "\0")
  if memo.songs ~= songs or memo.sig ~= sig then
    memo.songs, memo.sig = songs, sig
    memo.counts = rows.counts(songs, statuses)
  end
  return memo.counts
end

local SECTION_H, SECTION_GAP = 26, 4
local PAGER_H = 24
local ROW_STEP = ROW_H + ROW_GAP

-- Reserve one line for paging only when the list cannot fit in full.
function M.page_range(total, height, requested)
  local capacity = math.max(1, math.floor(height / ROW_STEP))
  if total > capacity then capacity = math.max(1, math.floor((height - PAGER_H - 4) / ROW_STEP)) end
  local pages = math.max(1, math.ceil(total / capacity))
  local page = math.min(math.max(requested or 1, 1), pages)
  return (page - 1) * capacity + 1, math.min(page * capacity, total), page, pages
end

local function section_button(ctx, state, label, expanded, w)
  local I, c = theme.ImGui, theme.colors
  I.Dummy(ctx, 0, SECTION_GAP)
  I.PushStyleVar(ctx, I.StyleVar_ButtonTextAlign, 0, 0.5)
  I.PushStyleColor(ctx, I.Col_Button, expanded and c.selected or c.tile)
  if I.Button(ctx, label, w, SECTION_H) then
    if expanded then state.sidebar_group = false else state.sidebar_group = label end
  end
  I.PopStyleColor(ctx)
  I.PopStyleVar(ctx)
  local x, y = I.GetItemRectMax(ctx)
  local mark = expanded and "−" or "+"
  draw.text(I.GetWindowDrawList(ctx), "ui_bold", 14, x - 19, y - 21, c.nav, mark)
end

local function pager(ctx, state, group, page, pages, w)
  local I = theme.ImGui
  I.Dummy(ctx, 0, 4)
  local x = I.GetCursorPosX(ctx)
  local label = page .. " / " .. pages
  local bw = 52
  I.PushStyleVar(ctx, I.StyleVar_FramePadding, 3, 2)
  I.BeginDisabled(ctx, page == 1)
  if I.Button(ctx, "Back##page", bw, PAGER_H) then state.sidebar_pages[group] = page - 1 end
  I.EndDisabled(ctx)
  local left, top = I.GetItemRectMin(ctx)
  local tw, th = draw.measure(ctx, "ui", theme.sizes.small, label)
  if tw <= w - 2 * bw - 4 then
    draw.text(I.GetWindowDrawList(ctx), "ui", theme.sizes.small, left + (w - tw) / 2,
      top + (PAGER_H - th) / 2, theme.colors.nav, label)
  end
  I.SameLine(ctx, x + w - bw)
  I.BeginDisabled(ctx, page == pages)
  if I.Button(ctx, "Next##page", bw, PAGER_H) then state.sidebar_pages[group] = page + 1 end
  I.EndDisabled(ctx)
  I.PopStyleVar(ctx)
end

-- One row; dot is a status colour or nil.
local function nav_row(ctx, dl, state, id, label, n, view, w, dot)
  local ImGui, c = theme.ImGui, theme.colors
  local x, y = ImGui.GetCursorScreenPos(ctx)
  if ImGui.InvisibleButton(ctx, id, w, ROW_H) then
    state.view = { group = view.group, value = view.value }
  end
  local hovered = ImGui.IsItemHovered(ctx)
  local on = rows.same_view(state.view, view)
  local bg = on and c.selected or (hovered and c.row_hover) or c.nav_bg
  ImGui.DrawList_AddRectFilled(dl, x, y, x + w, y + ROW_H, bg, 8)

  local size = theme.sizes.body
  local cy = y + ROW_H / 2
  local tx = x + 8
  if dot then
    ImGui.DrawList_AddCircleFilled(dl, tx + 4, cy, 4, dot)
    tx = tx + 16
  end
  local ns = tostring(n)
  local nw, nh = draw.measure(ctx, "ui", theme.sizes.small, ns)
  draw.text(dl, "ui", theme.sizes.small, x + w - 8 - nw, cy - nh / 2, c.count, ns)
  local _, lh = draw.measure(ctx, "ui", size, label)
  local fitted = draw.fit(ctx, "ui", size, label, x + w - 16 - nw - tx)
  draw.text(dl, "ui", size, tx, cy - lh / 2, on and c.nav_on or c.nav, fitted)
  if hovered and fitted ~= label then ImGui.SetTooltip(ctx, label) end
  ImGui.Dummy(ctx, 0, ROW_GAP)
end

-- songs: every song, hidden ones included (L:songs({ include_hidden = true })).
function M.draw(ctx, state, songs, data, w, h)
  local ImGui = theme.ImGui
  local dl = ImGui.GetWindowDrawList(ctx)
  local available_w, available_h = ImGui.GetContentRegionAvail(ctx)
  w, h = math.min(w or available_w, available_w), math.min(h or available_h, available_h)
  local x, y = ImGui.GetCursorScreenPos(ctx)
  local cnt = counts(songs, data.statuses)
  local templates = state.templates or { project = {}, track = {} }
  if state.sidebar_group == nil then state.sidebar_group = "Artists" end
  state.sidebar_pages = state.sidebar_pages or {}
  local group = state.sidebar_group
  ImGui.PushStyleVar(ctx, ImGui.StyleVar_ItemSpacing, 0, 0)
  draw.text(dl, "ui_bold", theme.sizes.group, x + 8, y + 7, theme.colors.group, "LIBRARY")
  ImGui.SetCursorScreenPos(ctx, x + w - 66, y)
  ImGui.PushStyleVar(ctx, ImGui.StyleVar_FramePadding, 3, 2)
  if ImGui.Button(ctx, state.wide_sidebar and "Narrower" or "Wider", 66, SECTION_H) then
    state.wide_sidebar = not state.wide_sidebar
  end
  ImGui.PopStyleVar(ctx)
  ImGui.SetCursorScreenPos(ctx, x, y + SECTION_H + SECTION_GAP)
  nav_row(ctx, dl, state, "##recent", "Recent", cnt.recent, { group = "recent" }, w)
  nav_row(ctx, dl, state, "##pinned", "Pinned", cnt.pinned, { group = "pinned" }, w)
  nav_row(ctx, dl, state, "##all", "All projects", cnt.all, { group = "all" }, w)

  -- Only one section expands. The Library rows, group buttons and Hidden
  -- keep their space even when the user has hundreds of artists or statuses.
  local group_step = SECTION_H + SECTION_GAP
  local body_h = h - 4 * group_step - 4 * ROW_STEP - SECTION_GAP
  section_button(ctx, state, "Status", group == "Status", w)
  if group == "Status" then
    local statuses = data.statuses or {}
    local first, last, page, pages = M.page_range(#statuses, body_h, state.sidebar_pages.Status)
    state.sidebar_pages.Status = page
    for i = first, last do
      local name = statuses[i]
      nav_row(ctx, dl, state, "##status" .. i, name, cnt.status[name] or 0, { group = "status", value = name }, w,
        theme.status_color(name, statuses, data.status_builtin))
    end
    if pages > 1 then pager(ctx, state, group, page, pages, w) end
  end

  section_button(ctx, state, "Artists", group == "Artists", w)
  if group == "Artists" then
    nav_row(ctx, dl, state, "##no_artist", "No artist", cnt.no_artist, { group = "no_artist" }, w)
    local first, last, page, pages = M.page_range(#cnt.artists, body_h - ROW_STEP, state.sidebar_pages.Artists)
    state.sidebar_pages.Artists = page
    for i = first, last do
      local a = cnt.artists[i]
      nav_row(ctx, dl, state, "##artist" .. i, a.name, a.count, { group = "artist", value = a.name }, w)
    end
    if pages > 1 then pager(ctx, state, group, page, pages, w) end
  end

  section_button(ctx, state, "Templates", group == "Templates", w)
  if group == "Templates" then
    nav_row(ctx, dl, state, "##tproject", "Project", #templates.project, { group = "templates", value = "project" }, w)
    nav_row(ctx, dl, state, "##ttrack", "Track", #templates.track, { group = "templates", value = "track" }, w)
  end

  ImGui.SetCursorScreenPos(ctx, x, y + h - ROW_STEP)
  nav_row(ctx, dl, state, "##hidden", "Hidden", cnt.hidden, { group = "hidden" }, w)

  ImGui.PopStyleVar(ctx)
end

return M
