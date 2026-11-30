-- Specification of nvim/lua/aiodev_theme.lua for a Neovim that selects `aiodev` in its init file, as
-- the documented init.lua line does. Run by tests/live/nvim_theme.ps1 like aiodev_theme_spec.lua.
-- Plugins such as lualine recolour on the ColorScheme event, so the colorscheme the plugin runs from its
-- VimEnter and FocusGained handlers must fire it.
local root = vim.fs.normalize(vim.env.SPEC_DIR) .. "/startup"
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

local function record(id, colorscheme)
  local palette = {}
  for i = 0, 15 do
    palette[#palette + 1] = string.format("#%02x%02x%02x", 16 * i, 255 - 16 * i, 128)
  end
  return vim.json.encode({
    version = 2,
    generation = 1,
    theme = id,
    name = id,
    light = false,
    colors = {
      foreground = "#d0d0d0",
      background = "#101010",
      cursor = "#ff8800",
      cursor_text = "#000000",
      selection_background = "#334455",
      selection = "#0088ff40",
      window = "#0a0a0a",
      tab_bar = "#0a0a0a",
      pane_border = "#d0d0d080",
      diff_added = "#00ff0026",
      markdown_h1_text = "#123456",
      search_foreground = "#000000",
      search_background = "#ffee00",
      search_selected_background = "#ff8800",
      surface = "#202020",
      muted = "#808080",
      faint = "#707070",
      accent = "#0088ff",
      success = "#00aa00",
      warning = "#aaaa00",
      danger = "#aa0000",
      info = "#0000aa",
      palette = palette,
    },
    neovim = colorscheme and { plugin = "owner/" .. colorscheme, colorscheme = colorscheme, background = "dark" } or nil,
  })
end

local function publish(text)
  write_file(record_path .. ".tmp", text)
  for _ = 1, 20 do
    if vim.uv.fs_rename(record_path .. ".tmp", record_path) then
      return
    end
    vim.wait(10)
  end
  error("could not replace " .. record_path)
end

vim.fn.mkdir(root .. "/community/colors", "p")
write_file(root .. "/community/colors/tokyonight-storm.lua",
  'vim.cmd("highlight clear") vim.o.background = "dark" vim.g.colors_name = "tokyonight-storm"')
vim.opt.rtp:prepend(root .. "/community")
vim.opt.rtp:append(plugin)

-- Stands in for lualine: records each ColorScheme event it sees.
local seen = {}
vim.api.nvim_create_autocmd("ColorScheme", {
  callback = function(args)
    seen[#seen + 1] = args.match
  end,
})

local ok, err = pcall(function()
  vim.env.AIODEV_THEME_FILE = record_path
  publish(record("storm", "tokyonight-storm"))
  require("aiodev_theme").setup()
  vim.cmd.colorscheme("aiodev")
end)
if not ok then
  io.stdout:write("ERROR " .. tostring(err) .. "\n")
  vim.cmd("cquit 2")
end

vim.api.nvim_create_autocmd("VimEnter", {
  once = true,
  callback = vim.schedule_wrap(function()
    local ran, failure = xpcall(function()
      check("VimEnter applies the theme's colorscheme", vim.g.colors_name == "tokyonight-storm", vim.g.colors_name)
      check("VimEnter's colorscheme reaches ColorScheme listeners", vim.tbl_contains(seen, "tokyonight-storm"),
        table.concat(seen, ","))

      seen = {}
      -- Before the watcher's debounce runs, so the FocusGained handler is the one that applies it.
      publish(record("generated"))
      vim.api.nvim_exec_autocmds("FocusGained", {})
      check("FocusGained applies the changed theme", vim.g.colors_name == "aiodev", vim.g.colors_name)
      check("FocusGained's colorscheme reaches ColorScheme listeners", vim.tbl_contains(seen, "aiodev"),
        table.concat(seen, ","))
    end, debug.traceback)
    if not ran then
      io.stdout:write("ERROR " .. tostring(failure) .. "\n")
      failures = failures + 1
    end
    io.stdout:write(failures == 0 and "ALL PASS\n" or string.format("%d FAILED\n", failures))
    io.stdout:flush()
    vim.cmd("cquit " .. failures)
  end),
})
