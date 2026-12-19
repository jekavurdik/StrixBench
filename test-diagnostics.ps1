# Isolated test copies use mocked hardware. No Windows controls or real profiles are touched.
$ErrorActionPreference='Stop'
$root=Join-Path ([IO.Path]::GetTempPath()) ([guid]::NewGuid().ToString())
$null=[IO.Directory]::CreateDirectory($root)
$old=$env:LOCALAPPDATA
$oldApp=$env:APPDATA
$oldRoot=$env:SystemRoot
try {
    $env:LOCALAPPDATA=$root
    $env:APPDATA=$root
    if(!$env:SystemRoot){$env:SystemRoot=$root}
    $src=Get-Content -LiteralPath (Join-Path $PSScriptRoot 'Bench.ps1') -Raw -Encoding UTF8
    $tokens=$null
    $errs=$null
    $null=[Management.Automation.Language.Parser]::ParseInput($src,[ref]$tokens,[ref]$errs)
    if($errs.Count){throw $errs[0]}
    $stub=@'
function Add-Type {}
function Get-CimInstance { [pscustomobject]@{Model='Test';Name='Sim';DriverVersion='1'} }
function Get-Process { [pscustomobject]@{Path=$null} }
function Start-Process {}
function Read-Host { if($env:SB_CASE -eq 'probe' -and $args[0] -like 'Выбери*'){return '3'}; if($args[0] -like '*применить*'){return ''}; '1' }
function Start-Sleep {}
function Check-AC {}
function Get-Button {}
function Read-Mode { return [int]$script:mockMode }
function Invoke-Metrics { return @('0 101 101 0','1 110 110 0','2 90 90 0','1') }
function Set-Profile { $script:mockMode=$args[0]; if($args[1] -eq '-Probe'){return $true}; if($script:stage -match 'Восстановление' -and $env:SB_CASE -eq 'double'){throw 'restore failed'} }
function Measure-Processor {
    if($env:SB_CASE -eq 'native'){[IO.File]::ReadAllText((Join-Path $env:LOCALAPPDATA 'PRIVATE-USERNAME'))}
    if($env:SB_CASE -eq 'success'){return @(101,101)}
    throw 'test failure'
}
'@
    $src=$src.Replace('$lock=$null',($stub+[Environment]::NewLine+'$lock=$null'))
    $src=$src.Replace('$([Windows.Forms.SystemInformation]::PowerStatus.PowerLineStatus)','Online')
    $file=Join-Path $root 'Bench.ps1'
    Set-Content -LiteralPath $file -Value $src -Encoding UTF8
    foreach($case in 'double','single','native','success','probe'){
        $env:SB_CASE=$case
        $env:LOCALAPPDATA=Join-Path $root $case
        & (Get-Process -Id $PID).Path -NoProfile -File $file | Out-Null
        if($LASTEXITCODE -ne $(if($case -in 'success','probe'){0}else{2})){throw "exit $LASTEXITCODE"}
        $reports=Join-Path $env:LOCALAPPDATA 'StrixBench/Reports'
        $log=Get-Content -LiteralPath (Get-ChildItem $reports -Filter '*.txt').FullName -Raw -Encoding UTF8
        if($log.Contains($root) -or $log.Contains('PRIVATE-USERNAME')){throw 'Path leak'}
        if($case -eq 'probe'){
            if(!$log.Contains('Оба переключения подтверждены') -or !$log.Contains('Восстановлен Balanced') -or $log.Contains('замер')){throw $log}
            Write-Host 'PASS probe'
            continue
        }
        if($case -eq 'success'){
            if(!$log.Contains('cpu 6/6 Balanced') -or !$log.Contains('Рекомендация') -or !$log.Contains('Итог | Завершено')){throw $log}
            Write-Host "PASS $case"
            continue
        }
        if($log -notmatch 'Bench.ps1 L\d+' -or $log -notmatch 'cpu 1/6 Balanced'){throw $log}
        if($case -ne 'native' -and !$log.Contains('test failure')){throw $log}
        if($case -eq 'double'){
            if(!$log.Contains('restore failed') -or !$log.Contains('Ошибка восстановления')){throw $log}
        }elseif(!$log.Contains('Восстановлен Balanced')){throw $log}
        Write-Host "PASS $case"
    }
} finally {
    $env:LOCALAPPDATA=$old
    $env:APPDATA=$oldApp
    $env:SystemRoot=$oldRoot
    Remove-Item Env:SB_CASE -ErrorAction SilentlyContinue
    Remove-Item -LiteralPath $root -Recurse -Force
}
