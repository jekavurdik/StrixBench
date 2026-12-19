param([string]$MockExecutable)
$ErrorActionPreference='Stop'
$source=Get-Content (Join-Path $PSScriptRoot 'Bench.ps1') -Raw -Encoding UTF8
$start=$source.IndexOf('function Get-TraceReason')
$end=$source.IndexOf('function Measure-Game')
. ([scriptblock]::Create($source.Substring($start,$end-$start)))
function Check-AC {}
function Write-EventLine($message){$script:log+=$message}
$log=@()
if((Get-TraceReason 'failed to start trace session: error code 1450.') -notmatch '1450'){throw 'Numeric failure'}
if((Get-TraceReason 'failed to start trace session: access denied.') -notmatch 'ETW 5'){throw 'Access failure'}
if((Get-TraceReason 'a trace session named PRIVATE is already running') -notmatch '183'){throw 'Collision'}
if((Get-TraceReason 'PRIVATE') -match 'PRIVATE'){throw 'Data leak'}
if($MockExecutable){
    $pm=$MockExecutable
    if((Test-Capture) -ne 'minimal' -or $log.Count -ne 2 -or $log[0] -notmatch '1450'){throw 'Subprocess capture'}
}
function Invoke-Trace($processId,$file,$variant){
    $script:attempts+=$variant
    if($variant -eq $script:working){return [pscustomobject]@{Code=0;Reason='OK'}}
    return [pscustomobject]@{Code=6;Reason='ETW 1450'}
}
$attempts=@()
$working='full'
if((Test-Capture) -ne 'full' -or $attempts.Count -ne 1){throw 'Normal capture'}
$attempts=@()
$working='minimal'
if((Test-Capture) -ne 'minimal' -or $attempts.Count -ne 2){throw 'Fallback'}
$working='none'
try {Test-Capture;throw 'Uncaught failure'} catch {if($_.Exception.Message -notmatch 'ETW 1450'){throw}}
function Read-Host {return 'bfv.exe'}
function Get-Process { [pscustomobject]@{ProcessName='bfv';Id=999999;MainWindowTitle=''} }
if((Select-Game).Id -ne 999999){throw 'Process without title'}
Write-Host 'PASS ETW error classification, fallback, process by name'
