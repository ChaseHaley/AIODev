[CmdletBinding()]
param([string] $Name = 'neovim-markdown')
# Rich Markdown rendering in Neovim client windows (WORK-685, D-111): opens a Markdown file via
# aio pane.open_markdown (routed to a Neovim pane by default), verifies Normal mode renders cleanly
# with the NORMAL header pill, Insert mode reveals raw syntax and autosaves on InsertLeave, / search
# highlights matches, :vsplit opens a normal Neovim split beside the rich Markdown window, a Neovim
# float composites on top, :AioMarkdownDisable / pane.toggle_neovim_markdown toggle raw vs rich
# rendering, and :q closes the Markdown pane cleanly.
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
function Read-State {
    $state = @{}
    foreach ($line in (Invoke-Ctl state)) {
        $at = $line.IndexOf('=')
        if ($at -gt 0) { $state[$line.Substring(0, $at)] = $line.Substring($at + 1).Trim('"') }
    }
    return $state
}
function Wait-For([string] $Key, [string] $Value) {
    for ($i = 0; $i -lt 100; $i++) {
        if ((Read-State)[$Key] -eq $Value) { return }
        Start-Sleep -Milliseconds 100
    }
    throw "Timed out waiting for $Key=$Value; saw $((Read-State)[$Key])."
}
function Check([bool] $Condition, [string] $Message) { if (-not $Condition) { throw $Message } }
function Send-Command([string] $Command) {
    Invoke-Ctl type ":$Command" | Out-Null
    Invoke-Ctl key Enter | Out-Null
}
function Capture([string] $FileName) {
    Invoke-Ctl capture --out (Join-Path $captures $FileName) | Out-Null
}

if (-not (Get-Command nvim -ErrorAction SilentlyContinue)) { throw 'This journey needs nvim on PATH.' }
Remove-Item -LiteralPath $work -Recurse -Force -ErrorAction SilentlyContinue
New-Item -ItemType Directory -Force $captures | Out-Null

$mdFile = Join-Path $work 'notes.md'
$codeFile = Join-Path $work 'code.txt'
@"
# Rich Neovim Markdown

This **bold** and *italic* paragraph has ``inline code`` and a [link](code.txt).

## Tasks

- [ ] First task item
- [x] Completed task

## Table

| Feature | Engine |
| --- | --- |
| Typography | AIODev |
| Editing | Neovim |
"@ | Set-Content -LiteralPath $mdFile -Encoding utf8 -NoNewline
"line one`nline two`nline three`n" | Set-Content -LiteralPath $codeFile -Encoding utf8 -NoNewline

@"
control.enabled = true
profile.default.command = pwsh.exe -NoLogo -NoProfile -NoExit
profile.default.directory = $work
shell.default_profile = default
profile.order = default
cursor.blink = false
window.columns = 170
window.rows = 46
"@ | Set-Content -LiteralPath $settings -Encoding utf8

