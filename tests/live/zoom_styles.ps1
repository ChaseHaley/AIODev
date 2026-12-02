[CmdletBinding()]
param()

# Zoom in tab areas (WORK-710), driven by mouse clicks. Under Zoom buttons (pane.zoom_style buttons, the
# default) a place's strip has a Zoom button that zooms the place and unzooms it on its next click, and the
# pane header's Zoom shows the pane alone and unzooms on its next click. Under Double press the strip has no
# button, the header's Zoom zooms the place and its next click unzooms, and a quick second press shows the
# pane alone; quick pairs go as two pane.zoom commands, the button's own command, back to back. Captures of
# the strip's button at rest, hovered and zoomed, in a dark and a light theme, at 100% and 150% scale, go to
# build/evidence/WORK-710.
$ErrorActionPreference = 'Stop'
$repo = Split-Path (Split-Path $PSScriptRoot -Parent) -Parent
$ctl = Join-Path $repo 'build/aioctl.exe'
$name = 'zoom-styles'
$data = Join-Path $repo "build/verify/$name"
$captures = Join-Path $repo 'build/evidence/WORK-710'
New-Item -ItemType Directory -Force -Path $captures | Out-Null

function Aio {
    $result = & $ctl --name $name @args
    if ($LASTEXITCODE -ne 0) { throw "aioctl $($args -join ' '): $result" }
    return $result
}

function State {
    $s = @{}
    foreach ($line in (Aio state)) {
        $pair = $line -split '=', 2
        $s[$pair[0]] = $pair[1].Trim('"')
    }
    return $s
}

function Check([bool] $Condition, [string] $Label) {
    if (-not $Condition) { throw "FAIL $Label" }
    Write-Output "PASS $Label"
}

function Rect([string] $Value) { return @($Value -split ',' | ForEach-Object { [double]$_ }) }

# Whether a rect state key names a rect with room in it.
function Has-Rect($s, [string] $Key) {
    return $s.ContainsKey($Key) -and (Rect $s[$Key])[2] -gt 0
}

# The middle of a rect state key, as an x,y pixel position.
function Point($s, [string] $Key) {
    if (-not (Has-Rect $s $Key)) { throw "state lacks $Key" }
    $r = Rect $s[$Key]
    return "$([int]($r[0] + $r[2] / 2)),$([int]($r[1] + $r[3] / 2))"
}

function Shot([string] $Label) {
    Aio wait idle | Out-Null
    Start-Sleep -Milliseconds 200
    Aio capture --out (Join-Path $captures "$Label.png") | Out-Null
}

function Set-Setting([string] $Key, [string] $Value) {
    $settings = Join-Path $data 'settings.ini'
    $text = [IO.File]::ReadAllText($settings)
    $text = [regex]::Replace($text, "(?m)^$([regex]::Escape($Key))\s*=.*\r?\n?", '')
    [IO.File]::WriteAllText($settings, $text.TrimEnd() + "`n$Key = $Value`n")
    Aio command settings.reload | Out-Null
    Aio wait idle | Out-Null
}

# Two Zoom presses within the double click's time. The first press lands before its command returns, so the
# second command's round trip bounds the gap between them.
function Quick-Pair {
    Aio command pane.zoom | Out-Null
    $clock = [Diagnostics.Stopwatch]::StartNew()
    Aio command pane.zoom | Out-Null
    $clock.Stop()
    if ($clock.ElapsedMilliseconds -ge 500) { throw "the second press took $($clock.ElapsedMilliseconds) ms" }
}

