# Media Tracker - automatic updates
# Windows runs this every few hours (setup.bat sets that up). It checks the
# "server" release on GitHub; when there's a new MediaTracker-Server.zip it
# copies the new files in (your .env and data stay) and restarts the tracker.
# Log: update.log in this folder. The latest result is also in
# control\update-status.json, which the tracker shows on its /server page.

param([switch]$Manual)

$ErrorActionPreference = "Stop"
$dir = $PSScriptRoot
Set-Location -LiteralPath $dir
$log = Join-Path $dir "update.log"
function Log($msg) { "$(Get-Date -Format 'yyyy-MM-dd HH:mm:ss')  $msg" | Add-Content -LiteralPath $log }

# What the tracker's "Update now" button shows.
$ctl = Join-Path $dir "control"
New-Item -ItemType Directory -Force -Path $ctl | Out-Null
function Status($state, $msg) {
    try {
        @{ state = $state; message = $msg; at = [DateTime]::UtcNow.ToString("o"); manual = [bool]$Manual } |
            ConvertTo-Json | Set-Content -LiteralPath (Join-Path $ctl "update-status.json") -Encoding UTF8
    } catch {}
}

# The "Update now" helper: start it if it isn't set up yet.
function Ensure-Watcher {
    $name = "Media Tracker update button"
    if (Get-ScheduledTask -TaskName $name -ErrorAction SilentlyContinue) {
        $t = Get-ScheduledTask -TaskName $name
        if ($t.State -ne "Running") { Start-ScheduledTask -TaskName $name }
        return
    }
    $action = New-ScheduledTaskAction -Execute "powershell.exe" -Argument (
        "-NoProfile -WindowStyle Hidden -ExecutionPolicy Bypass -File `"$dir\update-watch.ps1`"")
    $logon = New-ScheduledTaskTrigger -AtLogOn -User "$env:USERDOMAIN\$env:USERNAME"
    $principal = New-ScheduledTaskPrincipal -UserId "$env:USERDOMAIN\$env:USERNAME" -LogonType Interactive -RunLevel Limited
    $settings = New-ScheduledTaskSettingsSet -StartWhenAvailable -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries `
        -ExecutionTimeLimit ([TimeSpan]::Zero) -RestartCount 99 -RestartInterval (New-TimeSpan -Minutes 1) `
        -MultipleInstances IgnoreNew
    Register-ScheduledTask -TaskName $name -Action $action -Trigger $logon -Principal $principal `
        -Settings $settings -Force | Out-Null
    Start-ScheduledTask -TaskName $name
    Log "Turned on the Update now button helper"
}

# Runs docker and returns its exit code. Docker prints normal progress
# ("Building...") on stderr, which Windows PowerShell would otherwise treat
# as an error, so judge only by the exit code.
function Invoke-Docker {
    $old = $ErrorActionPreference
    $ErrorActionPreference = "Continue"
    try {
        $script:dockerOut = & docker.exe @args 2>&1 | ForEach-Object { "$_" }
        return $LASTEXITCODE
    } finally {
        $ErrorActionPreference = $old
    }
}

# Keep the log short.
if ((Test-Path $log) -and (Get-Item $log).Length -gt 200KB) {
    Get-Content $log -Tail 200 | Set-Content $log
}

try { Ensure-Watcher } catch { Log "Couldn't start the Update now helper: $($_.Exception.Message)" }

try {
    Status "checking" "Checking GitHub for a new version"
    $envText = Get-Content -LiteralPath (Join-Path $dir ".env") -Raw
    $token = if ($envText -match '(?m)^GITHUB_TOKEN=(.+)$') { $Matches[1].Trim() } else { "" }
    $repo = if ($envText -match '(?m)^GITHUB_REPO=(.+)$') { $Matches[1].Trim() } else { "r1dik/STREMLIKE" }

    $headers = @{ "Accept" = "application/vnd.github+json"; "User-Agent" = "MediaTracker" }
    if ($token) { $headers["Authorization"] = "Bearer $token" }

    $rel = Invoke-RestMethod -Uri "https://api.github.com/repos/$repo/releases/tags/server" -Headers $headers
    $asset = $rel.assets | Where-Object { $_.name -eq "MediaTracker-Server.zip" } | Select-Object -First 1
    if (-not $asset) { Log "No MediaTracker-Server.zip in the server release"; Status "up-to-date" "No server package on GitHub right now"; exit 0 }

    $stamp = "$($asset.id) $($asset.updated_at)"
    $stampFile = Join-Path $dir ".server-version"
    if ((Test-Path $stampFile) -and ((Get-Content -LiteralPath $stampFile -Raw).Trim() -eq $stamp)) {
        if ($Manual) { Log "Update now: already up to date" }
        Status "up-to-date" "Already up to date"
        exit 0
    }

    # Docker has to be running to restart the tracker; try again next time if not.
    if ((Invoke-Docker "info") -ne 0) {
        Log "New version found but Docker isn't running; will try later"
        Status "failed" "A new version is out, but Docker isn't running on the server"
        exit 0
    }

    Log "Updating to the package from $($asset.updated_at)"
    Status "updating" "Installing the new version (the tracker restarts in a minute)"
    $tmp = Join-Path $env:TEMP "MediaTracker-update"
    if (Test-Path $tmp) { Remove-Item -LiteralPath $tmp -Recurse -Force }
    New-Item -ItemType Directory -Path $tmp | Out-Null
    $zip = Join-Path $tmp "server.zip"

    # curl follows GitHub's redirect without passing the token on to the download host.
    $curlArgs = @("-sSfL", "-H", "Accept: application/octet-stream", "-H", "User-Agent: MediaTracker", "-o", $zip, $asset.url)
    if ($token) { $curlArgs = @("-H", "Authorization: Bearer $token") + $curlArgs }
    & curl.exe @curlArgs
    if ($LASTEXITCODE -ne 0) { throw "Download failed (curl exit $LASTEXITCODE)" }

    $files = Join-Path $tmp "files"
    Expand-Archive -LiteralPath $zip -DestinationPath $files -Force
    if (-not (Test-Path (Join-Path $files "docker-compose.yml"))) { throw "The download doesn't look like the tracker package" }

    # New files in; .env, data and logs are never in the package so they stay.
    Copy-Item -Path (Join-Path $files "*") -Destination $dir -Recurse -Force

    # Keep the Wake-on-LAN details current (network card may have changed).
    try { & (Join-Path $dir "host-info.ps1") -Quiet } catch {}

    if ((Invoke-Docker "compose" "up" "-d" "--build") -ne 0) {
        throw "Restart failed: $($script:dockerOut | Select-Object -Last 5 | Out-String)"
    }

    Set-Content -LiteralPath $stampFile -Value $stamp
    Remove-Item -LiteralPath $tmp -Recurse -Force -ErrorAction SilentlyContinue
    Log "Updated and restarted"
    Status "updated" "Updated to the version from $($asset.updated_at)"
} catch {
    Log "Update check failed: $($_.Exception.Message)"
    Status "failed" $_.Exception.Message
    exit 1
}
