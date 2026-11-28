[CmdletBinding()]
param()

$ErrorActionPreference = 'Stop'
$repo = Split-Path (Split-Path $PSScriptRoot -Parent) -Parent
$ctl = Join-Path $repo 'build/aioctl.exe'
$name = 'remote-pwa'
$dataDir = Join-Path $repo "build/verify/$name"
$settingsPath = Join-Path $dataDir 'settings.ini'
$tokenPath = Join-Path $dataDir 'remote.json'
$port = 17910
$base = "http://127.0.0.1:$port"

function Invoke-Aio {
    $result = & $ctl --name $name @args
    if ($LASTEXITCODE -ne 0) { throw "aioctl $($args -join ' '): $result" }
    $result | Write-Output
}

Invoke-Aio launch --fresh
try {
    Add-Content -LiteralPath $settingsPath -Value "`r`nremote.enabled = true`r`nremote.port = $port`r`n"
    Invoke-Aio command settings.reload

    # Wait for loopback server to start and write remote.json.
    $ready = $false
    for ($i = 0; $i -lt 40; $i++) {
        if (Test-Path -LiteralPath $tokenPath) {
            try {
                $r = Invoke-WebRequest -Uri "$base/" -UseBasicParsing -TimeoutSec 2
                if ($r.StatusCode -eq 200) { $ready = $true; break }
            } catch {}
        }
        Start-Sleep -Milliseconds 100
    }
    if (-not $ready) { throw "Remote PWA server did not start on $base." }
    Write-Output 'PASS static PWA index served'

    $manifest = Invoke-WebRequest -Uri "$base/manifest.webmanifest" -UseBasicParsing
    $manifestText = if ($manifest.Content -is [byte[]]) { [Text.Encoding]::UTF8.GetString($manifest.Content) } else { [string]$manifest.Content }
    if ($manifest.StatusCode -ne 200 -or $manifestText -notmatch '"standalone"') {
        throw "Manifest check failed: $manifestText"
    }
    $sw = Invoke-WebRequest -Uri "$base/sw.js" -UseBasicParsing
    $swText = if ($sw.Content -is [byte[]]) { [Text.Encoding]::UTF8.GetString($sw.Content) } else { [string]$sw.Content }
    if ($sw.StatusCode -ne 200 -or $swText -notmatch 'showNotification') {
        throw "Service worker check failed: $swText"
    }
    Write-Output 'PASS manifest and service worker served'

    # Unauthenticated API must be rejected with 401.
    $got401 = $false
    try {
        Invoke-WebRequest -Uri "$base/api/state" -UseBasicParsing | Out-Null
    } catch {
        if ($_.Exception.Response.StatusCode.value__ -eq 401) { $got401 = $true }
    }
    if (-not $got401) { throw 'Expected 401 for unauthenticated /api/state.' }
    Write-Output 'PASS unauthenticated API rejected (401)'

    # Cross-origin request must be rejected with 403.
    $got403 = $false
    try {
        Invoke-WebRequest -Uri "$base/api/state" -Headers @{ Origin = 'https://evil.example' } -UseBasicParsing | Out-Null
    } catch {
        if ($_.Exception.Response.StatusCode.value__ -eq 403) { $got403 = $true }
    }
    if (-not $got403) { throw 'Expected 403 for cross-origin request.' }
    Write-Output 'PASS cross-origin request rejected (403)'

    # Pair with token from remote.json using session cookie.
    $token = (Get-Content -LiteralPath $tokenPath -Raw | ConvertFrom-Json).token
    if (-not $token -or $token.Length -lt 32) { throw 'Invalid pairing token in remote.json.' }
    $session = New-Object Microsoft.PowerShell.Commands.WebRequestSession
    $pairBody = (@{ token = $token } | ConvertTo-Json -Compress)
    $pairRes = Invoke-WebRequest -Uri "$base/api/pair" -Method Post -ContentType 'application/json' `
        -Body $pairBody -WebSession $session -UseBasicParsing
    if ($pairRes.StatusCode -ne 200) { throw 'Pairing failed.' }
    Write-Output 'PASS token pairing sets session cookie'

    # Read /api/state using the session cookie.
    $state = (Invoke-WebRequest -Uri "$base/api/state" -WebSession $session -UseBasicParsing).Content | ConvertFrom-Json
    if (-not $state.ok -or $state.panes.Count -lt 1 -or -not $state.theme.accent) {
        throw 'Invalid /api/state payload.'
    }
    $paneId = $state.panes[0].id
    Write-Output "PASS /api/state returned pane $paneId and active theme"

    # Wait for shell prompt, then send a command via HTTP and read styled output back.
    Invoke-Aio wait text 'PS ' --timeout 8000 | Out-Null
    $sendBody = (@{ text = 'Write-Output REMOTE_PWA_OK'; enter = $true } | ConvertTo-Json -Compress)
    $sendRes = Invoke-WebRequest -Uri "$base/api/pane/$paneId/send" -Method Post `
        -ContentType 'application/json' -Body $sendBody -WebSession $session -UseBasicParsing
    if ($sendRes.StatusCode -ne 200) { throw 'pane send failed.' }
    Invoke-Aio wait text 'REMOTE_PWA_OK' --timeout 8000 | Out-Null

    $screen = (Invoke-WebRequest -Uri "$base/api/pane/$paneId`?scrollback=1" -WebSession $session -UseBasicParsing).Content | ConvertFrom-Json
    $joined = ($screen.lines | ForEach-Object { ($_.spans | ForEach-Object { $_.t }) -join '' }) -join "`n"
    if ($joined -notmatch 'REMOTE_PWA_OK') { throw "Expected REMOTE_PWA_OK in styled pane screen, got: $joined" }
    Write-Output 'PASS /api/pane/:id/send and styled /api/pane/:id round-trip'

    # Send a quick key chord.
    $keysRes = Invoke-WebRequest -Uri "$base/api/pane/$paneId/keys" -Method Post `
        -ContentType 'application/json' -Body '{"keys":"Enter"}' -WebSession $session -UseBasicParsing
    if ($keysRes.StatusCode -ne 200) { throw 'pane keys failed.' }
    Write-Output 'PASS /api/pane/:id/keys succeeded'

    # VAPID public key endpoint returns a valid 87-char base64url P-256 uncompressed key.
    $vapid = (Invoke-WebRequest -Uri "$base/api/push/vapid-key" -WebSession $session -UseBasicParsing).Content | ConvertFrom-Json
    if (-not $vapid.ok -or $vapid.publicKey.Length -ne 87) {
        throw "Unexpected VAPID publicKey: $($vapid.publicKey)"
    }
    Write-Output 'PASS /api/push/vapid-key returned P-256 public key'

    # Create a new tab via /api/tab/new.
    $newTab = (Invoke-WebRequest -Uri "$base/api/tab/new" -Method Post `
        -ContentType 'application/json' -Body '{}' -WebSession $session -UseBasicParsing).Content | ConvertFrom-Json
    if (-not $newTab.ok -or -not $newTab.pane) { throw 'tab/new failed.' }
    Write-Output "PASS /api/tab/new opened pane $($newTab.pane)"
} finally {
    & $ctl --name $name stop | Out-Null
}
