[CmdletBinding()]
param([string] $Name = 'changes-neovim')
# Agent changes' Focus mode (WORK-550): a fake agent records two turns; Agent changes opens on the newest in
# the overview, a file header's Diff in Neovim button opens that file side by side in the pane's own Neovim,
# an edit there is written to the work tree's file, the file list switches to a CRLF file in the same
# Neovim, an older turn shows read-only until Edit current file opens the work tree's file, and the toggle
# returns to the overview. Diff text size resizes that Neovim's cells, apart from the terminal font. In
# Uncommitted changes a change on disk reloads the file while it has no unsaved edit and leaves an unsaved
# one alone, and closing the pane lets Neovim ask about it before both end. Needs nvim and git on PATH.
# Neovim runs with XDG folders inside this journey's work folder, so the owner's Neovim config, plugins and
# state are neither read nor written.
$ErrorActionPreference = 'Stop'
$repo = Split-Path (Split-Path $PSScriptRoot -Parent) -Parent
$ctl = Join-Path $repo 'build/aioctl.exe'
$aio = Join-Path $repo 'build/aio.exe'
$data = [IO.Path]::GetFullPath((Join-Path $repo "build/verify/$Name"))
$work = [IO.Path]::GetFullPath((Join-Path $repo "build/verify/$Name-files"))
$repository = Join-Path $work 'repository'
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
function Read-State {
    $state = @{}
    foreach ($line in (Invoke-Ctl state)) {
        $at = $line.IndexOf('=')
        if ($at -gt 0) { $state[$line.Substring(0, $at)] = $line.Substring($at + 1).Trim('"') }
    }
    return $state
}
function Set-Setting([string] $Key, [string] $Value) {
    $out = & $aio --instance $Name settings.set --name $Key $Value 2>&1
    if ($LASTEXITCODE -ne 0) { throw "settings.set ${Key}: $out" }
}
# Polls until `Test` holds for the Neovim's grid size in cells; returns the state that held.
function Await-Cells([scriptblock] $Test, [string] $Label) {
    $deadline = (Get-Date).AddSeconds(20)
    while ($true) {
        $state = Read-State
        if (& $Test ([int]$state['changes.neovim.columns']) ([int]$state['changes.neovim.rows'])) {
            Write-Host "PASS $Label"
            return $state
        }
        if ((Get-Date) -ge $deadline) {
            throw "$Label timed out: $($state['changes.neovim.columns'])x$($state['changes.neovim.rows'])"
        }
        Start-Sleep -Milliseconds 100
    }
}
function Check([bool] $Condition, [string] $Message) { if (-not $Condition) { throw $Message } }
# Polls until every key of `Want` reads its value; returns the state that did.
function Await-State([hashtable] $Want, [string] $Label, [int] $Seconds = 20) {
    $deadline = (Get-Date).AddSeconds($Seconds)
    while ($true) {
        $state = Read-State
        $miss = @($Want.Keys | Where-Object { "$($state[$_])" -ne "$($Want[$_])" })
        if ($miss.Count -eq 0) { Write-Host "PASS $Label"; return $state }
        if ((Get-Date) -ge $deadline) {
            $seen = ($miss | ForEach-Object { "$_=$($state[$_]) (want $($Want[$_]))" }) -join ', '
            throw "$Label timed out: $seen"
        }
        Start-Sleep -Milliseconds 100
    }
}
function Await-Like([string] $Key, [string] $Pattern, [string] $Label, [int] $Seconds = 20) {
    $deadline = (Get-Date).AddSeconds($Seconds)
    while ($true) {
        $state = Read-State
        if ("$($state[$Key])" -like $Pattern) { Write-Host "PASS $Label"; return $state }
        if ((Get-Date) -ge $deadline) { throw "$Label timed out: $Key=$($state[$Key]) (want like $Pattern)" }
        Start-Sleep -Milliseconds 100
    }
}
function Click-Rect($State, [string] $Key) {
    $r = @($State[$Key] -split ',' | ForEach-Object { [double]$_ })
    if ($r.Count -ne 4 -or $r[2] -le 0 -or $r[3] -le 0) { throw "$Key is not shown: '$($State[$Key])'" }
    Invoke-Ctl mouse click "$([int]($r[0] + $r[2] / 2)),$([int]($r[1] + $r[3] / 2))" --px | Out-Null
}
# The row of the sidebar or the file header list that names `Path`.
function Index-Of($State, [string] $Prefix, [string] $Path) {
    for ($i = 0; $State.ContainsKey("$Prefix.$i.path"); $i++) {
        if ($State["$Prefix.$i.path"] -eq $Path) { return $i }
    }
    throw "no $Prefix row names $Path"
}
# Types a Neovim command line and runs it: the Focus mode's Neovim has the keyboard.
function Send-Command([string] $Command) {
    Invoke-Ctl type ":$Command" | Out-Null
    Invoke-Ctl key Enter | Out-Null
}
function Await-File([string] $Path, [string] $Pattern, [string] $Label) {
    for ($i = 0; $i -lt 100; $i++) {
        if ((Get-Content -LiteralPath $Path -Raw) -like $Pattern) { Write-Host "PASS $Label"; return }
        Start-Sleep -Milliseconds 100
    }
    throw "$Label timed out: $(Get-Content -LiteralPath $Path -Raw)"
}
# The first screen row of the pane's Neovim that holds `Text`, or $null.
function Find-Row([string] $Text) {
    $state = Read-State
    for ($i = 0; $state.ContainsKey("changes.neovim.row.$i"); $i++) {
        if ($state["changes.neovim.row.$i"] -like "*$Text*") { return $state["changes.neovim.row.$i"] }
    }
    return $null
}
function Await-Row([string] $Text, [string] $Label) {
    for ($i = 0; $i -lt 150; $i++) {
        if ($null -ne (Find-Row $Text)) { Write-Host "PASS $Label"; return }
        Start-Sleep -Milliseconds 100
    }
    throw "$Label timed out: no Neovim row holds $Text"
}

