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
function Set-Style([string] $Style) {
    Set-Option interface.style $Style
    Invoke-Aio command settings.reload | Out-Null
    Invoke-Aio expect state "glass.style=$Style"
}
Invoke-Aio launch --fresh --size 150x46 | Out-Null
try {
    Invoke-Aio expect state glass.style=opaque
    Set-Style desktop
    Invoke-Aio wallpaper gradient 1920 1080 fill | Out-Null
    Invoke-Aio wait frame | Out-Null
    Invoke-Aio expect state glass.backdrop=image
    Shot desktop-default

    # A split with a second shell over the wallpaper.
    Invoke-Aio command pane.split_right | Out-Null
    Invoke-Aio wait text 'PS ' | Out-Null
    Invoke-Aio run 'Write-Output GLASS_SPLIT' | Out-Null
    Invoke-Aio expect text GLASS_SPLIT
    Shot desktop-split

    # The everything palette and its selections.
    Invoke-Aio key Ctrl+Shift+P | Out-Null
    Invoke-Aio expect state palette.open=true
    Invoke-Aio expect state palette.mode=all
    Shot desktop-palette
    Invoke-Aio key Esc | Out-Null

    # The Activity panel is on by default, so the shot shows the dock as it opens over glass.
    Invoke-Aio expect state activity.panel=true
    Shot desktop-activity

    # Settings filtered to the Interface group's appearance rows, where the glass style lives.
    Invoke-Aio key 'Ctrl+,' | Out-Null
    Invoke-Aio expect state settings.active=true
    Invoke-Aio type 'interface.'
    Invoke-Aio expect state settings.filter=interface.
    Shot desktop-settings
    Invoke-Aio command settings.open | Out-Null
    Invoke-Aio command tab.close | Out-Null

    # Aurora tinting, then fully frosted glass, then a light theme.
    Set-Option interface.glass_accent aurora
    Invoke-Aio command settings.reload | Out-Null
    Invoke-Aio expect state glass.accent=aurora
    Invoke-Aio key Ctrl+Shift+P | Out-Null
    Invoke-Aio type glass
    Shot desktop-accent-aurora
    Invoke-Aio key Esc | Out-Null

    Set-Option interface.glass_frost 100
    Invoke-Aio command settings.reload | Out-Null
    Invoke-Aio expect state glass.frost=100
    Invoke-Aio key Ctrl+Shift+P | Out-Null
    Invoke-Aio type glass
    Shot desktop-frost-100
    Invoke-Aio key Esc | Out-Null

    Set-Option interface.glass_frost 35
    Set-Option theme.name studio-light
    Invoke-Aio command settings.reload | Out-Null
    Invoke-Aio expect state glass.frost=35
    Invoke-Aio expect state theme.name=studio-light
    Shot desktop-light

    # A desktop colour alone is a solid backdrop, and Opaque restores today's rendering.
    Invoke-Aio wallpaper solid '#204060' | Out-Null
    Invoke-Aio wait frame | Out-Null
    Invoke-Aio expect state glass.backdrop=solid
    Set-Style opaque
    Shot opaque-default
    Write-Output 'PASS glass state, simulated wallpaper backdrops, and the WORK-717 evidence set'
} finally {
    & $ctl --name $name stop | Write-Output
}
