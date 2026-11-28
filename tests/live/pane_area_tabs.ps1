[CmdletBinding()]
param()

# Tabs of a place (WORK-684, D-112), driven by mouse events: Add tab on a pane, the tab strip and its plate,
# a tab holding a split, switching tabs, reordering along the strip, joining a place by dropping a pane on
# its strip, the overflow list, taking a tab out, and closing tabs with x and the middle button. Captures of
# each state, focused and not, in a dark and a light theme, at 100% and 150% scale go to
# build/evidence/WORK-684 with a d112- prefix.
$ErrorActionPreference = 'Stop'
$repo = Split-Path (Split-Path $PSScriptRoot -Parent) -Parent
$ctl = Join-Path $repo 'build/aioctl.exe'
$name = 'pane-area-tabs'
$data = Join-Path $repo "build/verify/$name"
$captures = Join-Path $repo 'build/evidence/WORK-684'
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

# The middle of a rect state key, as an x,y pixel position, nudged right by `Dx`.
function Point($s, [string] $Key, [double] $Dx = 0) {
    if (-not $s.ContainsKey($Key)) { throw "state lacks $Key" }
    $r = Rect $s[$Key]
    return "$([int]($r[0] + $r[2] / 2 + $Dx)),$([int]($r[1] + $r[3] / 2))"
}

