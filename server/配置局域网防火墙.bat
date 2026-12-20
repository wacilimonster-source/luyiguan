@echo off
rem Configure Windows Firewall rules (Private profile only) for AV Pocket LAN access.
rem NOTE: Keep this file ASCII-only; cmd.exe reads .bat using OEM codepage.

net session >nul 2>&1
if %errorLevel% neq 0 (
  echo Requesting Administrator privileges...
  powershell -NoProfile -Command "Start-Process -FilePath '%~f0' -Verb RunAs"
  exit /b 0
)

echo Configuring Windows Firewall rules for AV Pocket (Private network only)...
powershell -NoProfile -Command ^
  "Remove-NetFirewallRule -DisplayName 'AV Pocket HTTP 8765' -ErrorAction SilentlyContinue; " ^
  "Remove-NetFirewallRule -DisplayName 'AV Pocket Discovery UDP 8766' -ErrorAction SilentlyContinue; " ^
  "New-NetFirewallRule -DisplayName 'AV Pocket HTTP 8765' -Direction Inbound -Action Allow -Protocol TCP -LocalPort 8765 -Profile Private | Out-Null; " ^
  "New-NetFirewallRule -DisplayName 'AV Pocket Discovery UDP 8766' -Direction Inbound -Action Allow -Protocol UDP -LocalPort 8766 -Profile Private | Out-Null; " ^
  "Write-Host 'Done! Private network rules enabled for TCP 8765 and UDP 8766.' -ForegroundColor Green"
echo.
pause
