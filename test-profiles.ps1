# Exercise the real decision logic with simulated UI and configuration.
$ErrorActionPreference='Stop'
$source=Get-Content (Join-Path $PSScriptRoot 'Bench.ps1') -Raw -Encoding UTF8
$start=$source.IndexOf('function Find-ProfileControl')
$end=$source.IndexOf('function Restore-Original')
. ([scriptblock]::Create($source.Substring($start,$end-$start)))
$names=@('Balanced','Turbo','Silent')
$ru=[pscustomobject]@{Id='';Label='Сбалансированный';IsButton=$true}
$exact=[pscustomobject]@{Id='buttonBalanced';Label='';IsButton=$true}
if((Find-ProfileControl @($ru,$exact) 0) -ne $exact){throw 'ID priority'}
if((Find-ProfileControl @($ru) 0) -ne $ru){throw 'Localized label'}
if(Find-ProfileControl @($ru,$ru) 0){throw 'Ambiguity'}
if(Find-ProfileControl @() 0){throw 'Missing'}
function Check-AC {}
function Start-Sleep {}
function Write-EventLine {}
function Write-Fault {throw 'Unexpected failure'}
function Read-Mode {
    $script:reads++
    if($script:reads -eq 3 -and $script:manual){$script:currentMode=1}
    return $script:currentMode
}
function Get-UiaButton {if($script:primary){return 'uia'}}
function Get-NativeButton {$script:nativeCalls++;return 'msaa'}
$nativeCalls=0
$primary=$true
if((Get-Button 1) -ne 'uia' -or $nativeCalls -ne 0){throw 'UIA priority'}
$primary=$false
if((Get-Button 1) -ne 'msaa' -or $nativeCalls -ne 1){throw 'MSAA fallback'}
function Get-Button {
    $script:calls++
    if($script:auto){
        $obj=[pscustomobject]@{}
        $obj | Add-Member ScriptMethod Invoke {$script:currentMode=2}
        return $obj
    }
}
$calls=0
$reads=0
$currentMode=0
Set-Profile 0
if($calls){throw 'Active Balanced must not need UI access'}
$reads=0
$manual=$true
Set-Profile 1
if($currentMode -ne 1 -or $reads -ne 3){throw 'Manual confirmation'}
$manual=$false
$auto=$true
Set-Profile 2
if($currentMode -ne 2){throw 'Automatic switch'}
$auto=$false
if((Set-Profile 0 -Probe) -ne $false){throw 'Probe must stop when no control exists'}
$currentMode=0
$auto=$true
if((Set-Profile 2 -Probe) -ne $true){throw 'Probe confirmation'}
$auto=$false
try {Set-Profile 0; throw 'Missing timeout'} catch {if($_.Exception.Message -notlike '*90 секунд*'){throw}}
Write-Host 'PASS profile selection, active mode, manual confirmation, automatic switch, timeout'
