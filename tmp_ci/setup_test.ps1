# BRANCH ONLY: runs our own setup and update scripts on a throwaway Windows
# machine. "docker" is a stand-in that notes what it's asked and starts the
# tracker directly.
$ErrorActionPreference = "Stop"
$root = (Get-Location).Path
$bin = "$env:RUNNER_TEMP\fakebin"; New-Item -ItemType Directory -Force $bin | Out-Null
$src = @"
using System; using System.IO; using System.Diagnostics;
public class P { public static int Main(string[] a) {
  string line = string.Join(" ", a);
  File.AppendAllText(Environment.GetEnvironmentVariable("FAKE_LOG"), line + "\n");
  Console.Error.WriteLine("Building...");
  if (line.StartsWith("compose up")) {
    var p = new ProcessStartInfo("python", "-m uvicorn app.main:app --host 0.0.0.0 --port " + Environment.GetEnvironmentVariable("FAKE_PORT"));
    p.WorkingDirectory = Environment.GetEnvironmentVariable("FAKE_APP"); p.UseShellExecute = true; p.WindowStyle = ProcessWindowStyle.Hidden;
    Process.Start(p);
  }
  return line.StartsWith("port") ? 1 : 0; } }
"@
Set-Content "$bin\p.cs" $src
& "$env:WINDIR\Microsoft.NET\Framework64\v4.0.30319\csc.exe" /nologo /out:"$bin\docker.exe" "$bin\p.cs"
$env:PATH = "$bin;$env:PATH"; $env:FAKE_LOG = "$bin\log.txt"; $env:FAKE_PORT = "8080"
$dir = "$env:RUNNER_TEMP\server"; Copy-Item "$root\tracker" $dir -Recurse
$env:FAKE_APP = $dir; $env:API_TOKEN = "test-token-0123456789abcdef"; $env:DATABASE_URL = "sqlite:///./x.db"
function Check($what, $ok) { if ($ok) { "PASS $what" } else { "FAIL $what"; $script:bad = 1 } }
$ErrorActionPreference = "Continue"
foreach ($f in Get-ChildItem $root -Recurse -Filter *.ps1 | Where-Object { $_.FullName -notmatch "tmp_ci|windows\\flutter" }) {
  $e = $null; [void][Management.Automation.Language.Parser]::ParseFile($f.FullName, [ref]$null, [ref]$e)
  Check "parses: $($f.Directory.Name)\$($f.Name)" ($e.Count -eq 0)
}
$out = "" | powershell.exe -NoProfile -ExecutionPolicy Bypass -File "$dir\setup.ps1" 2>&1 | Out-String
$out -replace "[0-9a-f]{64}", "(token)"
$env1 = Get-Content "$dir\.env" -Raw
Check "setup finishes" ($out -match "ALL DONE")
Check "makes passwords and picks a port" ($env1 -match "API_TOKEN=[0-9a-f]{64}" -and $env1 -match "POSTGRES_PASSWORD=[0-9a-f]{64}" -and $env1 -match "TRACKER_PORT=8080")
Check "firewall opened" ([bool](Get-NetFirewallRule -DisplayName "Media Tracker" -ErrorAction SilentlyContinue))
Check "automatic updates scheduled" ([bool](Get-ScheduledTask -TaskName "Media Tracker updates" -ErrorAction SilentlyContinue))
Check "server page answers" ((Invoke-WebRequest http://localhost:8080/server -UseBasicParsing).StatusCode -eq 200)
$out = "" | powershell.exe -NoProfile -ExecutionPolicy Bypass -File "$dir\setup.ps1" 2>&1 | Out-String
Check "running it again keeps the passwords" ((Get-Content "$dir\.env" -Raw) -eq $env1 -and $out -match "existing settings")
# The updater, from the package published now.
powershell.exe -NoProfile -ExecutionPolicy Bypass -File "$dir\update-server.ps1" -Manual
$s = Get-Content "$dir\control\update-status.json" -Raw; $s
Check "installs the published package" ($s -match '"updated"')
Check "keeps the settings" ((Get-Content "$dir\.env" -Raw) -eq $env1)
powershell.exe -NoProfile -ExecutionPolicy Bypass -File "$dir\update-server.ps1" -Manual
Check "second time: up to date" ((Get-Content "$dir\control\update-status.json" -Raw) -match 'up-to-date')
Get-Content "$dir\update.log"
"DOCKER WAS ASKED:"; Get-Content "$bin\log.txt"
exit [int]$script:bad
