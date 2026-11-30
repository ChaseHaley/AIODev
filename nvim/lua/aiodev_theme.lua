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
  if not state.record then
    load()
  end
  if not state.record then
    return
  end
  set_background(state.record)
  generate()
  local neovim = mapped(state.record)
  if neovim and neovim.colorscheme then
    vim.schedule(function()
      if state.selected and vim.g.colors_name == "aiodev" then
        apply()
      end
    end)
  end
end

-- A colorscheme the user runs, other than `aiodev` and its community stand-in, ends the following.
local function on_colorscheme(args)
  if state.applying or args.match == "aiodev" or args.match == state.delegate then
    return
  end
  state.selected, state.delegate = false, nil
end

local function reload()
  if load() and state.selected then
    apply()
  end
end

-- By VimEnter the plugins community colorschemes live in are loaded, so an `aiodev` selected during
-- startup gets the theme's own colorscheme then.
local function start()
  load()
  if state.selected then
    apply()
  end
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
  local group = vim.api.nvim_create_augroup("aiodev_theme", { clear = true })
  -- Nested, so the ColorScheme event of a colorscheme run from these handlers reaches plugins such as
  -- lualine that recolour on it.
  vim.api.nvim_create_autocmd("FocusGained", { group = group, nested = true, callback = reload })
  vim.api.nvim_create_autocmd("ColorScheme", { group = group, callback = on_colorscheme })
  if vim.v.vim_did_enter == 1 then
    start()
  else
    vim.api.nvim_create_autocmd("VimEnter", { group = group, once = true, nested = true, callback = start })
  end
  watch(path)
end

return M
