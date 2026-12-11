# Voice assistant auto start: opens the Claude app and runs over_send once (no duplicates).
$over = Join-Path ([Environment]::GetFolderPath('Desktop')) 'over_send.ps1'
$log  = Join-Path $env:TEMP 'voice_assistant_start.log'
function Write-StartLog($m) { Add-Content -Path $log -Value ((Get-Date -Format 'MM-dd HH:mm:ss') + ' ' + $m) -Encoding UTF8 }

# 1. Claude desktop app
if (-not (Get-Process Claude -ErrorAction SilentlyContinue | Where-Object { $_.Path -like '*WindowsApps*' })) {
    Start-Process 'explorer.exe' 'shell:AppsFolder\Claude_pzs8sxrjxfjjc!Claude'
    Write-StartLog 'Claude app started'
}

# 2. over_send (skip if already running)
$running = Get-CimInstance Win32_Process -Filter "Name='powershell.exe'" | Where-Object { $_.CommandLine -match 'over_send\.ps1' }
if ($running) { Write-StartLog 'over_send already running'; return }
if (-not (Test-Path -LiteralPath $over)) { Write-StartLog "over_send not found: $over"; return }
Start-Process powershell.exe -WindowStyle Hidden -ArgumentList @('-NoProfile','-ExecutionPolicy','Bypass','-WindowStyle','Hidden','-File',"`"$over`"")
Write-StartLog 'over_send started'
