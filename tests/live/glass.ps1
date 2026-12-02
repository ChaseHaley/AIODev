[CmdletBinding()]
param()
$ErrorActionPreference = 'Stop'
$repo = Split-Path (Split-Path $PSScriptRoot -Parent) -Parent
$ctl = Join-Path $repo 'build/aioctl.exe'
$name = 'glass'
$data = Join-Path $repo "build/verify/$name"
$path = Join-Path $data 'settings.ini'
$evidence = Join-Path $repo 'build/evidence/WORK-717'
New-Item -ItemType Directory -Force $evidence | Out-Null
Get-ChildItem -Path $evidence -Filter '*.png' -File | Remove-Item -Force
function Invoke-Aio {
    $result = & $ctl --name $name @args
    if ($LASTEXITCODE -ne 0) { throw "aioctl $($args -join ' '): $result" }
    $result | Write-Output
}
function Set-Option([string] $Key, [string] $Value) {
    $text = [IO.File]::ReadAllText($path)
    $pattern = '(?m)^' + [regex]::Escape($Key) + '\s*=.*$'
    if ($text -match $pattern) { $text = [regex]::Replace($text, $pattern, "$Key = $Value") }
    else { $text += "
$Key = $Value
" }
    [IO.File]::WriteAllText($path, $text)
}
# The offscreen capture other headless journeys use; glass renders in the last built frame. capture is
# gated until the window has drawn its latest state, while every wait form reads the focused terminal,
# which a focused Settings pane does not supply, so capture alone works in every state this journey
# captures.
function Shot([string] $Label) {
    Invoke-Aio capture --out (Join-Path $evidence "$Label.png") | Out-Null
    Write-Output "capture $Label.png"
}
Invoke-Aio launch --fresh --size 150x46 | Out-Null
try {
    # The default theme is opaque, whatever it is.
    Invoke-Aio expect state glass.on=false

    # A built-in glass theme: its colours, frosted over the desktop wallpaper.
    Set-Option theme.name studio-glass
    Invoke-Aio command settings.reload | Out-Null
    Invoke-Aio expect state theme.name=studio-glass
    Invoke-Aio expect state glass.on=true
    Invoke-Aio expect state glass.frost=35
    Invoke-Aio expect state glass.brightness=55
    Invoke-Aio expect state glass.softness=100
    Invoke-Aio wallpaper gradient 1920 1080 fill | Out-Null
    Invoke-Aio wait frame | Out-Null
    Invoke-Aio expect state glass.backdrop=image
    Shot glass-default

    # A split with a second shell over the wallpaper.
    Invoke-Aio command pane.split_right | Out-Null
    Invoke-Aio wait text 'PS ' | Out-Null
    Invoke-Aio run 'Write-Output GLASS_SPLIT' | Out-Null
    Invoke-Aio expect text GLASS_SPLIT
    Shot glass-split

    # The everything palette and its selections.
    Invoke-Aio key Ctrl+Shift+P | Out-Null
    Invoke-Aio expect state palette.open=true
    Invoke-Aio expect state palette.mode=all
    Shot glass-palette
    Invoke-Aio key Esc | Out-Null

    # Settings on the Colors section, where a glass theme's levels live.
    Invoke-Aio key 'Ctrl+,' | Out-Null
    Invoke-Aio expect state settings.active=true
    Invoke-Aio command settings.customize_colors | Out-Null
    Invoke-Aio expect state settings.section=Colors
    Shot glass-settings-colors
    Invoke-Aio command tab.close | Out-Null

    # A frosted menu, the tab menu, over the wallpaper.
    Invoke-Aio command tab.context_menu | Out-Null
    Invoke-Aio expect state tab_menu.open=true
    Shot glass-menu
    Invoke-Aio key Esc | Out-Null
    Invoke-Aio expect state tab_menu.open=false

    # A custom glass theme based on a built-in dark theme, with its own frost level.
    Set-Option theme.custom.mine.base 'tokyonight-night'
    Set-Option theme.custom.mine.glass true
    Set-Option theme.custom.mine.glass_frost 60
    Set-Option theme.name mine
    Invoke-Aio command settings.reload | Out-Null
    Invoke-Aio expect state theme.name=mine
    Invoke-Aio expect state glass.on=true
    Invoke-Aio expect state glass.frost=60
    Shot glass-custom-tokyonight

    # A custom glass theme based on a light theme.
    Set-Option theme.custom.paper.base 'studio-light'
    Set-Option theme.custom.paper.glass true
    Set-Option theme.name paper
    Invoke-Aio command settings.reload | Out-Null
    Invoke-Aio expect state theme.name=paper
    Invoke-Aio expect state glass.on=true
    Shot glass-light

    # A desktop colour alone is a solid backdrop.
    Invoke-Aio wallpaper solid '#204060' | Out-Null
    Invoke-Aio wait frame | Out-Null
    Invoke-Aio expect state glass.backdrop=solid

    # A non-glass theme restores today's opaque rendering on the same backdrop.
    Set-Option theme.name studio-dark
    Invoke-Aio command settings.reload | Out-Null
    Invoke-Aio expect state theme.name=studio-dark
    Invoke-Aio expect state glass.on=false
    Shot opaque-default
    Write-Output 'PASS theme glass state, built-in and custom glass themes, and the WORK-717 evidence set'
} finally {
    & $ctl --name $name stop | Write-Output
}
