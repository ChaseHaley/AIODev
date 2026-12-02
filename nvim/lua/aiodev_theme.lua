-- Gives Neovim the `aiodev` colorscheme, which follows the active AIODev theme. AIODev writes the theme
-- to the file named by $AIODEV_THEME_FILE and rewrites it on every theme change; outside AIODev the
-- variable is unset and setup() does nothing. Enable it with:
--   if vim.env.AIODEV_CLI then vim.opt.rtp:append(vim.fs.dirname(vim.env.AIODEV_CLI) .. "/nvim") require("aiodev_theme").setup() vim.cmd.colorscheme("aiodev") end
-- A theme change recolours Neovim only while `aiodev` is the selected colorscheme. Selecting another
-- one stops the following, and AIODev leaves that choice alone until `aiodev` is selected again.
local M = {}

local uv = vim.uv or vim.loop
local DEBOUNCE_MS = 100

local state = {
  path = nil,
  text = nil,
  record = nil,
  watcher = nil,
  timer = nil,
  -- Whether `aiodev` is the colorscheme the user selected.
  selected = false,
  -- The installed community colorscheme `aiodev` handed the theme to, if any. Its own reloads, such as
  -- the one a 'background' change runs, keep `aiodev` selected.
  delegate = nil,
  -- Set while the plugin runs a colorscheme itself, so that run does not count as the user's choice.
  applying = false,
  -- The glass announced to `User AIODevGlass` last, so one state is announced once.
  announced = nil,
}

local function read_file(path)
  local file = io.open(path, "rb")
  if not file then
    return nil
  end
  local text = file:read("*a")
  file:close()
  return text
end

local function decode(text)
  local ok, record = pcall(vim.json.decode, text)
  if ok and type(record) == "table" and record.version == 2 and type(record.colors) == "table" then
    return record
  end
end

-- The record's glass levels, or nil when the theme is not glass. Records AIODev wrote before glass
-- existed lack the field, and a theme without it is not glass.
local function glass_of(record)
  local glass = record and record.glass
  if type(glass) == "table" then
    return glass
  end
end

-- A comparable form of a glass state, so a record that leaves it alone announces nothing.
local function glass_key(glass)
  if not glass then
    return "off"
  end
  return string.format("%s/%s/%s", tostring(glass.brightness), tostring(glass.softness), tostring(glass.frost))
end

-- Reads the record; true when it changed.
local function load()
  local text = state.path and read_file(state.path)
  if not text or text == state.text then
    return false
  end
  local record = decode(text)
  if not record then
    return false
  end
  state.text, state.record = text, record
  vim.g.aiodev_glass = glass_of(record) ~= nil
  return true
end

-- The record's community colorscheme entry, or nil.
local function mapped(record)
  return type(record.neovim) == "table" and record.neovim or nil
end

local function set_background(record)
  local neovim = mapped(record)
  vim.o.termguicolors = true
  vim.o.background = neovim and neovim.background or (record.light and "light" or "dark")
end

-- The named colours the generated colorscheme draws with, from the last record; nil before one.
-- lualine's `aiodev` theme reads them.
function M.colors()
  return state.record and require("aiodev_theme.colors").from_record(state.record.colors)
end

-- The active theme's glass levels, or nil when it is not a glass theme.
function M.glass()
  return glass_of(state.record)
end

-- The colorscheme generated from the theme: Neovim's interface in the colours of AIODev's own (tab bar,
-- pane borders, popups, selection, Markdown), code in the terminal palette's hues, and the groups of
-- popular plugins.
local function generate()
  local c = M.colors()
  if not c then
    return
  end
  vim.cmd("highlight clear")
  if vim.fn.exists("syntax_on") == 1 then
    vim.cmd("syntax reset")
  end
  vim.g.colors_name = "aiodev"
  for group, spec in pairs(require("aiodev_theme.groups")(c)) do
    vim.api.nvim_set_hl(0, group, spec)
  end
  local record = state.record
  for i, color in ipairs(record.colors.palette) do
    vim.g["terminal_color_" .. (i - 1)] = color
  end
end

-- The 24-bit colour of a record colour, dropping any alpha byte; nil when absent.
local function colour(value)
  if type(value) ~= "string" then
    return nil
  end
  local hex = value:match("^#(%x%x%x%x%x%x)")
  return hex and tonumber(hex, 16) or nil
end

-- The groups glass empties, since the desktop shows through them. `CursorLineNr` keeps its background
-- so the current line number stays legible.
local GLASS_GROUPS = { "CursorLine", "TreesitterContext", "TreesitterContextLineNumber" }

-- Applies glass to the colorscheme just shown: the cursor line and the treesitter-context container lose
-- their backgrounds, and the context separator underlines in the theme's border colour. Runs only while
-- the user has `aiodev` selected and the theme is glass; true when it changed the groups.
local function glass_apply()
  local glass = glass_of(state.record)
  if not (state.selected and glass) then
    return false
  end
  for _, name in ipairs(GLASS_GROUPS) do
    local hl = vim.api.nvim_get_hl(0, { name = name, link = false })
    if hl.bg then
      hl.bg = nil
      vim.api.nvim_set_hl(0, name, hl)
    end
  end
  local bottom = vim.api.nvim_get_hl(0, { name = "TreesitterContextBottom", link = false })
  bottom.bg = nil
  bottom.underline = true
  -- A highlight cannot carry alpha, so the border colour goes over the background as `colors.lua` lays
  -- every translucent record colour.
  local border = colour(M.colors().hairline)
  if border then
    bottom.sp = border
  end
  vim.api.nvim_set_hl(0, "TreesitterContextBottom", bottom)
  return true
