@echo off
rem AV media library local helper - double-click to launch (no console window)
rem NOTE: keep this file ASCII-only; cmd.exe reads .bat with the OEM codepage
cd /d "%~dp0"
rem avhelper.py lives in a subfolder whose name is not ASCII, so locate it by scanning instead of hardcoding it
for /d %%D in ("%~dp0*") do if exist "%%~fD\avhelper.py" set "HELPER=%%~fD\avhelper.py"
if not defined HELPER (
  echo avhelper.py not found under "%~dp0"
  pause
  exit /b 1
)
rem close the previous helper first: kill whatever is listening on the helper port
for /f "tokens=5" %%P in ('netstat -ano ^| findstr /C:":8765 " ^| findstr /C:"LISTENING"') do taskkill /F /PID %%P >nul 2>&1
ping -n 2 127.0.0.1 >nul
if exist "C:\Program Files\Python312\pythonw.exe" (
  start "" "C:\Program Files\Python312\pythonw.exe" "%HELPER%"
) else (
  start "" pythonw "%HELPER%"
)
ping -n 3 127.0.0.1 >nul
start "" "http://127.0.0.1:8765/"
