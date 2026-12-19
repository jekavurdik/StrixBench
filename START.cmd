@echo off
setlocal
cd /d "%~dp0"
set "reports=%LOCALAPPDATA%\StrixBench\Reports"
if not exist "%reports%\" mkdir "%reports%"
set "STRIX_SCRIPT=%~dp0Bench.ps1"
"%SystemRoot%\System32\WindowsPowerShell\v1.0\powershell.exe" -NoProfile -STA -ExecutionPolicy RemoteSigned -Command "try { $ErrorActionPreference='Stop'; & $env:STRIX_SCRIPT; if($LASTEXITCODE -eq 2){exit 2}; exit 0 } catch { $f=Join-Path $env:reports ('StrixBench_'+(Get-Date -Format yyyyMMdd_HHmmss_fff)+'_startup.txt'); $msg='StrixBench 0.2.3 | START.cmd | PS '+$PSVersionTable.PSVersion+' | '+$_.Exception.GetType().FullName+' | '+$_.CategoryInfo.Category+' | HRESULT '+$_.Exception.HResult; Write-Host $_.Exception.Message -ForegroundColor Red; Set-Content -LiteralPath $f -Value $msg -Encoding UTF8; Write-Host $f; exit 3 }"
set "rc=%errorlevel%"
if "%rc%"=="0" goto done
if "%rc%"=="2" goto done
if "%rc%"=="3" goto show
> "%reports%\StrixBench_startup.txt" echo StrixBench 0.2.3 - PowerShell launcher failed - exit %rc%
:show
call "%~dp0OPEN_LOGS.cmd"
:done
pause
exit /b %rc%