if (-not (Get-Command nvim -ErrorAction SilentlyContinue)) { throw 'This journey needs nvim on PATH.' }
Remove-Item -LiteralPath $work -Recurse -Force -ErrorAction SilentlyContinue
New-Item -ItemType Directory -Force $repository | Out-Null
# notes.txt is LF; app.lua is committed with CRLF line ends and kept so, which a diff that split lines by LF
# alone would mark changed on every line.
$notes = Join-Path $repository 'notes.txt'
$lua = Join-Path $repository 'app.lua'
[IO.File]::WriteAllText($notes, "alpha`nbeta`n")
[IO.File]::WriteAllText($lua, "local one = 1`r`nlocal two = 2`r`nreturn one + two`r`n")
git -C $repository init --quiet
git -C $repository -c core.autocrlf=false add notes.txt app.lua
git -C $repository -c user.name=journey -c user.email=journey@example.com commit --quiet -m start
git -C $repository config core.autocrlf false

# The agent's first turn adds a line to notes.txt; its second adds another and changes app.lua, so the first
# turn's notes.txt is no longer the file on disk.
$agent = Join-Path $work 'agent.ps1'
@"
function Report(`$state) { [Console]::Write([char]27 + "]7501;state=`$state" + ':app=claude' + [char]7) }
`$Host.UI.RawUI.WindowTitle = 'Journey agent'
Report 'working'
Start-Sleep -Milliseconds 500
[IO.File]::AppendAllText('$notes', "turn one`n")
Start-Sleep -Seconds 1
Report 'done'
Start-Sleep -Seconds 2
Report 'working'
Start-Sleep -Milliseconds 500
[IO.File]::AppendAllText('$notes', "turn two`n")
[IO.File]::WriteAllText('$lua', "local one = 1`r`nlocal two = 20`r`nreturn one + two`r`n")
Start-Sleep -Seconds 1
Report 'done'
Start-Sleep -Seconds 900
"@ | Set-Content -LiteralPath $agent -Encoding utf8

@"
control.enabled = true
profile.default.command = pwsh.exe -NoLogo -NoProfile -NoExit
profile.default.directory = $repository
shell.default_profile = default
profile.order = default
cursor.blink = false
turns.record = true
window.columns = 220
window.rows = 50
"@ | Set-Content -LiteralPath $settings -Encoding utf8

Invoke-Ctl launch --fresh --settings $settings | Out-Null
try {
    Invoke-Ctl wait text 'PS ' | Out-Null
    Invoke-Ctl focus in | Out-Null
    Invoke-Ctl run "pwsh -NoProfile -File '$agent'" | Out-Null
    # Both turns are saved before Agent changes opens on the newest.
    $deadline = (Get-Date).AddSeconds(30)
    while ([int]((Read-State)['turns.saved']) -lt 2) {
        if ((Get-Date) -ge $deadline) { throw "the agent's turns were not saved: $((Read-State)['turns.saved'])" }
        Start-Sleep -Milliseconds 200
    }
    Invoke-Ctl command pane.agent_changes | Out-Null
    $want = @{ 'changes.active' = 'true'; 'changes.scope' = 'agent'; 'changes.turns' = '2'; 'changes.files' = '2' }
    $state = Await-State $want 'Agent changes opens on the newest turn'
    Check ($state['changes.mode'] -eq 'overview') "mode: $($state['changes.mode'])"
    Check ($state['changes.neovim.started'] -eq 'false') 'Neovim started before Focus mode opened'
    $before = [int]$state['neovim.count']

    # The header's Diff in Neovim button opens notes.txt in the pane's own Neovim, the before side beside the
    # work tree's file, both in diff mode, with only the agent's line marked.
    $row = Index-Of $state 'changes.file' 'notes.txt'
    Click-Rect $state "changes.file.$row.focus_rect"
    $want = @{
        'changes.mode' = 'focus'; 'changes.focus_path' = 'notes.txt'; 'changes.neovim.started' = 'true'
        'changes.neovim.diff.windows' = '2'; 'changes.neovim.diff.snapshot' = 'false'
        'changes.neovim.diff.changed_before' = '0'; 'changes.neovim.diff.changed_after' = '1'
        'changes.focus_typing' = 'true'
    }
    $state = Await-State $want 'Diff in Neovim shows notes.txt side by side'
    Check ($state['changes.neovim.diff.after'] -like '*notes.txt') "after side: $($state['changes.neovim.diff.after'])"
    Check ([int]$state['neovim.count'] -eq $before + 1) "Neovims: $($state['neovim.count']), before $before"
    Check ($state['changes.neovim.host'] -ne '0') 'the Neovim is not the pane''s'
    $neovim = $state['changes.neovim.id']
    $cursor = $state["changes.neovim.row.$($state['changes.neovim.cursor_row'])"]
    Check ($cursor -like '*turn two') "the cursor is not on the first change: $cursor"
    Check ($state['caret.owner'] -like 'pane:*') "caret owner: $($state['caret.owner'])"
    Invoke-Ctl capture --out (Join-Path $work 'focus-work-tree.png') | Out-Null

    # The diff's Neovim knows its role, and runs with the diff's options.
    Send-Command "echo 'role=' . `$AIODEV_ROLE . ' stal=' . &showtabline . ' swf=' . &swapfile . ' ar=' . &autoread"
    Await-Row 'role=diff stal=0 swf=0 ar=1' 'Neovim runs as the diff with its options'
    Send-Command "echo 'dip=' . (&dip =~# 'algorithm:histogram' && &dip =~# 'linematch:40' && &dip =~# 'inline:char')"
    Await-Row 'dip=1' 'the diff uses histogram, linematch and character highlights'

    # The filter field takes the keyboard and the caret while it is open, and gives both back to Neovim.
    Click-Rect $state 'changes.filter_button_rect'
    Await-State @{ 'changes.filter_open' = 'true'; 'changes.focus_typing' = 'false'; 'caret.owner' = 'field' } 'the filter field takes the caret' | Out-Null
    Invoke-Ctl key Esc | Out-Null
    $state = Await-State @{ 'changes.filter_open' = 'false'; 'changes.focus_typing' = 'true' } 'Escape gives the keys back to Neovim'
    Await-Like 'caret.owner' 'pane:*' 'Neovim holds the caret again' | Out-Null

    # A click in the viewport reaches Neovim: the cursor goes to the after window's first line, which the
    # cursor's own cell places on the screen. The long command line above left Neovim at its hit-enter
    # prompt, where it takes no mouse; Escape ends it.
    Invoke-Ctl key Esc | Out-Null
    $state = Await-State @{ 'changes.neovim.mouse' = 'true' } 'Neovim takes the mouse in Normal mode'
    $caret = $state['caret.rect'] -split ','
    $height = [int]$caret[3]
    $top = [int]$caret[1] - [int]$state['changes.neovim.cursor_row'] * $height
    $view = $state['changes.viewport_rect'] -split ','
    $x = [int]([double]$view[0] + [double]$view[2] * 0.75)
    Invoke-Ctl mouse click "$x,$($top + [int]($height / 2))" --px | Out-Null
    Await-State @{ 'changes.neovim.cursor_row' = '0'; 'changes.focus_typing' = 'true' } 'a click in the viewport moves Neovim''s cursor' | Out-Null
    Check ((Read-State)['changes.neovim.row.0'] -like '*alpha*alpha*') 'the first row is not both windows'' first line'

    # The click finds the cell under the pointer at the diff's text size, which this Neovim draws at: two and
    # a half cells right of the line's first character is its third.
    Send-Command 'normal! 0'
    Start-Sleep -Milliseconds 500
    $state = Read-State
    $caret = @($state['caret.rect'] -split ',' | ForEach-Object { [double]$_ })
    $column = [int]$state['changes.neovim.cursor_column']
    Invoke-Ctl mouse click "$([int]($caret[0] + 2.5 * $caret[2])),$([int]($caret[1] + $caret[3] / 2))" --px | Out-Null
    Await-State @{ 'changes.neovim.cursor_column' = "$($column + 2)" } 'a click lands on the cell under the pointer' | Out-Null

    # Diff text size sizes this Neovim apart from the terminal font, in the same Neovim: smaller text fits more
    # cells in the viewport, larger fewer, and zero gives the first size back.
    $state = Read-State
    $columns, $rows = [int]$state['changes.neovim.columns'], [int]$state['changes.neovim.rows']
    Set-Setting 'turns.diff_font_size' '7.5'
    $state = Await-Cells { param($c, $r) $c -gt $columns -and $r -gt $rows } 'a smaller diff text size gives Neovim more cells'
    Check ($state['changes.neovim.id'] -eq $neovim) 'the size started another Neovim'
    Invoke-Ctl capture --out (Join-Path $work 'focus-small-text.png') | Out-Null
    Set-Setting 'turns.diff_font_size' '15'
    Await-Cells { param($c, $r) $c -lt $columns -and $r -lt $rows } 'a larger one gives it fewer' | Out-Null
    Set-Setting 'turns.diff_font_size' '0'
    Await-Cells { param($c, $r) $c -eq $columns -and $r -eq $rows } 'zero gives the first size back' | Out-Null

    # Typing reaches Neovim; the line is written to the work tree's file, and the diff marks it.
    Send-Command 'normal! Goedited in neovim'
    Send-Command 'w'
    Await-File $notes '*turn two*edited in neovim*' 'the edit is written to the work tree'
    Await-State @{ 'changes.neovim.diff.changed_after' = '2'; 'changes.neovim.unsaved' = '0' } 'the diff marks the edit' | Out-Null

    # The file list switches to app.lua in the same Neovim. Its CRLF lines match the CRLF blob: only the
    # changed line is marked on either side.
    $state = Read-State
    Click-Rect $state "changes.sidebar.$(Index-Of $state 'changes.sidebar' 'app.lua').rect"
    $want = @{
        'changes.focus_path' = 'app.lua'; 'changes.neovim.id' = $neovim; 'changes.neovim.diff.format' = 'dos'
        'changes.neovim.diff.changed_before' = '1'; 'changes.neovim.diff.changed_after' = '1'
    }
    $state = Await-State $want 'the file list switches files in the same Neovim'
    Check ($state['changes.neovim.diff.after'] -like '*app.lua') "after side: $($state['changes.neovim.diff.after'])"
    Check ([int]$state['neovim.count'] -eq $before + 1) "a second Neovim started: $($state['neovim.count'])"
    Check ($state['changes.neovim.exited'] -eq 'false') 'Neovim exited on the switch'

    # The older turn did not change app.lua, so Focus mode moves on to its notes.txt, which has changed
    # since: a read-only snapshot, said so over Neovim.
    Click-Rect $state 'changes.summary_rect'
    $state = Await-State @{ 'changes.panel_open' = 'true'; 'changes.focus_typing' = 'false' } 'the panel takes the keys'
    Click-Rect $state 'changes.strip.1.rect'
    Invoke-Ctl key Esc | Out-Null
    $want = @{
        'changes.panel_open' = 'false'; 'changes.first' = '1'; 'changes.focus_path' = 'notes.txt'
        'changes.neovim.diff.snapshot' = 'true'; 'changes.focus_snapshot' = 'true'; 'changes.focus_typing' = 'true'
        'changes.neovim.diff.changed_after' = '1'; 'changes.neovim.id' = $neovim
    }
    $state = Await-State $want 'an older turn shows a read-only snapshot'
    Check ($state['changes.focus_note'] -like 'Read-only*') "note: $($state['changes.focus_note'])"
    Check ($state['changes.neovim.diff.after'] -eq 'aiodev://after/notes.txt') "after: $($state['changes.neovim.diff.after'])"
    Invoke-Ctl capture --out (Join-Path $work 'focus-snapshot.png') | Out-Null
    Send-Command 'normal! ggdd'
    $state = Read-State
    Check ($state['changes.neovim.unsaved'] -eq '0') 'the snapshot took an edit'
    Await-File $notes '*edited in neovim*' 'the snapshot leaves the file alone'

    # Edit current file puts the work tree's file in the snapshot's place.
    Click-Rect $state 'changes.focus_edit_rect'
    $want = @{ 'changes.focus_current' = 'true'; 'changes.neovim.diff.snapshot' = 'false'; 'changes.neovim.id' = $neovim }
    $state = Await-State $want 'Edit current file opens the work tree''s file'
    Check ($state['changes.neovim.diff.after'] -like '*notes.txt') "after side: $($state['changes.neovim.diff.after'])"

    # The toggle returns to the overview; Neovim keeps running for the next Focus mode.
    Click-Rect $state 'changes.neovim_button_rect'
    $state = Await-State @{ 'changes.mode' = 'overview'; 'changes.focus_typing' = 'false' } 'the toggle returns to the overview'
    Check ($state['changes.neovim.exited'] -eq 'false') 'Neovim ended with Focus mode'
    Check ([int]$state['changes.files'] -gt 0) 'the overview lost its files'
    Invoke-Ctl capture --out (Join-Path $work 'overview-again.png') | Out-Null

    # Uncommitted changes in Focus mode: a change made on disk shows in Neovim while the file has no unsaved
    # changes, and leaves an unsaved edit alone.
    $state = Read-State
    Click-Rect $state 'changes.summary_rect'
    $state = Await-State @{ 'changes.panel_open' = 'true' } 'the panel opens'
    $row = -1
    for ($i = 0; $i -lt [int]$state['changes.source_rows']; $i++) {
        if ($state["changes.source_row.$i.label"] -eq 'Uncommitted changes') { $row = $i }
    }
    Check ($row -ge 0) 'no Uncommitted changes row'
    Click-Rect $state "changes.source_row.$row.rect"
    Invoke-Ctl key Esc | Out-Null
    $state = Await-State @{ 'changes.scope' = 'uncommitted'; 'changes.files' = '2'; 'changes.panel_open' = 'false' } 'Uncommitted changes shows both files'
    Click-Rect $state 'changes.neovim_button_rect'
    $state = Await-State @{ 'changes.mode' = 'focus'; 'changes.focus_typing' = 'true' } 'the toggle opens Focus mode again'
    Click-Rect $state "changes.sidebar.$(Index-Of $state 'changes.sidebar' 'notes.txt').rect"
    $want = @{ 'changes.focus_path' = 'notes.txt'; 'changes.neovim.diff.snapshot' = 'false'; 'changes.focus_waiting' = 'false'; 'changes.neovim.id' = $neovim }
    Await-State $want 'Focus mode reuses the Neovim for the uncommitted notes.txt' | Out-Null
    [IO.File]::AppendAllText($notes, "outside edit`n")
    Await-Row 'outside edit' 'a change on disk reloads the unmodified file'
    Send-Command 'normal! ggOunsaved line'
    $state = Await-State @{ 'changes.neovim.unsaved' = '1' } 'an edit is left unsaved'
    $request = [int]$state['changes.focus_request']
    [IO.File]::AppendAllText($notes, "second outside`n")
    $deadline = (Get-Date).AddSeconds(15)
    while ([int](Read-State)['changes.focus_request'] -le $request -or (Read-State)['changes.focus_waiting'] -ne 'false') {
        if ((Get-Date) -ge $deadline) { throw 'the change on disk did not refresh Focus mode' }
        Start-Sleep -Milliseconds 100
    }
    Start-Sleep -Milliseconds 500
    Check ($null -ne (Find-Row 'unsaved line')) 'the reload dropped the unsaved edit'
    Check ($null -eq (Find-Row 'second outside')) 'the change on disk replaced the unsaved buffer'
    Write-Host 'PASS an unsaved edit is kept over a change on disk'

    # Closing the pane lets Neovim ask about the unsaved edit; declining to save closes the pane and ends
    # its Neovim, and the file keeps what is on disk.
    Invoke-Ctl command pane.close | Out-Null
    Await-State @{ 'changes.neovim.closing' = 'true'; 'changes.mode' = 'focus' } 'closing asks in Neovim' | Out-Null
    Await-Row 'Save changes*' 'Neovim asks to save'
    Invoke-Ctl type 'n' | Out-Null
    $deadline = (Get-Date).AddSeconds(15)
    while ((Read-State)["neovim.pane.$neovim.id"] -eq $neovim) {
        if ((Get-Date) -ge $deadline) { throw 'the Neovim outlived its pane' }
        Start-Sleep -Milliseconds 100
    }
    Await-State @{ 'changes.count' = '0' } 'the pane closes with its Neovim' | Out-Null
    $text = Get-Content -LiteralPath $notes -Raw
    Check ($text -like '*second outside*' -and $text -notlike '*unsaved line*') "notes.txt: $text"
    Write-Output 'PASS changes_neovim'
} finally {
    & $ctl --name $Name stop | Out-Null
}
