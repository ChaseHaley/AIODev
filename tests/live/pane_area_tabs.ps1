[CmdletBinding()]
param()

# Tabs of a place (WORK-684, D-112), driven by mouse events. A place's strip is the title bar's tab strip:
# Add tab on a pane, the strip and its plate, a tab holding a split, switching tabs, hover beside an app
# tab's, moving a tab along the strip live, Ctrl marks and the tab menu, joining a place by dropping a pane
# on its strip, taking a tab out, and closing tabs with x and the middle button. Captures of each state, in a
# dark and a light theme, at 100% and 150% scale, with the window focused, go to build/evidence/WORK-684 with
# a unified- prefix.
$ErrorActionPreference = 'Stop'
$repo = Split-Path (Split-Path $PSScriptRoot -Parent) -Parent
$ctl = Join-Path $repo 'build/aioctl.exe'
$name = 'pane-area-tabs'
$data = Join-Path $repo "build/verify/$name"
$captures = Join-Path $repo 'build/evidence/WORK-684'
New-Item -ItemType Directory -Force -Path $captures | Out-Null
Add-Type -AssemblyName System.Drawing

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

# The middle of a rect state key, as an x,y pixel position, nudged right by `Dx`.
function Point($s, [string] $Key, [double] $Dx = 0) {
    if (-not $s.ContainsKey($Key)) { throw "state lacks $Key" }
    $r = Rect $s[$Key]
    return "$([int]($r[0] + $r[2] / 2 + $Dx)),$([int]($r[1] + $r[3] / 2))"
}

function Shot([string] $Label) {
    Aio wait idle | Out-Null
    Start-Sleep -Milliseconds 200
    $path = Join-Path $captures "$Label.png"
    Aio capture --out $path | Out-Null
    return $path
}

# Puts the parts `Regions` (x, y, width, height) of the captures `Paths` side by side, 16 pixels apart, in
# one image: the same control of the title bar's strip and a place's, hovered in turn.
function Side-By-Side([string[]] $Paths, $Regions, [string] $Label) {
    $width = 16 * ($Paths.Count + 1)
    $height = 0
    foreach ($r in $Regions) { $width += [int]$r[2]; $height = [Math]::Max($height, [int]$r[3]) }
    $out = [System.Drawing.Bitmap]::new($width, $height + 32)
    $g = [System.Drawing.Graphics]::FromImage($out)
    $g.Clear([System.Drawing.Color]::Black)
    $x = 16
    for ($i = 0; $i -lt $Paths.Count; $i++) {
        $source = [System.Drawing.Bitmap]::FromFile($Paths[$i])
        $r = $Regions[$i]
        $from = [System.Drawing.Rectangle]::new([int]$r[0], [int]$r[1], [int]$r[2], [int]$r[3])
        $to = [System.Drawing.Rectangle]::new($x, 16, [int]$r[2], [int]$r[3])
        $g.DrawImage($source, $to, $from, [System.Drawing.GraphicsUnit]::Pixel)
        $source.Dispose()
        $x += [int]$r[2] + 16
    }
    $g.Dispose()
    $out.Save((Join-Path $captures "$Label.png"), [System.Drawing.Imaging.ImageFormat]::Png)
    $out.Dispose()
}

function Set-Theme([string] $Theme) {
    $settings = Join-Path $data 'settings.ini'
    $text = [IO.File]::ReadAllText($settings)
    $text = [regex]::Replace($text, '(?m)^theme\.name\s*=.*\r?\n?', '')
    [IO.File]::WriteAllText($settings, $text.TrimEnd() + "`ntheme.name = $Theme`n")
    Aio command settings.reload | Out-Null
    Aio wait idle | Out-Null
}

# A header's title, for a pane alone: 60 DIPs in from its left, in the middle of its header row.
function Title-Point($s, [string] $Node) {
    $r = Rect $s["pane.$Node.rect"]
    $scale = [double]$s['window.scale']
    return "$([int]($r[0] + 60 * $scale)),$([int]($r[1] + 14 * $scale))"
}

# The panes placed in the window, by node.
function Placed($s) {
    return @($s.Keys | Where-Object { $_ -match '^pane\.(\d+)\.rect$' } | ForEach-Object { ($_ -split '\.')[1] })
}

