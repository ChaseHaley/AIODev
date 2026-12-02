[CmdletBinding()]
param([string] $Name = 'neovim-scrollbar')
# The scrollbar of each Neovim window (WORK-703): a long file shows one bar, dragging its thumb and
# pressing its track scroll that window and bring the cursor along, :vsplit gives each window its own bar,
# a rich Markdown window's bar scrolls its page by pixels, and neovim.scrollbar = false hides every bar.
# On the rich Markdown page zb, zz and zt put the cursor's line at the bottom, middle and top, and with
# smooth scrolling on the page glides there (WORK-714).
$ErrorActionPreference = 'Stop'
$repo = Split-Path (Split-Path $PSScriptRoot -Parent) -Parent
$ctl = Join-Path $repo 'build/aioctl.exe'
$aio = Join-Path $repo 'build/aio.exe'
$work = Join-Path $repo "build/verify/$Name-files"
$captures = Join-Path $work 'captures'
$settings = Join-Path $work 'settings.ini'
$env:AIODEV_PANE = $null
$env:AIODEV_CLI = $null
$env:NVIM_APPNAME = $null
foreach ($folder in 'CONFIG', 'DATA', 'STATE', 'CACHE') {
    Set-Item "env:XDG_$($folder)_HOME" (Join-Path $work "xdg/$($folder.ToLower())")
}

function Invoke-Ctl {
    $out = & $ctl --name $Name @args
    if ($LASTEXITCODE -ne 0) { throw "aioctl $($args -join ' '): $out" }
    return $out
}
function Invoke-Aio([string[]] $Arguments) {
    $out = & $aio --instance $Name @Arguments 2>&1
    if ($LASTEXITCODE -ne 0) { throw "aio $($Arguments -join ' '): $out" }
}
function Read-State {
    [Console]::OutputEncoding = [Text.Encoding]::UTF8
    $state = @{}
    foreach ($line in (Invoke-Ctl state)) {
        $at = $line.IndexOf('=')
        if ($at -gt 0) { $state[$line.Substring(0, $at)] = $line.Substring($at + 1).Trim('"') }
    }
    return $state
}
function Wait-Until([scriptblock] $Condition, [string] $What) {
    for ($i = 0; $i -lt 100; $i++) {
        $state = Read-State
        if (& $Condition $state) { return $state }
        Start-Sleep -Milliseconds 100
    }
    throw "Timed out waiting for $What."
}
function Wait-For([string] $Key, [string] $Value) {
    $null = Wait-Until { param($s) $s[$Key] -eq $Value } "$Key=$Value; saw $((Read-State)[$Key])"
}
function Check([bool] $Condition, [string] $Message) { if (-not $Condition) { throw $Message } }
function Send-Command([string] $Command) {
    Invoke-Ctl type ":$Command" | Out-Null
    Invoke-Ctl key Enter | Out-Null
}
function Capture([string] $FileName) {
    Invoke-Ctl capture --out (Join-Path $captures $FileName) | Out-Null
}
# A rect key as x, y, width, height numbers.
function Rect([hashtable] $State, [string] $Key) {
    $parts = $State[$Key].Split(',') | ForEach-Object { [double]$_ }
    Check ($parts.Count -eq 4) "$Key is not a rect: $($State[$Key])"
    return $parts
}
function Px([double] $X, [double] $Y) { return "$([int][math]::Round($X)),$([int][math]::Round($Y))" }

if (-not (Get-Command nvim -ErrorAction SilentlyContinue)) { throw 'This journey needs nvim on PATH.' }
Remove-Item -LiteralPath $work -Recurse -Force -ErrorAction SilentlyContinue
New-Item -ItemType Directory -Force $captures | Out-Null

