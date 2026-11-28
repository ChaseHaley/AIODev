-- Every group the generated colorscheme sets, from the palette `aiodev_theme.colors` derives.
return function(c)
  local groups = {}
  for _, section in ipairs({ "editor", "syntax", "plugins" }) do
    for name, spec in pairs(require("aiodev_theme.groups." .. section)(c)) do
      groups[name] = spec
    end
  end
  return groups
end
