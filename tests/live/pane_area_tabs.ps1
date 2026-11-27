[CmdletBinding()]
param()

# Tabs in a pane's place (WORK-684, D-110), driven by mouse events: Add tab, the tab row, showing and
# closing tabs, reordering along the row, joining a place by dropping a pane on its header, the overflow
# chevron and taking a tab out. Captures of each state, focused and not, in a dark and a light theme, at 100%
# and 150% scale go to build/evidence/WORK-684.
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

# The placed pane whose header shows tabs, by node.
function Tabbed($s) {
    foreach ($key in $s.Keys) { if ($key -match '^pane\.(\d+)\.tab_visible$') { return $Matches[1] } }
    throw 'no header shows tabs'
}

# A header's title, for a pane alone: 60 DIPs in from its left, in the middle of its header row.
function Title-Point($s, [string] $Node) {
    $r = Rect $s["pane.$Node.rect"]
    $scale = [double]$s['window.scale']
    return "$([int]($r[0] + 60 * $scale)),$([int]($r[1] + 14 * $scale))"
}

function Journey([int] $Dpi) {
    $tag = if ($Dpi -eq 96) { '100' } else { '150' }
    Aio launch --fresh --size 180x40 | Out-Null
    try {
        Aio dpi $Dpi | Out-Null
        Aio wait text 'PS ' | Out-Null
        Shot "$tag-single-add-tab"

        # Add tab beside the splits turns the header into a row of two tabs.
        Aio command pane.split_right | Out-Null
        Aio wait text 'PS ' | Out-Null
        Aio command pane.add_tab | Out-Null
        Aio wait text 'PS ' | Out-Null
        $s = State
        $stack = Tabbed $s
        Check ($s["pane.$stack.tabs"] -eq '2' -and $s["pane.$stack.tab_visible"] -eq '2') "$tag Add tab shows two tabs"
        Check ($s["pane.$stack.tab.2.pane"] -eq $stack) "$tag the new tab shows"
        Shot "$tag-two-tabs-focused"
        $other = @($s.Keys | Where-Object { $_ -match '^pane\.(\d+)\.rect$' } |
            ForEach-Object { ($_ -split '\.')[1] } | Where-Object { $_ -ne $stack })[0]
        Aio mouse click (Point $s "pane.$other.rect") --px | Out-Null
        Shot "$tag-two-tabs-unfocused"

        # Hover, then + twice for four tabs.
        $s = State
        Aio mouse move (Point $s "pane.$stack.tab.1.rect" -12) --px | Out-Null
        Check ((State)['headers.tab_hover'] -eq "$($stack):1") "$tag hovering a tab"
        Shot "$tag-hover"
        Aio mouse click (Point $s "pane.$stack.tab_add") --px | Out-Null
        Aio wait text 'PS ' | Out-Null
        $s = State
        $stack = Tabbed $s
        Aio mouse click (Point $s "pane.$stack.tab_add") --px | Out-Null
        Aio wait text 'PS ' | Out-Null
        $s = State
        $stack = Tabbed $s
        Check ($s["pane.$stack.tabs"] -eq '4') "$tag + adds tabs"
        Shot "$tag-four-tabs-focused"
        Aio mouse click (Point $s "pane.$other.rect") --px | Out-Null
        Shot "$tag-four-tabs-unfocused"

        # Clicking a tab shows its pane and focuses it.
        $s = State
        $first = $s["pane.$stack.tab.1.pane"]
        Aio mouse click (Point $s "pane.$stack.tab.1.rect" -12) --px | Out-Null
        $s = State
        Check ($s['panes.focused'] -eq $first) "$tag clicking a tab shows it"
        $stack = $first

        # Dragging the shown tab along its row opens a gap where it would go.
        $from = Point $s "pane.$stack.tab.1.rect" -12
        Aio mouse down $from --px | Out-Null
        # Left of the third slot's middle: with the moved tab out of the row, that is the third place.
        $to = Point $s "pane.$stack.tab.3.rect" -10
        Aio mouse move $to --px | Out-Null
        $s = State
        Check ($s['panes.drop.place'] -eq 'reorder') "$tag dragging along the row reorders"
        Shot "$tag-reorder-gap"
        Aio mouse up $to --px | Out-Null
        $s = State
        $stack = Tabbed $s
        $moved = $s['panes.focused']
        Check ($s["pane.$moved.tab_index"] -eq '2' -and $s['panes.drop.place'] -eq 'none') "$tag the tab lands in its gap"

        # The other place's pane dropped on this header joins it as a tab, at the pointer.
        Aio mouse down (Title-Point $s $other) --px | Out-Null
        $to = Point $s "pane.$stack.tab.2.rect"
        Aio mouse move $to --px | Out-Null
        $s = State
        Check ($s['panes.drop.place'] -eq 'join' -and $s['panes.drop.shown'] -eq 'true') "$tag a header takes a pane"
        Shot "$tag-join-ghost"
        Aio mouse up $to --px | Out-Null
        $s = State
        Check ($s['panes.count'] -eq '1') "$tag the joined pane leaves its place"
        $stack = Tabbed $s
        Check ($s["pane.$stack.tabs"] -eq '5') "$tag five tabs after the join"

        # Halved, the place shows fewer tabs; past what fits the rest go into the chevron, whose list shows
        # them all.
        Aio command pane.split_right | Out-Null
        Aio wait text 'PS ' | Out-Null
        $s = State
        $stack = Tabbed $s
        $total = 5
        while ((Rect $s["pane.$stack.tab_overflow"])[2] -eq 0 -and $total -lt 12) {
            Aio mouse click (Point $s "pane.$stack.tab_add") --px | Out-Null
            Aio wait text 'PS ' | Out-Null
            $total += 1
            $s = State
            $stack = Tabbed $s
        }
        Check ((Rect $s["pane.$stack.tab_overflow"])[2] -gt 0) "$tag the chevron shows past $total tabs"
        Check ([int]$s["pane.$stack.tab_visible"] -lt $total) "$tag some tabs collapse into it"
        Shot "$tag-overflow"
        Aio mouse click (Point $s "pane.$stack.tab_overflow") --px | Out-Null
        $s = State
        Check ($s['profile_menu.open'] -eq 'true' -and $s['profile_menu.count'] -eq "$total") `
            "$tag the chevron lists every tab"
        Shot "$tag-overflow-list"
        Aio key Esc | Out-Null

        # A tab dragged onto its own place's side splits that place.
        $s = State
        $panes = [int]$s['panes.count']
        $from = Point $s "pane.$stack.tab.1.rect" -12
        $r = Rect $s["pane.$stack.rect"]
        $to = "$([int]($r[0] + $r[2] / 2)),$([int]($r[1] + $r[3] - 60))"
        Aio mouse drag $from $to --px | Out-Null
        Check ([int](State)['panes.count'] -eq $panes + 1) "$tag a tab taken out splits its place"

        # Close on a tab closes its pane.
        $s = State
        $stack = Tabbed $s
        $sessions = [int]$s['sessions.count']
        Aio mouse move (Point $s "pane.$stack.tab.1.rect") --px | Out-Null
        Aio mouse click (Point $s "pane.$stack.tab.1.close") --px | Out-Null
        Check ([int](State)['sessions.count'] -eq $sessions - 1) "$tag a tab's close closes its pane"

        Set-Theme 'studio-light'
        Shot "$tag-light"
    } finally { & $ctl --name $name stop | Out-Null }
}

Journey 96
Journey 144