end

-- Announces the glass state so config can react: the levels table, or false off glass. A new state is
-- announced once; `again` announces it after glass recoloured the colorscheme, so config can override.
local function fire_glass(again)
  if not state.record then
    return
  end
  local glass = glass_of(state.record)
  local key = glass_key(glass)
  if not again and key == state.announced then
    return
  end
  state.announced = key
  vim.api.nvim_exec_autocmds("User", { pattern = "AIODevGlass", data = glass or false })
end

-- Shows the record's theme: its community colorscheme when that is installed, and otherwise the
-- generated one. Runs only while `aiodev` is selected.
local function apply()
  local record = state.record
  if not record then
    return
  end
  state.applying = true
  local ok, err = pcall(function()
    set_background(record)
    local neovim = mapped(record)
    if neovim and neovim.colorscheme and pcall(vim.cmd.colorscheme, neovim.colorscheme) then
      state.delegate = neovim.colorscheme
    else
      state.delegate = nil
      vim.cmd.colorscheme("aiodev")
    end
  end)
  state.applying = false
  if not ok then
    error(err, 0)
  end
  if glass_apply() then
    fire_glass(true)
  end
end

-- Runs as `:colorscheme aiodev` and selects it: from then on each theme change recolours Neovim. The
-- generated scheme shows at once. A theme that names an installed community colorscheme hands over to
-- it just after, because Neovim ignores a `:colorscheme` run from inside a colorscheme.
function M.select()
  if state.applying then
    generate()
    return
  end
  state.selected, state.delegate = true, nil
  local first = false
  if not state.record then
    first = load()
  end
  if not state.record then
    return
  end
  -- The background and the generated scheme are the plugin's own work: a 'background' change
  -- re-sources the scheme in use and fires ColorScheme, which must not count as the user's choice.
  state.applying = true
  local ok, err = pcall(function()
    set_background(state.record)
    generate()
  end)
  state.applying = false
  if not ok then
    error(err, 0)
  end
  local neovim = mapped(state.record)
  if neovim and neovim.colorscheme then
    vim.schedule(function()
      if state.selected and vim.g.colors_name == "aiodev" then
        apply()
      end
    end)
  end
  -- Glass on is announced once the scheme is applied, by `apply` or the ColorScheme handler below;
  -- a record without glass has nothing to wait for.
  if first and not glass_of(state.record) then
    fire_glass()
  end
end

-- A colorscheme the user runs, other than `aiodev` and its community stand-in, ends the following.
local function on_colorscheme(args)
  if state.applying or args.match == "aiodev" or args.match == state.delegate then
    return
  end
  state.selected, state.delegate = false, nil
end

-- After the followed colorscheme loads again, glass puts its groups back, since the scheme set its own.
-- Runs after `on_colorscheme`, so a scheme the user picked has already ended the following; a run of
-- `aiodev` or its community stand-in leaves it selected and gets the glass treatment.
local function on_scheme_applied()
  if state.applying or not state.selected then
    return
  end
  if glass_apply() then
    fire_glass(true)
  end
end

local function reload()
  if not load() then
    return
  end
  if state.selected then
    -- Turned off, glass needs the scheme run again so the groups the scheme set come back.
    apply()
  end
  -- After the colorscheme, so config's own highlights win; the application above announced a glass
  -- state already, so this speaks only when the state itself changed.
  fire_glass()
end

-- By VimEnter the plugins community colorschemes live in are loaded, so an `aiodev` selected during
-- startup gets the theme's own colorscheme then.
local function start()
  load()
  if state.selected then
    apply()
  end
  fire_glass()
end

local function watch(path)
  local directory, file = vim.fs.dirname(path), vim.fs.basename(path)
  state.timer = uv.new_timer()
  state.watcher = uv.new_fs_event()
  local started = state.watcher:start(directory, {}, function(err, name)
    if err or name ~= file then
      return
    end
    state.timer:stop()
    state.timer:start(DEBOUNCE_MS, 0, vim.schedule_wrap(reload))
  end)
  if not started then
    state.watcher = nil
  end
end

-- Follows the theme AIODev writes, for `:colorscheme aiodev`. It never picks a colorscheme itself.
-- Does nothing outside AIODev.
function M.setup()
  local path = vim.env.AIODEV_THEME_FILE
  if not path or path == "" or state.path then
    return
  end
  state.path = path
  vim.g.aiodev_glass = false
  local group = vim.api.nvim_create_augroup("aiodev_theme", { clear = true })
  -- Nested, so the ColorScheme event of a colorscheme run from these handlers reaches plugins such as
  -- lualine that recolour on it.
  vim.api.nvim_create_autocmd("FocusGained", { group = group, nested = true, callback = reload })
  vim.api.nvim_create_autocmd("ColorScheme", { group = group, callback = on_colorscheme })
  -- Registered after `on_colorscheme`, so a scheme the user switches to has already ended the following
  -- before glass would style it. Nested, so config reacting to the `User AIODevGlass` event can run a
  -- colorscheme of its own.
  vim.api.nvim_create_autocmd("ColorScheme", { group = group, nested = true, callback = on_scheme_applied })
  if vim.v.vim_did_enter == 1 then
    start()
  else
    vim.api.nvim_create_autocmd("VimEnter", { group = group, once = true, nested = true, callback = start })
  end
  watch(path)
end

return M
