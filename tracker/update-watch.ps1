# Media Tracker - "Update now" button helper
# Runs in the background while you're signed in (update-server.ps1 sets it
# up). When you press "Update now" (the app's Settings or http://server:port/server),
# the tracker leaves a note in the control folder; this sees it and runs
# update-server.ps1 right away.

$dir = $PSScriptRoot
$ctl = Join-Path $dir "control"
New-Item -ItemType Directory -Force -Path $ctl | Out-Null
$flag = Join-Path $ctl "update-requested"
$alive = Join-Path $ctl "watcher-alive"

while ($true) {
    try { Set-Content -LiteralPath $alive -Value ([DateTime]::UtcNow.ToString("o")) } catch {}
    if (Test-Path -LiteralPath $flag) {
        Remove-Item -LiteralPath $flag -Force -ErrorAction SilentlyContinue
        try {
            & powershell.exe -NoProfile -WindowStyle Hidden -ExecutionPolicy Bypass `
                -File (Join-Path $dir "update-server.ps1") -Manual
        } catch {}
    }
    Start-Sleep -Seconds 5
}
