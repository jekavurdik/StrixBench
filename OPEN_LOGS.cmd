@echo off
setlocal
set "reports=%LOCALAPPDATA%\StrixBench\Reports"
if not exist "%reports%\" mkdir "%reports%"
start "" "%SystemRoot%\explorer.exe" "%reports%"
