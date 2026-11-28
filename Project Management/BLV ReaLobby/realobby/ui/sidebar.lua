-- The left column: pinned Library (Recent, Pinned, All projects) at the top,
-- independently collapsible Status, Artists and Templates sections in a single
-- vertical scroll region in the middle, and Hidden pinned at the bottom.
-- Clicking a row sets state.view; clicking a section header toggles that section.
local theme = require("realobby.ui.theme")
local draw = require("realobby.ui.draw")
local rows = require("realobby.ui.rows")

local M = {}

M.SECTIONS = { "Status", "Artists", "Templates" }
M.ROW_H = 28
M.ROW_GAP = 2
M.ROW_STEP = M.ROW_H + M.ROW_GAP
M.SECTION_H = 26
M.HEADER_CHILD_GAP = 4
M.SECTION_CLOSED_GAP = 6
M.SECTION_OPEN_GAP = 12
M.CHILD_INDENT = 12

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

function M.ensure_open(state, saved)
  if type(state.sidebar_open) ~= "table" then
    local open = { Status = true, Artists = true, Templates = true }
    if type(saved) == "table" then
      for _, k in ipairs(M.SECTIONS) do
        if saved[k] == false then open[k] = false end
      end
    end
    state.sidebar_open = open
  else
    for _, k in ipairs(M.SECTIONS) do
      state.sidebar_open[k] = state.sidebar_open[k] ~= false
    end
  end
  return state.sidebar_open
end

function M.toggle_section(state, name)
  local open = M.ensure_open(state, state.data and state.data.sidebar_open)
  open[name] = not open[name]
  state.data_changed = true
  return open[name]
end

function M.clamp_scroll(scroll_y, total_h, view_h)
  local max_s = math.max(0, (total_h or 0) - (view_h or 0))
  return math.min(math.max(scroll_y or 0, 0), max_s)
end

