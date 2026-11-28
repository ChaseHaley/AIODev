-- Makes Neovim follow the active AIODev theme. AIODev writes the theme to the file named by
-- $AIODEV_THEME_FILE and rewrites it on every theme change; outside AIODev the variable is unset and
-- setup() does nothing. Enable it with:
--   if vim.env.AIODEV_CLI then vim.opt.rtp:append(vim.fs.dirname(vim.env.AIODEV_CLI) .. "/nvim") require("aiodev_theme").setup() end
local M = {}

local uv = vim.uv or vim.loop
local DEBOUNCE_MS = 100

local state = { path = nil, text = nil, record = nil, watcher = nil, timer = nil }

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

-- The named colours the generated colorscheme draws with, from the last record; nil before one.
-- lualine's `aiodev` theme reads them.
function M.colors()
  return state.record and require("aiodev_theme.colors").from_record(state.record.colors)
end

-- The colorscheme generated from the theme, applied by `:colorscheme aiodev`: Neovim's interface in
-- the colours of AIODev's own (tab bar, pane borders, popups, selection, Markdown), code in the
-- terminal palette's hues, and the groups of popular plugins.
function M.generate()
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

local function apply(record)
  local neovim = type(record.neovim) == "table" and record.neovim or nil
  vim.o.termguicolors = true
  vim.o.background = neovim and neovim.background or (record.light and "light" or "dark")
  if neovim and neovim.colorscheme and pcall(vim.cmd.colorscheme, neovim.colorscheme) then
    return
  end
  vim.cmd.colorscheme("aiodev")
end

local function reload()
  local text = read_file(state.path)
  if not text or text == state.text then
    return
  end
  local record = decode(text)
  if not record then
    return
  end
  state.text, state.record = text, record
  apply(record)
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

-- Applies the theme AIODev wrote and follows it. The theme's Neovim colorscheme is used when it is
-- installed, and otherwise one generated from its palette. Does nothing outside AIODev.
function M.setup()
  local path = vim.env.AIODEV_THEME_FILE
  if not path or path == "" or state.path then
    return
  end
  state.path = path
  local group = vim.api.nvim_create_augroup("aiodev_theme", { clear = true })
  vim.api.nvim_create_autocmd("FocusGained", { group = group, callback = reload })
  if vim.v.vim_did_enter == 1 then
    reload()
  else
    vim.api.nvim_create_autocmd("VimEnter", { group = group, once = true, callback = reload })
  end
  watch(path)
end

return M
