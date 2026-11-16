# Media Tracker - restore a backup
# Puts the server back to how it was at one of the backups in .\backups.
# Everything recorded after that backup is lost.

$ErrorActionPreference = "Stop"
Set-Location -LiteralPath $PSScriptRoot

function Say($text, $color = "White") { Write-Host $text -ForegroundColor $color }
function Invoke-Docker {
    $old = $ErrorActionPreference
    $ErrorActionPreference = "Continue"
    try { & docker.exe @args 2>&1 | ForEach-Object { Write-Host "  $_" }; return $LASTEXITCODE }
    finally { $ErrorActionPreference = $old }
}

$files = @(Get-ChildItem -Path "backups" -Filter "tracker-*.dump" -ErrorAction SilentlyContinue | Sort-Object Name -Descending)
if ($files.Count -eq 0) { Say "No backups found in the backups folder." "Yellow"; Read-Host "Press Enter to close"; exit 1 }

Say "Backups (newest first):" "Cyan"
for ($i = 0; $i -lt [Math]::Min($files.Count, 20); $i++) {
    $f = $files[$i]
    Say ("  {0,2}. {1}  ({2:N1} MB)" -f ($i + 1), $f.LastWriteTime.ToString("ddd MMM d yyyy h:mm tt"), ($f.Length / 1MB))
}
$pick = Read-Host "Which one? (Enter for 1, the newest)"
if (-not $pick) { $pick = "1" }
$n = 0
if (-not [int]::TryParse($pick, [ref]$n) -or $n -lt 1 -or $n -gt $files.Count) { Say "That's not one of the numbers." "Red"; Read-Host "Press Enter to close"; exit 1 }
$file = $files[$n - 1]

Say ""
Say "This puts history, library, profiles and settings back to $($file.LastWriteTime.ToString('ddd MMM d h:mm tt'))." "Yellow"
Say "Anything watched or changed after that is lost." "Yellow"
if ((Read-Host "Type YES to restore") -ne "YES") { Say "Nothing changed."; exit 0 }

Say "Stopping the tracker..."
Invoke-Docker compose stop api | Out-Null
Say "Restoring $($file.Name)..."
$code = Invoke-Docker compose exec -T backup pg_restore --clean --if-exists --no-owner -h db -U tracker -d tracker "/backups/$($file.Name)"
Say "Starting the tracker..."
Invoke-Docker compose start api | Out-Null
if ($code -eq 0) { Say "[ok] Restored." "Green" } else { Say "[!] pg_restore reported problems (above). The tracker is running; check the app." "Yellow" }
Read-Host "Press Enter to close"