-- Pure vertical layout for the scrollable middle sections.
function M.layout_sections(cnt, data, templates, open)
  local statuses = (data and data.statuses) or {}
  local builtin = data and data.status_builtin
  local artists = (cnt and cnt.artists) or {}
  local proj = (templates and templates.project) or {}
  local trk = (templates and templates.track) or {}
  local status_counts = (cnt and cnt.status) or {}

  local status_rows = {}
  if open.Status ~= false then
    for i, name in ipairs(statuses) do
      status_rows[i] = {
        id = "##status" .. i,
        label = name,
        count = status_counts[name] or 0,
        view = { group = "status", value = name },
        dot = theme.status_color(name, statuses, builtin),
      }
    end
  end

  local artist_rows = {}
  if open.Artists ~= false then
    artist_rows[1] = {
      id = "##no_artist",
      label = "No artist",
      count = (cnt and cnt.no_artist) or 0,
      view = { group = "no_artist" },
    }
    for i, a in ipairs(artists) do
      artist_rows[i + 1] = {
        id = "##artist" .. i,
        label = a.name,
        count = a.count,
        view = { group = "artist", value = a.name },
      }
    end
  end

  local template_rows = {}
  if open.Templates ~= false then
    template_rows[1] = {
      id = "##tproject",
      label = "Project",
      count = #proj,
      view = { group = "templates", value = "project" },
    }
    template_rows[2] = {
      id = "##ttrack",
      label = "Track",
      count = #trk,
      view = { group = "templates", value = "track" },
    }
  end

  local secs = {
    { key = "Status", label = "STATUS", badge = #statuses, expanded = open.Status ~= false, rows = status_rows },
    { key = "Artists", label = "ARTISTS", badge = #artists, expanded = open.Artists ~= false, rows = artist_rows },
    { key = "Templates", label = "TEMPLATES", badge = #proj + #trk, expanded = open.Templates ~= false, rows = template_rows },
  }

  local y = 2
  for idx, sec in ipairs(secs) do
    sec.y = y
    y = y + M.SECTION_H
    if sec.expanded and #sec.rows > 0 then
      y = y + M.HEADER_CHILD_GAP
      sec.rows_top = y
      for ri, r in ipairs(sec.rows) do
        r.y = y
        y = y + M.ROW_H + (ri < #sec.rows and M.ROW_GAP or 0)
      end
      sec.rows_bottom = y
      if idx < #secs then y = y + M.SECTION_OPEN_GAP end
    else
      sec.rows = {}
      if idx < #secs then y = y + M.SECTION_CLOSED_GAP end
    end
  end
  return secs, y + 2
end

local function section_contains_view(key, view)
  local g = view and view.group
  if key == "Status" then return g == "status" end
  if key == "Artists" then return g == "artist" or g == "no_artist" end
  if key == "Templates" then return g == "templates" end
  return false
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

local function draw_section_header(ctx, dl, state, sec, x, y, w)
  local ImGui, c = theme.ImGui, theme.colors
  ImGui.SetCursorScreenPos(ctx, x, y)
  if ImGui.InvisibleButton(ctx, "##sec_" .. sec.key, w, M.SECTION_H) then
    M.toggle_section(state, sec.key)
  end
  local hovered = ImGui.IsItemHovered(ctx)
  if hovered then
    ImGui.SetMouseCursor(ctx, ImGui.MouseCursor_Hand)
    ImGui.DrawList_AddRectFilled(dl, x, y, x + w, y + M.SECTION_H, c.section_hover or c.row_hover, 6)
  end

  local fg = hovered and c.ink or ((sec.expanded and #sec.rows > 0) and (c.section_open or c.ink) or c.group)
  local cy = y + M.SECTION_H / 2
  draw_chevron(dl, x + 6, cy, sec.expanded and #sec.rows > 0, fg)

  local lw, lh = draw.measure(ctx, "ui_bold", theme.sizes.group, sec.label)
  local lx = x + 16
  draw.text(dl, "ui_bold", theme.sizes.group, lx, cy - lh / 2, fg, sec.label)

  if sec.expanded and #sec.rows > 0 then
    local rx1, rx2 = lx + lw + 8, x + w - 4
    if rx2 > rx1 + 8 then
      local ly = math.floor(cy) + 0.5
      ImGui.DrawList_AddLine(dl, rx1, ly, rx2, ly, c.line, 1)
    end
  else
    local bs = tostring(sec.badge)
    local bw, bh = draw.measure(ctx, "mono", theme.sizes.bounce_date, bs)
    local has_active = section_contains_view(sec.key, state.view)
    local bcol = has_active and c.teal or (sec.badge == 0 and (c.count_zero or c.count) or c.count)
    if lx + lw + 8 < x + w - 8 - bw then
      draw.text(dl, "mono", theme.sizes.bounce_date, x + w - 8 - bw, cy - bh / 2, bcol, bs)
    end
  end
end

local function draw_nav_row(ctx, dl, state, row, x, y, w)
  local ImGui, c = theme.ImGui, theme.colors
  ImGui.SetCursorScreenPos(ctx, x, y)
  if ImGui.InvisibleButton(ctx, row.id, w, M.ROW_H) then
    state.view = { group = row.view.group, value = row.view.value }
  end
  local hovered = ImGui.IsItemHovered(ctx)
  if hovered then ImGui.SetMouseCursor(ctx, ImGui.MouseCursor_Hand) end

  local on = rows.same_view(state.view, row.view)
  if on then
    ImGui.DrawList_AddRectFilled(dl, x, y, x + w, y + M.ROW_H, c.nav_selected or c.selected, 7)
    ImGui.DrawList_AddRectFilled(dl, x, y + 5, x + 3, y + M.ROW_H - 5, c.teal, 1.5)
  elseif hovered then
    ImGui.DrawList_AddRectFilled(dl, x, y, x + w, y + M.ROW_H, c.nav_hover or c.row_hover, 7)
  end

  local cy = y + M.ROW_H / 2
  local tx = x + (on and 10 or 8)
  if row.dot then
    ImGui.DrawList_AddCircleFilled(dl, tx + 4, cy, 4, row.dot)
    tx = tx + 15
  end

  local ns = tostring(row.count)
  local cfont, csize = "mono", theme.sizes.bounce_date
  local nw, nh = draw.measure(ctx, cfont, csize, ns)
  local ncol = on and c.teal or (row.count == 0 and (c.count_zero or c.count) or c.count)
  draw.text(dl, cfont, csize, x + w - 8 - nw, cy - nh / 2, ncol, ns)

  local lfont = on and "ui_bold" or "ui"
  local lsize = theme.sizes.body
  local lcol = on and c.nav_on or (hovered and c.ink or c.nav)
  local _, lh = draw.measure(ctx, lfont, lsize, row.label)
  local max_lw = math.max(0, x + w - 14 - nw - tx)
  local fitted = draw.fit(ctx, lfont, lsize, row.label, max_lw)
  draw.text(dl, lfont, lsize, tx, cy - lh / 2, lcol, fitted)
  if hovered and fitted ~= row.label then ImGui.SetTooltip(ctx, row.label) end
end

-- songs: every song, hidden ones included (L:songs({ include_hidden = true })).
function M.draw(ctx, state, songs, data, w, h)
  local ImGui, c = theme.ImGui, theme.colors
  local dl = ImGui.GetWindowDrawList(ctx)
  local available_w, available_h = ImGui.GetContentRegionAvail(ctx)
  w, h = math.min(w or available_w, available_w), math.min(h or available_h, available_h)
  local x, y = ImGui.GetCursorScreenPos(ctx)

  local cnt = counts(songs, data and data.statuses)
  local templates = state.templates or { project = {}, track = {} }
  local open = M.ensure_open(state, data and data.sidebar_open)

  ImGui.PushStyleVar(ctx, ImGui.StyleVar_ItemSpacing, 0, 0)

  -- Top pinned Library group.
  draw.text(dl, "ui_bold", theme.sizes.group, x + 6, y + 3, c.group, "LIBRARY")
  local ly = y + 22
  draw_nav_row(ctx, dl, state, { id = "##recent", label = "Recent", count = cnt.recent, view = { group = "recent" } }, x, ly, w)
  draw_nav_row(ctx, dl, state, { id = "##pinned", label = "Pinned", count = cnt.pinned, view = { group = "pinned" } }, x, ly + M.ROW_STEP, w)
  draw_nav_row(ctx, dl, state, { id = "##all", label = "All projects", count = cnt.all, view = { group = "all" } }, x, ly + 2 * M.ROW_STEP, w)

  local top_div_y = ly + 3 * M.ROW_STEP + 5.5
  ImGui.DrawList_AddLine(dl, x + 2, top_div_y, x + w - 2, top_div_y, c.line, 1)

  -- Bottom pinned Hidden row.
  local hidden_y = y + h - M.ROW_H
  local bot_div_y = hidden_y - 6.5
  ImGui.DrawList_AddLine(dl, x + 2, bot_div_y, x + w - 2, bot_div_y, c.line, 1)

  -- Scrollable middle stack for collapsible sections (vertical only, never horizontal).
  local mid_y = math.floor(top_div_y + 6.5)
  local mid_h = math.max(28, math.floor(bot_div_y - 6) - mid_y)
  local secs, total_h = M.layout_sections(cnt, data, templates, open)
  local scrolls = total_h > mid_h

  ImGui.SetCursorScreenPos(ctx, x, mid_y)
  ImGui.SetNextWindowContentSize(ctx, 0, total_h)
  if ImGui.BeginChild(ctx, "##sidebar_sections", w, mid_h, ImGui.ChildFlags_None, ImGui.WindowFlags_NoBackground) then
    local cdl = ImGui.GetWindowDrawList(ctx)
    local cx, cy0 = ImGui.GetCursorScreenPos(ctx)
    local cw = select(1, ImGui.GetContentRegionAvail(ctx))
    local item_w = scrolls and math.max(1, cw - 3) or cw

    local scroll = ImGui.GetScrollY(ctx)
    local clamped = M.clamp_scroll(scroll, total_h, mid_h)
    if clamped ~= scroll then
      ImGui.SetScrollY(ctx, clamped)
      scroll = clamped
    end

    ImGui.Dummy(ctx, item_w, math.max(1, total_h))

    local v_top = scroll - M.ROW_STEP
    local v_bot = scroll + mid_h + M.ROW_STEP
    for _, sec in ipairs(secs) do
      if sec.expanded and #sec.rows > 0 then
        ImGui.DrawList_AddLine(cdl, cx + 5.5, cy0 + sec.rows_top + 4, cx + 5.5, cy0 + sec.rows_bottom - 4,
          c.guide or c.line, 1)
      end
      if sec.y + M.SECTION_H >= v_top and sec.y <= v_bot then
        draw_section_header(ctx, cdl, state, sec, cx, cy0 + sec.y, item_w)
      end
      for _, r in ipairs(sec.rows) do
        if r.y + M.ROW_H >= v_top and r.y <= v_bot then
          draw_nav_row(ctx, cdl, state, r, cx + M.CHILD_INDENT, cy0 + r.y, math.max(1, item_w - M.CHILD_INDENT))
        end
      end
    end

    ImGui.SetCursorScreenPos(ctx, cx, cy0)
    ImGui.Dummy(ctx, item_w, math.max(1, total_h))
    ImGui.EndChild(ctx)
  end

  draw_nav_row(ctx, dl, state, { id = "##hidden", label = "Hidden", count = cnt.hidden, view = { group = "hidden" } }, x, hidden_y, w)

  ImGui.PopStyleVar(ctx)
end

return M