function Journey([int] $Dpi) {
    $tag = if ($Dpi -eq 96) { '100' } else { '150' }
    Aio launch --fresh --size 180x40 | Out-Null
    try {
        Aio dpi $Dpi | Out-Null
        Aio focus in | Out-Null
        Aio wait text 'PS ' | Out-Null
        if ((State)['tabs.orientation'] -ne 'horizontal') { Aio command view.tabs_orientation | Out-Null }

        # A pane beside a place of two tabs.
        Aio command pane.split_right | Out-Null
        Aio wait text 'PS ' | Out-Null
        Aio command pane.add_tab | Out-Null
        Aio wait text 'PS ' | Out-Null
        $s = State
        $pane = $s['panes.focused']
        Check ($s['places.count'] -eq '1' -and (Has-Rect $s 'place.1.zoom')) "$tag the strip has a Zoom button"
        $strip, $zoom, $add = (Rect $s['place.1.strip']), (Rect $s['place.1.zoom']), (Rect $s['place.1.add'])
        Check ($zoom[0] + $zoom[2] -eq $strip[0] + $strip[2] -and $add[0] + $add[2] -lt $zoom[0]) `
            "$tag the button ends the strip, after +"
        Shot "$tag-strip"
        Aio mouse move (Point $s 'place.1.zoom') --px | Out-Null
        Check ((State)['pointer.shape'] -eq 'hand') "$tag the hand on the strip's Zoom"
        Shot "$tag-strip-hover"

        Aio mouse click (Point $s 'place.1.zoom') --px | Out-Null
        $s = State
        Check ($s['window.pane_view'] -eq 'Zoom' -and $s['panes.count'] -eq '1' -and $s['places.count'] -eq '1') `
            "$tag the strip's Zoom zooms the tab area"
        Shot "$tag-tab-area-zoomed"
        Aio mouse click (Point $s 'place.1.zoom') --px | Out-Null
        $s = State
        Check ($s['window.pane_view'] -eq 'Split' -and $s['panes.count'] -eq '2') "$tag its next click unzooms"

        Aio mouse click (Point $s "pane.$pane.button.Zoom") --px | Out-Null
        $s = State
        Check ($s['window.pane_view'] -eq 'Zoom_Pane' -and $s['places.count'] -eq '0') `
            "$tag the header's Zoom shows the pane alone"
        Aio mouse click (Point $s "pane.$pane.button.Zoom") --px | Out-Null
        Check ((State)['window.pane_view'] -eq 'Split') "$tag its next click unzooms"

        Set-Setting 'theme.name' 'studio-light'
        $s = State
        Aio mouse move (Point $s 'place.1.zoom') --px | Out-Null
        Shot "$tag-strip-hover-light"

        # Double press: no strip button; one click zooms the tab area, the next unzooms, a double click
        # shows the pane alone.
        Set-Setting 'pane.zoom_style' 'double_press'
        $s = State
        Check (-not (Has-Rect $s 'place.1.zoom')) "$tag double press: the strip has no Zoom button"
        $button = Point $s "pane.$pane.button.Zoom"
        Aio mouse click $button --px | Out-Null
        $s = State
        Check ($s['window.pane_view'] -eq 'Zoom' -and $s['places.count'] -eq '1') "$tag a click zooms the tab area"
        Start-Sleep -Milliseconds 700
        $button = Point $s "pane.$pane.button.Zoom"
        Aio mouse click $button --px | Out-Null
        $s = State
        Check ($s['window.pane_view'] -eq 'Split') "$tag a slow second click unzooms"

        # A state read between two clicks can outlast the double click's time on a busy machine, so quick
        # pairs are two commands with nothing between them.
        Start-Sleep -Milliseconds 700
        Quick-Pair
        $s = State
        Check ($s['window.pane_view'] -eq 'Zoom_Pane' -and $s['places.count'] -eq '0') `
            "$tag a quick second press shows the pane alone"
        # Pressed by mistake: a quick press unzooms the pane, and a quick press after it zooms the tab area,
        # not the pane again.
        Quick-Pair
        $s = State
        Check ($s['window.pane_view'] -eq 'Zoom' -and $s['places.count'] -eq '1') `
            "$tag quick presses after it unzoom, then zoom the tab area"
        Start-Sleep -Milliseconds 700
        Aio mouse click (Point $s "pane.$pane.button.Zoom") --px | Out-Null
        Check ((State)['window.pane_view'] -eq 'Split') "$tag the next click unzooms"
    } finally { & $ctl --name $name stop | Out-Null }
}

Journey 96
Journey 144
