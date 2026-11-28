[CmdletBinding()]
param([string] $Name = 'web-panes')
# Web panes through the CLI and URL bar: normalised web addresses, a local HTML file, and refused schemes.
# Closing a pane preserves its address on reopen; open panes survive a restart.
# Runs headless, where a web pane is placed, listed and saved but shows a message instead of a page.
$ErrorActionPreference = 'Stop'
$repo = Split-Path (Split-Path $PSScriptRoot -Parent) -Parent
$ctl = Join-Path $repo 'build/aioctl.exe'
$aio = Join-Path $repo 'build/aio.exe'
$work = Join-Path $repo "build/verify/$Name-files"
$settings = Join-Path $work 'settings.ini'
# aio must name this instance's focused pane, not the pane this script runs in.
$env:AIODEV_PANE = $null
$env:AIODEV_CLI = $null

function Invoke-Ctl {
    $out = & $ctl --name $Name @args
    if ($LASTEXITCODE -ne 0) { throw "aioctl $($args -join ' '): $out" }
    return $out
}
function Invoke-Aio {
    $out = & $aio --instance $Name @args 2>&1
    return [pscustomobject]@{ Code = $LASTEXITCODE; Text = ($out | Out-String).Trim() }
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
    for ($i = 0; $i -lt 60; $i++) {
        if ((Read-State)[$Key] -eq $Value) { return }
        Start-Sleep -Milliseconds 100
    }
    throw "Timed out waiting for $Key=$Value; saw $((Read-State)[$Key])."
}
function Check([bool] $Condition, [string] $Message) { if (-not $Condition) { throw $Message } }
function Open-Web([string[]] $Arguments) {
    $result = Invoke-Aio (@('pane.open_web') + $Arguments)
    if ($result.Code -ne 0) { throw "aio pane.open_web $($Arguments -join ' '): $($result.Text)" }
}
# The address of every web pane the state names, sorted.
function Web-Urls {
    $state = Read-State
    return @($state.Keys | Where-Object { $_ -match '^web\.pane\.\d+\.url$' } | ForEach-Object { $state[$_] } | Sort-Object)
}

Remove-Item -LiteralPath $work -Recurse -Force -ErrorAction SilentlyContinue
New-Item -ItemType Directory -Force $work | Out-Null
$localFile = Join-Path $work 'local preview.html'
Set-Content -LiteralPath $localFile -Encoding utf8 '<!doctype html><title>Local preview</title><h1 id="preview">Preview</h1>'
$localUrl = [Uri]::new($localFile).AbsoluteUri
$mixedPath = ([IO.Path]::GetDirectoryName($localFile) -replace '\\', '/') + '\' + [IO.Path]::GetFileName($localFile)
@"
control.enabled = true
shell.command = pwsh.exe -NoLogo -NoProfile -NoExit
cursor.blink = false
window.columns = 170
window.rows = 50
"@ | Set-Content -LiteralPath $settings -Encoding utf8