# A tab's rect widened by `Pad` pixels each side and down into the plate by `Below`, to crop it with what
# surrounds it.
function Around([string] $Value, [double] $Pad, [double] $Below) {
    $r = Rect $Value
    return @(($r[0] - $Pad), ($r[1] - $Pad), ($r[2] + 2 * $Pad), ($r[3] + $Pad + $Below))
}

function Journey([int] $Dpi) {
    $tag = if ($Dpi -eq 96) { 'unified-100' } else { 'unified-150' }
    Aio launch --fresh --size 180x40 | Out-Null
    try {
        Aio dpi $Dpi | Out-Null
        Aio focus in | Out-Null
        Aio wait text 'PS ' | Out-Null
        if ((State)['tabs.orientation'] -ne 'horizontal') { Aio command view.tabs_orientation | Out-Null }
        Shot "$tag-single-add-tab" | Out-Null

        # Add tab on the right pane makes that pane alone a place of two tabs under a strip.
        Aio command pane.split_right | Out-Null
        Aio wait text 'PS ' | Out-Null
        $s = State
        $left = @(Placed $s | Where-Object { $_ -ne $s['panes.focused'] })
        Aio command pane.add_tab | Out-Null
        Aio wait text 'PS ' | Out-Null
        $s = State
        Check ($s['places.count'] -eq '1' -and $s['place.1.tabs'] -eq '2' -and $s['place.1.shown'] -eq '1') `
            "$tag Add tab makes a place of two tabs"
        Shot "$tag-two-tabs-focused" | Out-Null

        # Split down inside the shown tab: the tab holds two panes, the strip still two tabs.
        Aio command pane.split_down | Out-Null
        Aio wait text 'PS ' | Out-Null
        $s = State
        $lower = $s['panes.focused']
        Check ($s['place.1.tabs'] -eq '2' -and $s['panes.count'] -eq '3') "$tag a split stays inside its tab"

        # The first tab swaps the whole arrangement for its one pane; the second brings both back, focusing
        # the pane last focused in it.
        Aio mouse click (Point $s 'place.1.tab.1.rect' -12) --px | Out-Null
        $s = State
        Check ($s['place.1.shown'] -eq '0' -and $s['panes.count'] -eq '2') "$tag the first tab shows alone"
        Check ($s['panes.focused'] -eq $s['place.1.tab.1.pane']) "$tag clicking a tab focuses it"
        Aio mouse click (Point $s 'place.1.tab.2.rect' -12) --px | Out-Null
        $s = State
        Check ($s['panes.count'] -eq '3' -and $s['panes.focused'] -eq $lower) "$tag a tab keeps its focused pane"

        # A pane dragged over the place lands beside the whole place, not inside its tab; with Ctrl held, at
        # the same point, it lands beside the pane under the pointer inside the shown tab.
        $ptag = $tag -replace '^unified', 'placement'
        $scale = [double]$s['window.scale']
        $place = Rect $s['place.1.rect']
        $side = "$([int]($place[0] + $place[2] - 40 * $scale)),$([int]($place[1] + $place[3] - 120 * $scale))"
        $origin = Title-Point $s $left[0]
        Aio mouse down $origin --px | Out-Null
        Aio mouse move $side --px | Out-Null
        $s = State
        Check ($s['panes.drop.place'] -eq 'beside' -and $s['panes.drop.shown'] -eq 'true' -and
            $s['panes.count'] -eq '3' -and $s['panes.drop.target'] -ne '' -and
            -not $s.ContainsKey("pane.$($s['panes.drop.target']).rect")) `
            "$tag a pane over a place goes beside the whole place"
        Shot "$ptag-beside-place" | Out-Null
        Aio mouse move $side --px --mods Ctrl | Out-Null
        $inside = State
        Shot "$ptag-ctrl-inside" | Out-Null
        Check ($inside['panes.drop.place'] -eq 'beside' -and $inside['panes.drop.shown'] -eq 'true' -and
            $inside['panes.drop.target'] -eq $lower) "$tag Ctrl lands beside the pane inside the shown tab"
        Aio mouse move $origin --px | Out-Null
        Aio mouse up $origin --px | Out-Null
        $s = State
        Check ($s['panes.count'] -eq '3' -and $s['place.1.shown'] -eq '1') "$tag the drag left the place as it was"

        # The pointer is the title bar's: the arrow on the shown tab, the hand on another.
        Aio mouse move (Point $s 'place.1.tab.2.rect' -12) --px | Out-Null
        Check ((State)['pointer.shape'] -eq 'arrow') "$tag the arrow on the shown tab"
        Aio mouse move (Point $s 'place.1.tab.1.rect' -12) --px | Out-Null
        $s = State
        Check ($s['places.hover'] -eq '1:1' -and $s['pointer.shape'] -eq 'hand') `
            "$tag the hand on another tab"

        # The title bar's tab and a place's, each hovered, cropped side by side: the same tile, the place's
        # selected tab in the plate's colour running into the plate.
        $scale = [double]$s['window.scale']
        $pad = 6 * $scale
        Aio mouse move (Point $s 'tab.1.strip_rect') --px | Out-Null
        $window = Shot "$tag-hover-app-tab"
        $windowRegion = Around $s['tab.1.strip_rect'] $pad 0
        Aio mouse move (Point $s 'place.1.tab.2.rect' -12) --px | Out-Null
        $selected = Shot "$tag-hover-place-selected"
        Aio mouse move (Point $s 'place.1.tab.1.rect' -12) --px | Out-Null
        $other = Shot "$tag-hover-place-other"
        $placeRegion = Around $s['place.1.tab.2.rect'] $pad (24 * $scale)
        $otherRegion = Around $s['place.1.tab.1.rect'] $pad (24 * $scale)
        Side-By-Side @($window, $selected, $other) @($windowRegion, $placeRegion, $otherRegion) `
            "$tag-hover-side-by-side"

        # + twice for four tabs.
        Aio mouse click (Point $s 'place.1.add') --px | Out-Null
        Aio wait text 'PS ' | Out-Null
        $s = State
        Aio mouse click (Point $s 'place.1.add') --px | Out-Null
        Aio wait text 'PS ' | Out-Null
        $s = State
        Check ($s['place.1.tabs'] -eq '4' -and $s['place.1.shown'] -eq '3') "$tag + adds tabs at the end"

        # Dragging the first tab along the strip moves it there at once, as an app tab moves, and the tab
        # holding the split becomes the first.
        $dragged = $s['place.1.tab.1.pane']
        Aio mouse down (Point $s 'place.1.tab.1.rect' -12) --px | Out-Null
        $to = Point $s 'place.1.tab.3.rect' -10
        Aio mouse move $to --px | Out-Null
        $s = State
        Check ($s['panes.drop.place'] -eq 'reorder' -and $s['place.1.tab.3.pane'] -eq $dragged) `
            "$tag a tab dragged along the strip moves live"
        Shot "$tag-reorder-mid-drag" | Out-Null
        Aio mouse up $to --px | Out-Null
        $s = State
        Check ($s['place.1.tab.3.pane'] -eq $dragged -and $s['panes.drop.place'] -eq 'none') `
            "$tag the tab stays where it was let go"

        # The second tab shown, then the split tab, now first, Ctrl-clicked: it shows, marked with the second;
        # the right button offers to close both. A plain click leaves the tab it shows marked alone.
        Aio mouse click (Point $s 'place.1.tab.2.rect' -12) --px | Out-Null
        $s = State
        Aio mouse click (Point $s 'place.1.tab.1.rect' -12) --px --mods Ctrl | Out-Null
        $s = State
        Check ($s['place.1.marked'] -eq '2' -and $s['place.1.tab.1.marked'] -eq 'true' -and
            $s['place.1.tab.2.marked'] -eq 'true' -and $s['place.1.shown'] -eq '0' -and
            $s['panes.count'] -eq '3') "$tag Ctrl marks a second tab beside the split tab shown"
        Aio mouse move (Point $s "pane.$($left[0]).rect") --px | Out-Null
        Shot "$tag-split-marked" | Out-Null
        Aio mouse click (Point $s 'place.1.tab.2.rect' -12) --px --button right | Out-Null
        $s = State
        Check ($s['tab_menu.open'] -eq 'true' -and $s['tab_menu.count'] -eq '4' -and
            $s['tab_menu.row.1.label'] -eq 'Zoom tab area' -and
            $s['tab_menu.row.4.label'] -eq 'Close 2 selected tabs') "$tag the tab menu covers the marked tabs"
        Shot "$tag-tab-menu" | Out-Null
        Aio key Esc | Out-Null
        Aio mouse click (Point $s 'place.1.tab.1.rect' -12) --px | Out-Null
        Check ((State)['place.1.marked'] -eq '1') "$tag a plain click marks the shown tab alone"

        # The left pane dropped on the strip joins the place as a tab, at the pointer.
        $s = State
        Aio mouse down (Title-Point $s $left[0]) --px | Out-Null
        $to = Point $s 'place.1.tab.2.rect'
        Aio mouse move $to --px | Out-Null
        $s = State
        Check ($s['panes.drop.place'] -eq 'join' -and $s['panes.drop.shown'] -eq 'true') "$tag a strip takes a pane"
        Shot "$tag-join-gap" | Out-Null
        Aio mouse up $to --px | Out-Null
        $s = State
        Check ($s['panes.count'] -eq '1' -and $s['place.1.tabs'] -eq '5') "$tag the joined pane becomes a tab"

        # A keyboard move takes the shown tab's pane out beside the place, halving it; the tabs share what is
        # left, with no overflow list.
        Aio command pane.move_left | Out-Null
        $s = State
        Check ($s['panes.count'] -eq '2' -and $s['place.1.tabs'] -eq '4') "$tag a keyboard move leaves the place"
        $outside = $s['panes.focused']
        Aio mouse click (Point $s 'place.1.plate') --px | Out-Null

        # The second tab, a shell + added, dragged from the strip onto the bottom of the pane outside the
        # place goes beside that pane, taking its pane out of the strip; pressing it showed it, and the place
        # shows the next tab, another shell.
        $s = State
        $tabs = [int]$s['place.1.tabs']
        $from = Point $s 'place.1.tab.2.rect' -12
        $r = Rect $s["pane.$outside.rect"]
        $to = "$([int]($r[0] + $r[2] / 2)),$([int]($r[1] + $r[3] - 60))"
        Aio mouse down $from --px | Out-Null
        $panes = [int](State)['panes.count']
        Aio mouse move $to --px | Out-Null
        $s = State
        Check ($s['panes.drop.place'] -eq 'beside' -and $s['panes.drag.span'] -eq 'tab') `
            "$tag a tab carried over a pane goes beside it"
        Shot "$tag-tab-out-ghost" | Out-Null
        Aio mouse up $to --px | Out-Null
        $s = State
        Check ([int]$s['panes.count'] -eq $panes + 1 -and [int]$s['place.1.tabs'] -eq $tabs - 1) `
            "$tag a tab taken out goes beside the pane"

        # The light theme, a tab hovered beside the shown one.
        Set-Theme 'studio-light'
        Aio mouse move (Point $s 'place.1.tab.2.rect' -12) --px | Out-Null
        Shot "$tag-light" | Out-Null

        # The middle button and x each close a tab of one idle pane without asking: the last tabs are shells
        # + added.
        $sessions = [int]$s['sessions.count']
        $last = $s['place.1.tabs']
        Aio mouse click (Point $s "place.1.tab.$last.rect" -12) --button middle --px | Out-Null
        $s = State
        Check ([int]$s['sessions.count'] -eq $sessions - 1 -and $s['confirm.open'] -ne 'true') `
            "$tag middle-clicking a tab closes it"
        $last = $s['place.1.tabs']
        Aio mouse move (Point $s "place.1.tab.$last.rect") --px | Out-Null
        Aio mouse click (Point $s "place.1.tab.$last.close") --px | Out-Null
        Check ([int](State)['sessions.count'] -eq $sessions - 2) "$tag a tab's x closes it"
    } finally { & $ctl --name $name stop | Out-Null }
}

Journey 96
Journey 144