Invoke-Ctl launch --fresh --settings $settings | Out-Null
try {
    Invoke-Ctl wait text 'PS ' | Out-Null
    Invoke-Ctl focus in | Out-Null
    $opened = & $aio --instance $Name pane.open_markdown $mdFile --focus 2>&1
    Check ($LASTEXITCODE -eq 0) "aio pane.open_markdown: $opened"
    Wait-For 'neovim.started' 'true'
    Wait-For 'neovim.markdown_windows' '1'
    Wait-For 'neovim.markdown_mode' 'Normal'
    Capture '01-normal-rendered.png'

    # Enter Insert mode on heading -> reveals raw syntax; Esc triggers InsertLeave autosave.
    Invoke-Ctl type 'A Live' | Out-Null
    Wait-For 'neovim.markdown_mode' 'Insert'
    Capture '02-insert-raw-line.png'
    Invoke-Ctl key Esc | Out-Null
    Wait-For 'neovim.markdown_mode' 'Normal'

    $saved = $false
    for ($i = 0; $i -lt 50; $i++) {
        if ((Get-Content -LiteralPath $mdFile -Raw) -like '# Rich Neovim Markdown Live*') {
            $saved = $true
            break
        }
        Start-Sleep -Milliseconds 100
    }
    Check $saved 'InsertLeave did not autosave the Markdown file'

    # Search with / -> hlsearch highlights matches in the rich Markdown view.
    Invoke-Ctl type '/Neovim' | Out-Null
    Invoke-Ctl key Enter | Out-Null
    Start-Sleep -Milliseconds 150
    Capture '03-hlsearch.png'
    Send-Command 'noh'

    # Open a normal Neovim split beside the rich Markdown window.
    Send-Command "vsplit $($codeFile.Replace('\', '/'))"
    Start-Sleep -Milliseconds 250
    $state = Read-State
    Check ($state['neovim.markdown_windows'] -eq '1') "expected 1 rich markdown window with split, got $($state['neovim.markdown_windows'])"
    Capture '04-split-with-code.png'
    Send-Command 'close'
    Start-Sleep -Milliseconds 150

    # Open a floating window on top of the rich Markdown window (as Snacks/Telescope do).
    Send-Command "lua local b=vim.api.nvim_create_buf(false,true); vim.api.nvim_buf_set_lines(b,0,-1,false,{'  Snacks / Float Modal  ','  Rendered above Markdown  '}); vim.api.nvim_open_win(b,true,{relative='editor',row=6,col=16,width=30,height=4,border='rounded'})"
    Wait-For 'neovim.floats' '1'
    Capture '05-float-over-markdown.png'
    Send-Command 'close'
    Wait-For 'neovim.floats' '0'

    # A nvim-treesitter-context float (noautocmd=true, relative='win') is suppressed over rich Markdown.
    Send-Command "lua local b=vim.api.nvim_create_buf(false,true); vim.api.nvim_buf_set_lines(b,0,-1,false,{'102 # Hidden Context'}); local w=vim.api.nvim_open_win(b,false,{win=0,relative='win',row=0,col=0,width=40,height=1,focusable=false,noautocmd=true}); vim.w[w].treesitter_context=true; vim.g.tsc_win=w"
    Wait-For 'neovim.floats' '1'
    Start-Sleep -Milliseconds 150
    Capture '05b-treesitter-context-hidden.png'
    Send-Command 'lua pcall(vim.api.nvim_win_close, vim.g.tsc_win, true)'
    Wait-For 'neovim.floats' '0'

    # Cursor-anchored completion menu + child docs float align to the rich Markdown cursor.
    Send-Command "lua local mb=vim.api.nvim_create_buf(false,true); vim.api.nvim_buf_set_lines(mb,0,-1,false,{' 2x1table~ ',' 2x2table~ ',' 2x3table~ '}); local mw=vim.api.nvim_open_win(mb,false,{relative='cursor',row=1,col=0,width=14,height=3,border='single'}); local db=vim.api.nvim_create_buf(false,true); vim.api.nvim_buf_set_lines(db,0,-1,false,{' | Col1 | ',' | ---- | ',' Insert table '}); local dw=vim.api.nvim_open_win(db,false,{relative='win',win=mw,row=0,col=15,width=16,height=3,border='single'}); vim.g.cmp_m=mw; vim.g.cmp_d=dw"
    Wait-For 'neovim.floats' '2'
    Start-Sleep -Milliseconds 150
    Capture '05c-completion-aligned.png'
    Send-Command 'lua pcall(vim.api.nvim_win_close, vim.g.cmp_d, true); pcall(vim.api.nvim_win_close, vim.g.cmp_m, true)'
    Wait-For 'neovim.floats' '0'

    # Toggle rich Markdown off via :AioMarkdownDisable, then back on via palette command.
    Send-Command 'AioMarkdownDisable'
    Wait-For 'neovim.markdown_windows' '0'
    Capture '06-toggled-raw-grid.png'
    Invoke-Ctl command pane.toggle_neovim_markdown | Out-Null
    Wait-For 'neovim.markdown_windows' '1'

    # :q closes the Markdown pane cleanly instead of leaving a shell behind.
    Send-Command 'q'
    Wait-For 'neovim.count' '0'
    Wait-For 'tab.1.panes' '1'
    Write-Host "neovim_markdown: passed (captures in $captures)"
} finally {
    & $ctl --name $Name stop 2>$null | Out-Null
}