$longFile = Join-Path $work 'long.txt'
((1..300) | ForEach-Object { "line $_" }) -join "`n" | Set-Content -LiteralPath $longFile -Encoding utf8 -NoNewline
$mdFile = Join-Path $work 'long.md'
$sections = (1..40) | ForEach-Object {
    "## Section $_`n`nParagraph $_ has enough words to wrap onto a second line in a narrow column of text, so the page runs long.`n"
}
"# Long notes`n`n$($sections -join "`n")" | Set-Content -LiteralPath $mdFile -Encoding utf8 -NoNewline

@"
control.enabled = true
profile.default.command = pwsh.exe -NoLogo -NoProfile -NoExit
profile.default.directory = $work
shell.default_profile = default
profile.order = default
cursor.blink = false
neovim.smooth_scroll = false
window.columns = 170
window.rows = 46
"@ | Set-Content -LiteralPath $settings -Encoding utf8

Invoke-Ctl launch --fresh --settings $settings | Out-Null
try {
    Invoke-Ctl wait text 'PS ' | Out-Null
    Invoke-Ctl focus in | Out-Null
    Invoke-Aio @('pane.open_neovim', $longFile, '--focus')
    Wait-For 'neovim.started' 'true'
    $state = Wait-Until { param($s) $s['neovim.scrollbars'] -eq '1' -and $s['neovim.row.0'] -like 'line 1*' } 'one bar'
    Check ($state['neovim.scrollbar.0.total'] -eq '300') "total: $($state['neovim.scrollbar.0.total'])"
    Check ($state['neovim.scrollbar.0.offset'] -eq '0') "offset: $($state['neovim.scrollbar.0.offset'])"
    $visible = [int]$state['neovim.scrollbar.0.visible']
    Check ($visible -gt 10 -and $visible -lt 300) "visible: $visible"
    Capture '01-bar.png'

    # Dragging the thumb to the middle of the track scrolls the window there.
    $track = Rect $state 'neovim.scrollbar.0.track'
    $thumb = Rect $state 'neovim.scrollbar.0.thumb'
    $x = $track[0] + $track[2] / 2
    $from = Px $x ($thumb[1] + $thumb[3] / 2)
    $to = Px $x ($track[1] + $track[3] / 2)
    Invoke-Ctl mouse drag $from $to --px | Out-Null
    $state = Wait-Until { param($s) [int]$s['neovim.scrollbar.0.offset'] -gt 100 } 'the drag to scroll'
    $offset = [int]$state['neovim.scrollbar.0.offset']
    $range = 300 - $visible
    Check ([math]::Abs($offset - $range / 2) -le 10) "dragged to $offset, wanted about $($range / 2)"
    Check ($state['neovim.row.0'] -eq "line $($offset + 1)") "row 0 shows '$($state['neovim.row.0'])' at offset $offset"
    $cursor = [int]$state['neovim.cursor_row']
    Check ($cursor -ge 0 -and $cursor -lt $visible) "the cursor stayed outside the window: row $cursor"
    Capture '02-dragged.png'

    # A press on the track below the thumb pages down once.
    $state = Read-State
    $track = Rect $state 'neovim.scrollbar.0.track'
    Invoke-Ctl mouse click (Px ($track[0] + $track[2] / 2) ($track[1] + $track[3] - 4)) --px | Out-Null
    $state = Wait-Until { param($s) [int]$s['neovim.scrollbar.0.offset'] -gt $offset } 'the track press to page'
    $paged = [int]$state['neovim.scrollbar.0.offset']
    Check ($paged -eq [math]::Min($offset + $visible, $range)) "paged to $paged from $offset by $visible"

    # Each window of a split has its own bar.
    Send-Command 'vsplit'
    $state = Wait-Until { param($s) $s['neovim.scrollbars'] -eq '2' } 'two bars'
    $first = Rect $state 'neovim.scrollbar.0.track'
    $second = Rect $state 'neovim.scrollbar.1.track'
    Check ($first[0] -ne $second[0] -and $first[1] -eq $second[1]) "bars are not side by side: $first / $second"
    Capture '03-split.png'
    Send-Command 'only'
    Wait-For 'neovim.scrollbars' '1'

    # A rich Markdown window's bar scrolls its page by pixels.
    Send-Command "edit $($mdFile.Replace('\', '/'))"
    Wait-For 'neovim.markdown_windows' '1'
    $state = Wait-Until { param($s) $s['neovim.scrollbars'] -eq '1' -and [int]$s['neovim.scrollbar.0.total'] -gt 1000 } 'the page bar'
    Check ($state['neovim.scrollbar.0.offset'] -eq '0') "page offset: $($state['neovim.scrollbar.0.offset'])"
    $track = Rect $state 'neovim.scrollbar.0.track'
    $thumb = Rect $state 'neovim.scrollbar.0.thumb'
    $x = $track[0] + $track[2] / 2
    Invoke-Ctl mouse drag (Px $x ($thumb[1] + $thumb[3] / 2)) (Px $x ($track[1] + $track[3] - 2)) --px | Out-Null
    $state = Wait-Until { param($s) [int]$s['neovim.scrollbar.0.offset'] -gt 0 } 'the page to scroll'
    $pageRange = [int]$state['neovim.scrollbar.0.total'] - [int]$state['neovim.scrollbar.0.visible']
    Check ([int]$state['neovim.scrollbar.0.offset'] -eq $pageRange) "page offset $($state['neovim.scrollbar.0.offset']), end $pageRange"
    Capture '04-markdown-end.png'

    # zb, zz and zt place the cursor's line on the page as Neovim places it in the grid the page hides.
    # Jumping up from the end leaves the line at the top, so zb is the first to have to move the page.
    Send-Command '81'
    $state = Read-State
    $track = Rect $state 'neovim.scrollbar.0.track'
    $top, $bottom = $track[1], ($track[1] + $track[3])
    Invoke-Ctl type 'zb' | Out-Null
    $state = Wait-Until { param($s)
        $c = Rect $s 'caret.rect'
        $c[1] - $top -gt ($bottom - $top) / 2 -and $bottom - ($c[1] + $c[3]) -lt 4 * $c[3]
    } 'zb to put the line at the bottom'
    Capture '04a-zb.png'
    Invoke-Ctl type 'zz' | Out-Null
    $state = Wait-Until { param($s)
        $c = Rect $s 'caret.rect'
        [math]::Abs($c[1] + $c[3] / 2 - ($top + $bottom) / 2) -lt 2 * $c[3]
    } 'zz to put the line in the middle'
    Capture '04b-zz.png'
    Invoke-Ctl type 'zt' | Out-Null
    $state = Wait-Until { param($s)
        $c = Rect $s 'caret.rect'
        $c[1] -ge $top -and $c[1] - $top -lt 3 * $c[3]
    } 'zt to put the line at the top'
    Capture '04c-zt.png'

    # With smooth scrolling on the page glides there. A drive waits for motion to end, so the zb comes a
    # moment after the command returns, and the glide is caught mid-way before it lands. caret.target is
    # where the page draws the cursor, apart from the caret's own motion.
    Invoke-Aio @('settings.set', '--name', 'neovim.smooth_scroll', 'true')
    Invoke-Aio @('settings.set', '--name', 'neovim.scroll_duration', '1000')
    Send-Command "lua vim.defer_fn(function() vim.cmd('normal zb') end, 300)"
    $state = Wait-Until { param($s) $s['neovim.scrolling'] -eq 'true' } 'the page to glide'
    $gliding = Rect $state 'caret.target'
    Capture '04d-gliding.png'
    $state = Wait-Until { param($s)
        $c = Rect $s 'caret.target'
        $s['neovim.scrolling'] -eq 'false' -and $bottom - ($c[1] + $c[3]) -lt 4 * $c[3]
    } 'the glide to land at the bottom'
    $landed = Rect $state 'caret.target'
    Check ($landed[1] - $gliding[1] -gt $landed[3]) "the cursor was already at $($gliding[1]) of $($landed[1]) mid-glide"
    Capture '04e-landed.png'

    # The setting hides every bar, and the track's place goes back to Neovim.
    Invoke-Aio @('settings.set', '--name', 'neovim.scrollbar', 'false')
    Wait-For 'neovim.scrollbars' '0'
    Capture '05-off.png'
    Invoke-Aio @('settings.set', '--name', 'neovim.scrollbar', 'true')
    Wait-For 'neovim.scrollbars' '1'
    Write-Host "neovim_scrollbar: passed (captures in $captures)"
} finally {
    & $ctl --name $Name stop 2>$null | Out-Null
}
