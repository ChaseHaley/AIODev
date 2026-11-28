-- The named colours the generated colorscheme draws with, taken from the theme colours in AIODev's
-- record. Neovim's chrome takes the colours of its AIODev counterpart (tab bar, pane borders, popups,
-- scrollbars, selection, Markdown elements), and syntax takes its hues from the terminal palette, so
-- code reads as it does in the shell.
local M = {}

local function rgb(hex)
  return tonumber(hex:sub(2, 3), 16), tonumber(hex:sub(4, 5), 16), tonumber(hex:sub(6, 7), 16)
end

-- `from` moved `amount` (0 to 1) of the way to `to`, both "#rrggbb".
function M.mix(from, to, amount)
  local fr, fg, fb = rgb(from)
  local tr, tg, tb = rgb(to)
  local function channel(a, b)
    return math.floor(a + (b - a) * amount + 0.5)
  end
  return string.format("#%02x%02x%02x", channel(fr, tr), channel(fg, tg), channel(fb, tb))
end

-- `color`, "#rrggbb" or a translucent "#rrggbbaa", laid over the opaque `under`, at no less than the
-- opacity `least` (0 to 1) when given. Nil (a colour the theme leaves as none) stays nil.
function M.over(color, under, least)
  if type(color) ~= "string" then
    return nil
  end
  if #color == 7 then
    return color
  end
  return M.mix(under, color:sub(1, 7), math.max(tonumber(color:sub(8, 9), 16) / 255, least or 0))
end

-- The palette of a record's `colors`.
function M.from_record(t)
  local bg, fg = t.background, t.foreground
  local p = t.palette
  local function over(key, under, fallback, least)
    return M.over(t[key], under or bg, least) or fallback
  end
  local function tint(color, amount)
    return M.mix(bg, color, amount)
  end

  local c = {
    bg = bg,
    fg = fg,
    -- The darker chrome behind AIODev's panes, for sidebars and the bars around the text.
    bg_dark = over("window", bg, bg),
    bg_float = t.surface,
    bg_statusline = over("tab_bar", bg, t.surface),
    bg_highlight = M.mix(bg, fg, 0.06),
    bg_visual = t.selection_background,
    fg_visual = t.selection_foreground,
    -- AIODev's selected list row over a popup. Lines and the selected row are at least a quarter
    -- opaque: AIODev sets panes and menus apart with gaps and shadows too, Neovim only with these.
    bg_menu_selected = over("selection", t.surface, t.selection_background, 0.25),
    fg_dark = t.muted,
    comment = t.muted,
    fg_gutter = t.faint,
    nontext = t.faint,
    border = over("pane_border", bg, M.mix(bg, fg, 0.25), 0.25),
    border_float = t.muted,
    hairline = over("border", bg, M.mix(bg, fg, 0.2), 0.2),
    whitespace = M.mix(bg, fg, 0.2),
    scrollbar = over("scrollbar", t.surface, t.muted),
    scrollbar_track = over("scrollbar_track", t.surface, t.surface),
    tab = over("tab_text", bg, t.muted),
    tab_active = over("tab_active_text", bg, fg),
    tab_indicator = over("tab_indicator", bg, t.accent),
    accent = t.accent,
    accent_text = over("accent_text", t.accent, bg),
    cursor = t.cursor,
    cursor_text = t.cursor_text or bg,
    search_fg = t.search_foreground,
    search_bg = t.search_background,
    search_current = t.search_selected_background,

    black = p[1],
    red = p[2],
    green = p[3],
    yellow = p[4],
    blue = p[5],
    magenta = p[6],
    cyan = p[7],
    white = p[8],
    gray = p[9],
    red1 = p[10],
    green1 = p[11],
    orange = p[12],
    blue1 = p[13],
    purple = p[14],
    teal = p[15],
    white1 = p[16],

    error = t.danger,
    warning = t.warning,
    info = t.info,
    hint = p[7],
    ok = t.success,
    todo = p[5],
  }

  -- Changed lines tint in the theme's own Agent changes colours; the hues are their opaque part.
  local added = t.diff_added or (p[3] .. "26")
  local removed = t.diff_removed or (p[2] .. "26")
  c.git = { add = added:sub(1, 7), change = p[5], delete = removed:sub(1, 7), ignore = t.faint, conflict = p[12] }
  c.diff = {
    add = M.over(added, bg),
    delete = M.over(removed, bg),
    change = tint(p[5], 0.15),
    text = tint(p[5], 0.3),
  }

  c.mode = { normal = t.accent, insert = p[3], visual = p[6], replace = p[2], command = p[4], terminal = p[7] }
  c.rainbow = { p[5], p[4], p[3], p[7], p[6], p[14], p[12], p[2] }

  -- Markdown elements as the theme colours them in Markdown panes. A text colour that is none keeps
  -- the text's own colour (nil); headings without one take a hue per level, since Neovim draws them
  -- at the text's size.
  local function md(key)
    return over("markdown_" .. key, bg)
  end
  local headings, heading_backgrounds = {}, {}
  for level = 1, 6 do
    headings[level] = md("h" .. level .. "_text") or c.rainbow[level]
    heading_backgrounds[level] = md("h" .. level .. "_background")
  end
  local code = over("code_background", bg, c.bg_highlight)
  c.markdown = {
    heading = headings,
    heading_bg = heading_backgrounds,
    strong = md("strong_text"),
    strong_bg = md("strong_background"),
    emphasis = md("emphasis_text"),
    emphasis_bg = md("emphasis_background"),
    strike = md("strike_text") or t.muted,
    strike_bg = md("strike_background"),
    markup = md("markup_text") or t.muted,
    link = md("link_text") or t.accent,
    link_bg = md("link_background"),
    wikilink = md("wikilink_text") or md("link_text") or t.accent,
    inline_code = md("inline_code_text") or t.accent,
    inline_code_bg = md("inline_code_background") or code,
    code_block = md("code_block_text"),
    code_block_bg = md("code_block_background") or code,
    quote = md("quote_text") or t.muted,
    quote_bg = md("quote_background"),
    quote_bar = md("quote_bar") or c.hairline,
    list = md("list_marker_text") or t.muted,
    list_bg = md("list_item_background"),
    task_open = md("task_open_background") or t.muted,
    task_done = md("task_done_background") or t.accent,
    rule = md("rule") or c.hairline,
    table_header = md("table_header_text") or fg,
    table_header_bg = md("table_header_background"),
    table_cell = md("table_cell_text"),
    table_cell_bg = md("table_cell_background"),
    table_border = md("table_border") or c.hairline,
    property_key = md("property_key_text") or t.muted,
    property_value = md("property_value_text"),
    properties_bg = md("properties_background") or code,
  }
  c.tint = tint
  return c
end

return M
