-- Specification of nvim/lua/aiodev_theme.lua, run as Neovim's init file by tests/live/nvim_theme.ps1:
--   nvim --headless -u aiodev_theme_spec.lua -i NONE -n
-- with SPEC_DIR naming a scratch folder and SPEC_PLUGIN the plugin folder. Exits with the failure count.
local root = vim.fs.normalize(vim.env.SPEC_DIR)
local plugin = vim.fs.normalize(vim.env.SPEC_PLUGIN)
local record_path = root .. "/current.json"
local failures = 0

local function check(name, ok, detail)
  io.stdout:write(string.format("%s %s%s\n", ok and "PASS" or "FAIL", name, ok and "" or (" (" .. tostring(detail) .. ")")))
  io.stdout:flush()
  if not ok then
    failures = failures + 1
  end
end

local function write_file(path, text)
  local file = assert(io.open(path, "wb"))
  file:write(text)
  file:close()
end

-- The record AIODev would write for a theme, replaced the way AIODev does it: temp file, then rename.
-- `glass` is the record's glass object, or false; nil leaves the field out, as records written before
-- glass existed.
local function record(id, light, colorscheme, background, glass)
  local palette = {}
  for i = 0, 15 do
    palette[#palette + 1] = string.format("#%02x%02x%02x", 16 * i, 255 - 16 * i, 128)
  end
  local neovim
  if colorscheme then
    neovim = { plugin = "owner/" .. colorscheme, colorscheme = colorscheme, background = background }
  end
  local body = {
    version = 2,
    generation = 1,
    theme = id,
    name = id,
    light = light,
    neovim = neovim,
    colors = {
      foreground = light and "#202020" or "#d0d0d0",
      background = light and "#f0f0f0" or "#101010",
      cursor = "#ff8800",
      cursor_text = "#000000",
      selection_background = "#334455",
      selection = "#0088ff40",
      window = light and "#e8e8e8" or "#0a0a0a",
      tab_bar = light and "#e8e8e8" or "#0a0a0a",
      border = light and "#20202080" or "#d0d0d080",
      pane_border = light and "#20202080" or "#d0d0d080",
      diff_added = "#00ff0026",
      markdown_h1_text = "#123456",
      search_foreground = "#000000",
      search_background = "#ffee00",
      search_selected_background = "#ff8800",
      surface = light and "#e0e0e0" or "#202020",
      muted = "#808080",
      faint = "#707070",
      accent = "#0088ff",
      success = "#00aa00",
      warning = "#aaaa00",
      danger = "#aa0000",
      info = "#0000aa",
      palette = palette,
    },
  }
  if glass ~= nil then
    body.glass = glass
  end
  return vim.json.encode(body)
end

-- The rename retries while the plugin has the record open for reading, as AIODev's writer does.
local function replace(text)
  write_file(record_path .. ".tmp", text)
  for _ = 1, 20 do
    if vim.uv.fs_rename(record_path .. ".tmp", record_path) then
      return
    end
    vim.wait(10)
  end
  error("could not replace " .. record_path)
end

local function publish(text)
  replace(text)
end

local function wait_for(condition, timeout)
  return vim.wait(timeout or 3000, condition, 20)
end

local function normal_background()
  local normal = vim.api.nvim_get_hl(0, { name = "Normal", link = false })
  return normal.bg and string.format("#%06x", normal.bg) or "none"
end

-- Colorschemes that stand in for installed community plugins and the user's own, as the real ones
-- behave: they clear the highlights, set 'background' and g:colors_name, and dress the groups glass
-- normally empties so the specification can see them emptied.
for name, background in pairs({ ["tokyonight-day"] = "light", ["tokyonight-storm"] = "dark", ["users-own"] = "dark" }) do
  vim.fn.mkdir(root .. "/community/colors", "p")
  write_file(
    root .. "/community/colors/" .. name .. ".lua",
    string.format(
      'vim.cmd("highlight clear") vim.o.background = "%s" vim.g.colors_name = "%s"\n'
        .. 'vim.api.nvim_set_hl(0, "CursorLine", { bg = 0x2a2a2a, fg = 0x222222 })\n'
        .. 'vim.api.nvim_set_hl(0, "CursorLineNr", { bg = 0x2a2a2a, bold = true })\n'
        .. 'vim.api.nvim_set_hl(0, "TreesitterContext", { bg = 0x202020, fg = 0xaaaaaa })\n'
        .. 'vim.api.nvim_set_hl(0, "TreesitterContextLineNumber", { bg = 0x202020, fg = 0x888888 })\n'
        .. 'vim.api.nvim_set_hl(0, "TreesitterContextBottom", { bg = 0x202020 })',
      background,
      name
    )
  )
end
vim.opt.rtp:prepend(root .. "/community")
vim.opt.rtp:append(plugin)

-- Every `User AIODevGlass` the plugin fires, in order, with its data and the cursor line's background
-- at the moment of the announcement, which shows glass changed the groups before telling config.
-- Registered before setup, so the announcement of the first record read is seen too. One record per
-- event: a cleared background is nil, and a nil cannot end a Lua array.
local glass_events = {}
vim.api.nvim_create_autocmd("User", {
  pattern = "AIODevGlass",
  callback = function(args)
    glass_events[#glass_events + 1] = {
      data = args.data,
      cursor_bg = vim.api.nvim_get_hl(0, { name = "CursorLine", link = false }).bg,
    }
  end,
})

-- An error ends the run: headless Neovim would otherwise sit waiting for input.
local function guarded(run)
  return function()
    local ok, err = xpcall(run, debug.traceback)
    if not ok then
      io.stdout:write("ERROR " .. tostring(err) .. "\n")
      io.stdout:flush()
      vim.cmd("cquit 2")
    end
  end
end

guarded(function()
  -- Outside AIODev the variable is unset and the plugin does nothing.
  vim.env.AIODEV_THEME_FILE = nil
  publish(record("ignored", false, "tokyonight-storm"))
  require("aiodev_theme").setup()
  check("no variable: nothing applied", vim.g.colors_name == nil)
  check("no variable: nothing watching", not pcall(vim.api.nvim_get_autocmds, { group = "aiodev_theme" }))

  package.loaded.aiodev_theme = nil
  vim.env.AIODEV_THEME_FILE = record_path
  publish(record("storm", false, "tokyonight-storm"))
  require("aiodev_theme").setup()
  check("setup waits for VimEnter", vim.g.colors_name == nil)
  require("aiodev_theme").setup()
end)()

vim.api.nvim_create_autocmd("VimEnter", {
  once = true,
  callback = vim.schedule_wrap(guarded(function()
    check("setup alone selects no colorscheme", vim.g.colors_name == nil, vim.g.colors_name)
    publish(record("day", true, "tokyonight-day"))
    vim.wait(400)
    check("a theme change leaves an unselected colorscheme alone", vim.g.colors_name == nil and vim.o.background == "dark",
      tostring(vim.g.colors_name) .. " " .. vim.o.background)

    vim.cmd.colorscheme("aiodev")
    check(":colorscheme aiodev hands over to the theme's installed colorscheme", wait_for(function()
      return vim.g.colors_name == "tokyonight-day"
    end), vim.g.colors_name)
    check("background follows the record", vim.o.background == "light", vim.o.background)

    publish(record("storm", false, "tokyonight-storm"))
    check("live: installed colorscheme follows a rewrite", wait_for(function()
      return vim.g.colors_name == "tokyonight-storm"
    end), vim.g.colors_name)
    check("live: background follows", vim.o.background == "dark", vim.o.background)

    publish(record("mocha", false, "catppuccin-mocha"))
    check("missing colorscheme falls back to the generated one", wait_for(function()
      return vim.g.colors_name == "aiodev"
    end), vim.g.colors_name)
    check("generated: dark background", vim.o.background == "dark", vim.o.background)
    check("generated: Normal uses the palette background", normal_background() == "#101010", normal_background())
    check("generated: terminal colors set", vim.g.terminal_color_1 == "#10ef80", vim.g.terminal_color_1)
    check("generated: keyword uses the magenta slot", vim.api.nvim_get_hl(0, { name = "Statement" }).fg == 0x50af80)
    local function fg(name)
      return vim.api.nvim_get_hl(0, { name = name, link = false }).fg
    end
    check("generated: a translucent theme colour lies over the background", fg("WinSeparator") == 0x707070, fg("WinSeparator"))
    check("generated: Tree-sitter fields use the bright cyan slot", fg("@variable.member") == 0xe01f80, fg("@variable.member"))
    check("generated: headings use the theme's Markdown colour", fg("@markup.heading.1.markdown") == 0x123456)
    check("generated: git signs use the theme's added-lines hue", fg("GitSignsAdd") == 0x00ff00, fg("GitSignsAdd"))
    check("generated: completion kinds follow their capture",
      vim.api.nvim_get_hl(0, { name = "CmpItemKindFunction" }).link == "@function")
    local lualine = dofile(plugin .. "/lua/lualine/themes/aiodev.lua")
    check("generated: lualine theme takes the accent for Normal", lualine.normal.a.bg == "#0088ff", lualine.normal.a.bg)

    publish(record("paper", true))
    check("a theme without a colorscheme is generated", wait_for(function()
      return vim.o.background == "light" and normal_background() == "#f0f0f0"
    end), normal_background())
    check("generated: still the aiodev scheme", vim.g.colors_name == "aiodev", vim.g.colors_name)

    replace('{"version":1,"colors":')
    vim.wait(400)
    check("a broken record changes nothing", vim.o.background == "light" and normal_background() == "#f0f0f0")

    for _ = 1, 4 do
      publish(record("flicker", true))
    end
    publish(record("storm-again", false, "tokyonight-storm"))
    check("a burst of rewrites ends on the last record", wait_for(function()
      return vim.g.colors_name == "tokyonight-storm" and vim.o.background == "dark"
    end), vim.g.colors_name)

    vim.o.background = "light"
    publish(record("day-again", true, "tokyonight-day"))
    check("the community scheme's own reload keeps aiodev selected", wait_for(function()
      return vim.g.colors_name == "tokyonight-day"
    end), vim.g.colors_name)

    vim.cmd.colorscheme("users-own")
    publish(record("storm-ignored", false, "tokyonight-storm"))
    vim.wait(400)
    check("after switching away a theme change keeps the user's colorscheme", vim.g.colors_name == "users-own",
      vim.g.colors_name)
    publish(record("mocha-ignored", false, "catppuccin-mocha"))
    vim.wait(400)
    vim.api.nvim_exec_autocmds("FocusGained", {})
    vim.wait(200)
    check("focus keeps the user's colorscheme", vim.g.colors_name == "users-own", vim.g.colors_name)

    vim.cmd.colorscheme("aiodev")
    check(":colorscheme aiodev again shows the last record", vim.g.colors_name == "aiodev"
      and normal_background() == "#101010", normal_background())
    publish(record("day-followed", true, "tokyonight-day"))
    check("reselected: theme changes are followed again", wait_for(function()
      return vim.g.colors_name == "tokyonight-day"
    end), vim.g.colors_name)

    -- Glass themes: Neovim learns them, empties the backgrounds glass wants clear, and tells config.
    local function hl(name)
      return vim.api.nvim_get_hl(0, { name = name, link = false })
    end
    check("glass: a theme without glass leaves vim.g.aiodev_glass false", vim.g.aiodev_glass == false,
      tostring(vim.g.aiodev_glass))
    check("glass: glass() is nil for a theme without glass", require("aiodev_theme").glass() == nil)
    check("glass: the first record announced the off state", #glass_events == 1 and glass_events[1].data == false,
      vim.inspect(glass_events))

    publish(record("glass-day", true, "tokyonight-day", nil, { brightness = 55, softness = 100, frost = 35 }))
    check("glass: a glass theme is followed", wait_for(function()
      return vim.g.aiodev_glass == true and vim.g.colors_name == "tokyonight-day"
    end), tostring(vim.g.aiodev_glass) .. " " .. tostring(vim.g.colors_name))
    local active = require("aiodev_theme").glass()
    check("glass: glass() returns the record's levels", type(active) == "table" and active.brightness == 55
      and active.softness == 100 and active.frost == 35, vim.inspect(active))
    local last = glass_events[#glass_events]
    check("glass: the User event carries the levels after the highlights", type(last.data) == "table"
      and last.data.frost == 35 and last.cursor_bg == nil, vim.inspect(last))
    check("glass: the cursor line loses its background", hl("CursorLine").bg == nil, vim.inspect(hl("CursorLine")))
    check("glass: the cursor line keeps its other attributes", hl("CursorLine").fg == 0x222222, hl("CursorLine").fg)
    check("glass: the cursor line number keeps its background", hl("CursorLineNr").bg == 0x2a2a2a, hl("CursorLineNr").bg)
    check("glass: the treesitter-context loses its background", hl("TreesitterContext").bg == nil,
      vim.inspect(hl("TreesitterContext")))
    check("glass: the treesitter-context keeps its other attributes", hl("TreesitterContext").fg == 0xaaaaaa,
      hl("TreesitterContext").fg)
    check("glass: the context line number loses its background", hl("TreesitterContextLineNumber").bg == nil,
      vim.inspect(hl("TreesitterContextLineNumber")))
    check("glass: the context separator underlines in the theme's border colour",
      hl("TreesitterContextBottom").underline and hl("TreesitterContextBottom").sp == 0x888888,
      vim.inspect(hl("TreesitterContextBottom")))

    vim.cmd.colorscheme("tokyonight-day")
    check("glass: reapplied after the followed colorscheme runs again", hl("CursorLine").bg == nil
      and hl("TreesitterContext").bg == nil and glass_events[#glass_events].cursor_bg == nil,
      vim.inspect(glass_events[#glass_events]))

    publish(record("plain-day", true, "tokyonight-day", nil, false))
    check("glass: off runs the scheme again so its groups return", wait_for(function()
      return vim.g.aiodev_glass == false and hl("CursorLine").bg == 0x2a2a2a
    end), vim.inspect(hl("CursorLine")))
    check("glass: glass() is nil once off", require("aiodev_theme").glass() == nil)
    check("glass: turning off is announced with false", glass_events[#glass_events].data == false,
      vim.inspect(glass_events[#glass_events]))

    publish(record("glass-paper", true, nil, nil, { brightness = 60, softness = 80, frost = 20 }))
    check("glass: the generated scheme gets the treatment", wait_for(function()
      return vim.g.colors_name == "aiodev" and hl("CursorLine").bg == nil and hl("TreesitterContext").bg == nil
    end), vim.inspect(hl("CursorLine")))
    check("glass: the generated separator underlines in the theme's border colour",
      hl("TreesitterContextBottom").underline and hl("TreesitterContextBottom").sp == 0x888888,
      vim.inspect(hl("TreesitterContextBottom")))

    vim.cmd.colorscheme("users-own")
    check("glass: a scheme the user picks is not styled", hl("CursorLine").bg == 0x2a2a2a,
      vim.inspect(hl("CursorLine")))
    publish(record("glass-paper-again", true, nil, nil, { brightness = 60, softness = 80, frost = 20 }))
    vim.wait(400)
    vim.cmd.colorscheme("aiodev")
    check("glass: reselecting from another background applies it", vim.g.colors_name == "aiodev"
      and hl("CursorLine").bg == nil, vim.inspect(hl("CursorLine")))
    publish(record("glass-storm", false, "tokyonight-storm", nil, { brightness = 55, softness = 100, frost = 35 }))
    check("glass: the reselected plugin keeps following", wait_for(function()
      return vim.g.colors_name == "tokyonight-storm" and hl("CursorLine").bg == nil
    end), vim.g.colors_name)

    io.stdout:write(failures == 0 and "ALL PASS\n" or string.format("%d FAILED\n", failures))
    io.stdout:flush()
    vim.cmd("cquit " .. failures)
  end)),
})