function Shot([string] $Label) {
    Aio wait idle | Out-Null
    Start-Sleep -Milliseconds 200
    Aio capture --out (Join-Path $captures "$Label.png") | Out-Null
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

function Journey([int] $Dpi) {
    $tag = if ($Dpi -eq 96) { 'd112-100' } else { 'd112-150' }
    Aio launch --fresh --size 180x40 | Out-Null
    try {
        Aio dpi $Dpi | Out-Null
        Aio wait text 'PS ' | Out-Null
        Shot "$tag-single-add-tab"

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
        Shot "$tag-two-tabs-focused"

        # Split down inside the shown tab: the tab holds two panes, the strip still two tabs.
        Aio command pane.split_down | Out-Null
        Aio wait text 'PS ' | Out-Null
        $s = State
        $lower = $s['panes.focused']
        Check ($s['place.1.tabs'] -eq '2' -and $s['panes.count'] -eq '3') "$tag a split stays inside its tab"
        Shot "$tag-split-tab-focused"

        # The first tab swaps the whole arrangement for its one pane; the second brings both back, focusing
        # the pane last focused in it.
        Aio mouse click (Point $s 'place.1.tab.1.rect' -12) --px | Out-Null
        $s = State
        Check ($s['place.1.shown'] -eq '0' -and $s['panes.count'] -eq '2') "$tag the first tab shows alone"
        Check ($s['panes.focused'] -eq $s['place.1.tab.1.pane']) "$tag clicking a tab focuses it"
        Shot "$tag-first-tab"
        Aio mouse click (Point $s 'place.1.tab.2.rect' -12) --px | Out-Null
        $s = State
        Check ($s['panes.count'] -eq '3' -and $s['panes.focused'] -eq $lower) "$tag a tab keeps its focused pane"
        Aio mouse click (Point $s "pane.$($left[0]).rect") --px | Out-Null
        Shot "$tag-split-tab-unfocused"

        # Hover, then + twice for four tabs.
        $s = State
        Aio mouse move (Point $s 'place.1.tab.1.rect' -12) --px | Out-Null
        Check ((State)['places.hover'] -eq '1:1') "$tag hovering a tab"
        Shot "$tag-hover"
        Aio mouse click (Point $s 'place.1.add') --px | Out-Null
        Aio wait text 'PS ' | Out-Null
        $s = State
        Aio mouse click (Point $s 'place.1.add') --px | Out-Null
        Aio wait text 'PS ' | Out-Null
        $s = State
        Check ($s['place.1.tabs'] -eq '4' -and $s['place.1.shown'] -eq '3') "$tag + adds tabs at the end"
        Shot "$tag-four-tabs-focused"

        # Dragging the first tab along the strip opens a gap where it would go, and it lands there.
        $dragged = $s['place.1.tab.1.pane']
        Aio mouse down (Point $s 'place.1.tab.1.rect' -12) --px | Out-Null
        # Left of the third slot's middle: with the moved tab out of the strip, that is the third place.
        $to = Point $s 'place.1.tab.3.rect' -10
        Aio mouse move $to --px | Out-Null
        $s = State
        Check ($s['panes.drop.place'] -eq 'reorder') "$tag dragging along the strip reorders"
        Shot "$tag-reorder-gap"
        Aio mouse up $to --px | Out-Null
        $s = State
        Check ($s['place.1.tab.3.pane'] -eq $dragged -and $s['panes.drop.place'] -eq 'none') `
            "$tag the tab lands in its gap"

        # The left pane dropped on the strip joins the place as a tab, at the pointer.
        Aio mouse down (Title-Point $s $left[0]) --px | Out-Null
        $to = Point $s 'place.1.tab.2.rect'
        Aio mouse move $to --px | Out-Null
        $s = State
        Check ($s['panes.drop.place'] -eq 'join' -and $s['panes.drop.shown'] -eq 'true') "$tag a strip takes a pane"
        Shot "$tag-join-ghost"
        Aio mouse up $to --px | Out-Null
        $s = State
        Check ($s['panes.count'] -eq '1' -and $s['place.1.tabs'] -eq '5') "$tag the joined pane becomes a tab"

        # A keyboard move takes the shown tab's pane out beside the place, halving it. Past the tabs a half
        # fits, the rest go into the overflow list, which shows them all.
        Aio command pane.move_left | Out-Null
        $s = State
        Check ($s['panes.count'] -eq '2' -and $s['place.1.tabs'] -eq '4') "$tag a keyboard move leaves the place"
        $outside = $s['panes.focused']
        Aio mouse click (Point $s 'place.1.plate') --px | Out-Null
        $s = State
        $total = 4
        while ((Rect $s['place.1.overflow'])[2] -eq 0 -and $total -lt 16) {
            Aio mouse click (Point $s 'place.1.add') --px | Out-Null
            Aio wait text 'PS ' | Out-Null
            $total += 1
            $s = State
        }
        Check ((Rect $s['place.1.overflow'])[2] -gt 0) "$tag the overflow shows past $total tabs"
        Check ([int]$s['place.1.visible'] -lt $total) "$tag some tabs collapse into it"
        Shot "$tag-overflow"
        Aio mouse click (Point $s 'place.1.overflow') --px | Out-Null
        $s = State
        Check ($s['profile_menu.open'] -eq 'true' -and $s['profile_menu.count'] -eq "$total") `
            "$tag the overflow lists every tab"
        Shot "$tag-overflow-list"
        Aio key Esc | Out-Null
        Check ((State)['profile_menu.open'] -ne 'true') "$tag Esc closes the overflow list"

        # A tab dragged from the strip onto the bottom of the pane outside the place goes beside that pane,
        # taking its pane out of the strip; pressing it showed it, and the place shows the next tab.
        $s = State
        $panes = [int]$s['panes.count']
        $tabs = [int]$s['place.1.tabs']
        $from = Point $s 'place.1.tab.1.rect' -12
        $r = Rect $s["pane.$outside.rect"]
        $to = "$([int]($r[0] + $r[2] / 2)),$([int]($r[1] + $r[3] - 60))"
        Aio mouse down $from --px | Out-Null
        Aio mouse move $to --px | Out-Null
        $s = State
        Check ($s['panes.drop.place'] -eq 'beside' -and $s['panes.drag.span'] -eq 'tab') `
            "$tag a tab carried over a pane goes beside it"
        Shot "$tag-tab-out-ghost"
        Aio mouse up $to --px | Out-Null
        $s = State
        Check ([int]$s['panes.count'] -eq $panes + 1 -and [int]$s['place.1.tabs'] -eq $tabs - 1) `
            "$tag a tab taken out goes beside the pane"

        # The middle button and x each close a tab of one idle pane without asking: the last tabs are shells
        # + added.
        $sessions = [int]$s['sessions.count']
        $last = $s['place.1.visible']
        Aio mouse click (Point $s "place.1.tab.$last.rect" -12) --button middle --px | Out-Null
        $s = State
        Check ([int]$s['sessions.count'] -eq $sessions - 1 -and $s['confirm.open'] -ne 'true') `
            "$tag middle-clicking a tab closes it"
        $last = $s['place.1.visible']
        Aio mouse move (Point $s "place.1.tab.$last.rect") --px | Out-Null
        Aio mouse click (Point $s "place.1.tab.$last.close") --px | Out-Null
        Check ([int](State)['sessions.count'] -eq $sessions - 2) "$tag a tab's x closes it"

        Set-Theme 'studio-light'
        Shot "$tag-light"
    } finally { & $ctl --name $name stop | Out-Null }
}

Journey 96
Journey 144