Invoke-Ctl launch --fresh --settings $settings | Out-Null
try {
    Invoke-Ctl wait text 'PS ' | Out-Null
    Check ((Read-State)['web.count'] -eq '0') 'a fresh instance has web panes'

    # A Ctrl+clicked HTML file opens in a web pane only where WebView2 runs. Headless has none, as an
    # elevated AIODev has none, so with pane.html_files on or off the file goes to the system's handler.
    Invoke-Ctl type "Clear-Host; [Console]::WriteLine('$localFile')" | Out-Null
    Invoke-Ctl key Enter | Out-Null
    $row = -1
    for ($i = 0; $i -lt 50 -and $row -lt 0; $i++) {
        foreach ($line in (Invoke-Ctl screen)) {
            if ($line -match '^\s*(\d+)\|[A-Za-z]:\\') { $row = [int]$Matches[1]; break }
        }
        if ($row -lt 0) { Start-Sleep -Milliseconds 100 }
    }
    Check ($row -ge 0) 'the printed HTML path is not on screen'
    foreach ($value in @('true', 'false')) {
        $set = Invoke-Aio @('settings.set', '--name', 'pane.html_files', $value)
        Check ($set.Code -eq 0) "settings.set pane.html_files $($value): $($set.Text)"
        $opened = [int](Read-State)['os.opened_paths']
        Invoke-Ctl mouse click "4,$row" --mods Ctrl | Out-Null
        Wait-For 'os.opened_paths' "$($opened + 1)"
        $state = Read-State
        Check ($state["os.opened_path.$($opened + 1)"] -eq $localFile) "opened $($state["os.opened_path.$($opened + 1)"])"
        Check ($state['web.count'] -eq '0') "pane.html_files=$value opened a web pane without WebView2"
    }
    Invoke-Ctl type 'Clear-Host' | Out-Null
    Invoke-Ctl key Enter | Out-Null

    # Addresses are normalised; --direction places the second pane below the focused one.
    Open-Web @('https://example.com/docs')
    Wait-For 'web.count' '1'
    Open-Web @('--direction', 'down', 'localhost:3000')
    Wait-For 'web.count' '2'
    $urls = Web-Urls
    Check ($urls.Count -eq 2) "expected two web pane urls, saw $($urls -join ', ')"
    Check ($urls[0] -eq 'http://localhost:3000') "first url: $($urls[0])"
    Check ($urls[1] -eq 'https://example.com/docs') "second url: $($urls[1])"
    $state = Read-State
    Check ($state['tab.1.panes'] -eq '3') "tab panes: $($state['tab.1.panes'])"
    $kinds = @($state.Keys | Where-Object { $_ -match '^tab\.1\.pane\.\d+\.kind$' } | ForEach-Object { $state[$_] } | Sort-Object)
    Check (($kinds -join ',') -eq 'terminal,web,web') "pane kinds: $($kinds -join ',')"
    $first = @($state.Keys | Where-Object { $_ -match '^web\.pane\.(\d+)\.url$' })[0] -replace '\.url$', ''
    Check ($state["$first.kind"] -eq 'web') 'web pane kind'
    Check ($state["$first.zoom"] -eq '1') "web zoom: $($state["$first.zoom"])"
    Check ($state["$first.crashed"] -eq 'none') "web crash state: $($state["$first.crashed"])"
    Check ($state["$first.find_count"] -eq '0') "web find count: $($state["$first.find_count"])"

    # Ctrl+V accepts the Windows path itself, with mixed slashes and no scheme.
    Open-Web @('--focus', "$localUrl#preview")
    Wait-For 'web.url' "$localUrl#preview"
    $clipboard = Invoke-Aio @('edit.clipboard_write', $mixedPath)
    Check ($clipboard.Code -eq 0) "could not set the headless clipboard: $($clipboard.Text)"
    Invoke-Ctl key Ctrl+L Ctrl+V Enter | Out-Null
    Wait-For 'web.url' $localUrl

    # Explicit file URLs still accept a fragment.
    Invoke-Ctl key Ctrl+L | Out-Null
    Invoke-Ctl type "$localUrl#preview" | Out-Null
    Invoke-Ctl key Enter | Out-Null
    Wait-For 'web.url' "$localUrl#preview"
    $urls = Web-Urls
    Check ($urls.Count -eq 3) "expected three web panes, saw $($urls -join ', ')"

    # Disallowed addresses must not open a pane.
    $refused = Invoke-Aio @('pane.open_web', 'file://server/share/preview.html')
    Check ($refused.Code -ne 0) 'a file URL with an authority was accepted'
    Check ((Read-State)['web.count'] -eq '3') 'a refused address opened a pane'

    # Close the focused web pane, then bring it back.
    $focus = "$localUrl#preview"
    Invoke-Ctl command pane.close | Out-Null
    Wait-For 'web.count' '2'
    Check (-not ((Web-Urls) -contains $focus)) "$focus is still open"
    Invoke-Ctl command pane.reopen_closed | Out-Null
    Wait-For 'web.count' '3'
    Check (((Web-Urls) -join ',') -eq ($urls -join ',')) "reopened urls: $((Web-Urls) -join ', ')"

    # The panes survive a restart with their addresses.
    Invoke-Ctl command pane.focus_next | Out-Null
    Invoke-Ctl stop | Out-Null
    Invoke-Ctl launch --settings $settings --keep-layout | Out-Null
    Wait-For 'web.count' '3'
    Check (((Web-Urls) -join ',') -eq ($urls -join ',')) "restored urls: $((Web-Urls) -join ', ')"

    # Float a local page from a raw path, then open a separate float without changing focus.
    $before = Read-State
    Check ($before['tab.1.floating'] -eq '0') 'default opens unexpectedly floated a pane'
    Open-Web @('--float', '--focus', $mixedPath)
    Wait-For 'web.url' $localUrl
    Wait-For 'tab.1.floating' '1'
    Open-Web @('--pane', 'focused', 'https://example.com/second-float', '--float')
    Wait-For 'tab.1.floating' '2'
    Check ((Web-Urls) -contains 'https://example.com/second-float') 'second URL did not open'
    Check ((Read-State)['web.url'] -eq $localUrl) 'opening without --focus moved focus'

    $paneCount = (Read-State)['web.count']
    $splitOptions = @(@('--direction', 'down'), @('--ratio', '0.3'))
    foreach ($options in $splitOptions) {
        $refused = Invoke-Aio (@('pane.open_web', '--float', 'https://example.com/conflict') + $options)
        Check ($refused.Code -ne 0 -and $refused.Text -match '--float') "accepted --float with $($options[0])"
    }
    Check ((Read-State)['web.count'] -eq $paneCount) 'a conflicting command opened a pane'
    $preference = Invoke-Aio @('settings.get', '--name', 'pane.web_floating')
    Check ($preference.Code -eq 0 -and $preference.Text -eq 'false') 'the flag changed the saved preference'

    # The same CLI flag works on every single-pane opener, beside the floating shell the first one adds.
    # Markdown floats in both editors (D-111); the Neovim one needs nvim on PATH.
    $markdown = Join-Path $work 'float.md'
    Set-Content -LiteralPath $markdown '# Floating Markdown'
    $openers = @(
        @{ Kind = 'terminal'; Args = @('pane.split', '--float', '--bounds', '0.1,0.1,0.6,0.6') }
        @{ Kind = 'markdown'; Editor = 'builtin'; Args = @('pane.open_markdown', '--float', $markdown) }
    )
    if (Get-Command nvim -ErrorAction SilentlyContinue) {
        $openers += @{ Kind = 'neovim'; Editor = 'neovim'; Args = @('pane.open_markdown', '--float', $markdown) }
    }
    $openers += @(
        @{ Kind = 'changes'; Args = @('pane.agent_changes', '--float') }
        @{ Kind = 'settings'; Args = @('settings.open', '--float') }
    )
    $count = 2
    foreach ($opener in $openers) {
        if ($opener.Editor) {
            $set = Invoke-Aio @('settings.set', '--name', 'markdown.editor', $opener.Editor)
            Check ($set.Code -eq 0) "settings.set markdown.editor $($opener.Editor): $($set.Text)"
        }
        $result = Invoke-Aio $opener.Args
        Check ($result.Code -eq 0) "$($opener.Args[0]): $($result.Text)"
        $count++
        Wait-For 'tab.1.floating' "$count"
        $state = Read-State
        $matches = @($state.Keys | Where-Object {
            $_ -match '^tab\.1\.pane\.\d+\.kind$' -and $state[$_] -eq $opener.Kind -and
                $state.ContainsKey(($_ -replace '\.kind$', '.float'))
        })
        Check ($matches.Count -eq 1) "expected one floating $($opener.Kind) pane"
    }
    Check ((Read-State)['settings.active'] -eq 'true') 'floating Settings did not take focus'
    $again = Invoke-Aio @('settings.open', '--float')
    Check ($again.Code -eq 0 -and (Read-State)['tab.1.floating'] -eq "$count") 'Settings opened a duplicate'

    Write-Output "PASS panes journey; --float placed every pane kind and restored $($urls.Count) web panes"
} finally {
    & $ctl --name $Name stop | Out-Null
}
