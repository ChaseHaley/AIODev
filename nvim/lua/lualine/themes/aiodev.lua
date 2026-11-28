-- lualine.nvim's theme for the generated colorscheme, which lualine's `auto` theme picks by the
-- colorscheme's name. lualine reads this file again on every colorscheme change, so it follows the
-- active AIODev theme.
local c = require("aiodev_theme").colors()
if not c then
  return nil
end

local function mode(color, text)
  return { a = { fg = text, bg = color, gui = "bold" }, b = { fg = color, bg = c.bg_highlight } }
end

return {
  normal = {
    a = { fg = c.accent_text, bg = c.mode.normal, gui = "bold" },
    b = { fg = c.mode.normal, bg = c.bg_highlight },
    c = { fg = c.tab_active, bg = c.bg_statusline },
  },
  insert = mode(c.mode.insert, c.bg),
  visual = mode(c.mode.visual, c.bg),
  replace = mode(c.mode.replace, c.bg),
  command = mode(c.mode.command, c.bg),
  terminal = mode(c.mode.terminal, c.bg),
  inactive = {
    a = { fg = c.tab, bg = c.bg_statusline },
    b = { fg = c.tab, bg = c.bg_statusline },
    c = { fg = c.tab, bg = c.bg_statusline },
  },
}
