$ErrorActionPreference='Stop'
Add-Type -AssemblyName @('System.Windows.Forms','UIAutomationClient','UIAutomationTypes')
$inv=[Globalization.CultureInfo]::InvariantCulture
$names=@('Balanced','Turbo','Silent')
$engine="$env:SystemRoot\System32\cscript.exe"
$homeDir=Join-Path $env:LOCALAPPDATA 'StrixBench'
$null=New-Item $homeDir -ItemType Directory -Force
$pending=Join-Path $homeDir 'restore.txt'
$changed=$false
$cancel=$true
function Read-Mode {
    for($i=0;$i -lt 4;$i++){
        try {
            $m=(Get-Content -LiteralPath $cfg -Raw -Encoding UTF8 | ConvertFrom-Json).performance_mode
            if("$m" -match '^[012]$'){return [int]$m}
        } catch {}
        Start-Sleep -Milliseconds 250
    }
    throw 'Не удалось прочитать режим. Выбери Balanced в G-Helper и подожди 5 секунд.'
}
function Check-AC {
    if([Windows.Forms.SystemInformation]::PowerStatus.PowerLineStatus -ne 'Online'){
        throw 'Нет питания от сети. Подключи штатный блок питания.'
    }
    if($cancel -and [Console]::KeyAvailable -and [Console]::ReadKey($true).Key -eq 'Escape'){throw 'Остановлено по Esc.'}
}
function Get-Button([int]$mode){
    $gh.Refresh()
    $win=$gh.MainWindowHandle
    if($win.ToInt64() -eq 0){throw 'Открой главное окно G-Helper и оставь его открытым.'}
    $root=[Windows.Automation.AutomationElement]::FromHandle($win)
    $id='button'+$names[$mode]
    $cond=[Windows.Automation.PropertyCondition]::new([Windows.Automation.AutomationElement]::AutomationIdProperty,$id)
    $btn=$root.FindFirst([Windows.Automation.TreeScope]::Descendants,$cond)
    if(!$btn -or !$btn.Current.IsEnabled){throw "Кнопка $id недоступна. Закрой дополнительные окна G-Helper. Проверь права запуска обеих программ."}
    return $btn.GetCurrentPattern([Windows.Automation.InvokePattern]::Pattern)
}
function Set-Profile([int]$mode) {
    Check-AC
    $button=Get-Button $mode
    if((Read-Mode) -eq $mode){return}
    $button.Invoke()
    Start-Sleep -Seconds 3
    for($i=0;$i -lt 10;$i++){
        if((Read-Mode) -eq $mode){return}
        Start-Sleep -Milliseconds 500
    }
    throw "G-Helper не подтвердил режим $($names[$mode])."
}
function Restore-Original {
    $script:cancel=$false
    Start-Sleep -Seconds 3
    Set-Profile $original
    Remove-Item -LiteralPath $pending
    $script:changed=$false
    Write-Host "Восстановлен режим $($names[$original])." -ForegroundColor Green
}
function Invoke-Metrics($op,$lines){
    $out=@($lines | & $engine //nologo "$PSScriptRoot\metrics.js" $op)
    if($LASTEXITCODE -ne 0 -or !$out.Count){throw 'Ошибка анализа. Проверь Windows Script Host и длительность захвата кадров.'}
    return $out
}
function Get-PresentMon {
    $tool=Join-Path $homeDir 'PresentMon.exe'
    $hashFile="$tool.sha256"
    if((Test-Path $tool) -and (Test-Path $hashFile) -and (Get-FileHash $tool).Hash -eq (Get-Content $hashFile -Raw).Trim()){return $tool}
    if((Read-Host 'Скачать консольный PresentMon 2.6.1 с GitHub Intel для измерения FPS? 1 = да') -ne '1'){throw 'Загрузка отменена.'}
    [Net.ServicePointManager]::SecurityProtocol=[Net.SecurityProtocolType]::Tls12
    $release=Invoke-RestMethod 'https://api.github.com/repos/GameTechDev/PresentMon/releases/tags/v2.6.1' -TimeoutSec 30
    $asset=$release.assets | Where-Object name -Match '^PresentMon[-_].*x64\.exe$' | Select-Object -First 1
    if(!$asset -or $asset.digest -notmatch '^sha256:[0-9a-f]{64}$' -or $asset.browser_download_url -notlike 'https://github.com/GameTechDev/PresentMon/releases/download/v2.6.1/*'){throw 'GitHub не вернул проверяемую версию PresentMon.'}
    Invoke-WebRequest $asset.browser_download_url -OutFile "$tool.tmp" -UseBasicParsing -TimeoutSec 100
    $hash=(Get-FileHash "$tool.tmp").Hash
    if("sha256:$hash" -ne $asset.digest){throw 'Контрольная сумма PresentMon не совпала.'}
    Move-Item "$tool.tmp" $tool -Force
    Set-Content $hashFile $hash -Encoding ASCII
    return $tool
}
function Start-Sampling {
    $smi="$env:SystemRoot\System32\nvidia-smi.exe"
    if(!(Test-Path $smi)){return}
    try {
        $sensor=[Diagnostics.Process]::new()
        $sensor.StartInfo.FileName=$smi
        $sensor.StartInfo.Arguments='-i 0 --query-gpu=power.draw,temperature.gpu --format=csv,noheader,nounits --loop-ms=1000'
        $sensor.StartInfo.UseShellExecute=$false
        $sensor.StartInfo.RedirectStandardOutput=$true
        $sensor.StartInfo.CreateNoWindow=$true
        $null=$sensor.Start()
        return $sensor
    } catch {return}
}
function Stop-Sampling($sensor){
    if(!$sensor){return}
    try {
        if(!$sensor.HasExited){$sensor.Kill()}
        $raw=$sensor.StandardOutput.ReadToEnd()
        $watts=@()
        $temps=@()
        foreach($sample in ($raw -split '\n')){
            $fields=$sample.Split(',')
            if($fields.Count -ne 2){continue}
            if($fields[0].Trim() -match '^[0-9]+(\.[0-9]+)?$'){$watts+=[double]::Parse($fields[0],$inv)}
            if($fields[1].Trim() -match '^[0-9]+$'){$temps+=[int]$fields[1]}
        }
        if($watts.Count -ge 20){$script:power=($watts | Measure-Object -Average).Average}
        if($temps.Count -ge 20){$script:temp=($temps | Measure-Object -Maximum).Maximum}
    } catch {} finally {$sensor.Dispose()}
}
function Measure-Game($file){
    if($gameProc.HasExited){throw 'Игра закрыта.'}
    $argsPM='--process_id '+$gameProc.Id+' --timed 30 --terminate_after_timed --no_console_stats --v1_metrics --session_name StrixBench'+$PID+' --output_file "'+$file+'"'
    $proc=[Diagnostics.Process]::new()
    $proc.StartInfo.FileName=$pm
    $proc.StartInfo.Arguments=$argsPM
    $proc.StartInfo.UseShellExecute=$false
    $null=$proc.Start()
    $sensor=Start-Sampling
    try {
        $clock=[Diagnostics.Stopwatch]::StartNew()
        while(!$proc.WaitForExit(500)){
            Check-AC
            if($clock.Elapsed.TotalSeconds -gt 48){throw 'Тайм-аут PresentMon.'}
        }
        if($proc.ExitCode -ne 0 -or !(Test-Path -LiteralPath $file)){throw 'PresentMon не начал запись. Проверь права доступа к сеансам ETW и указанный процесс.'}
    } finally {Stop-Sampling $sensor; if(!$proc.HasExited){$proc.Kill()}}
    $lines=@(Import-Csv -LiteralPath $file | ForEach-Object {
        if($_.MsBetweenPresents -and $_.SwapChainAddress){$_.SwapChainAddress+' '+$_.MsBetweenPresents}
    })
    if($lines.Count -lt 150){throw 'Слишком мало кадров. Выбери процесс самой игры и держи игру на переднем плане.'}
    $pair=(Invoke-Metrics frames $lines).Split(' ')
    return @([double]::Parse($pair[0],$inv),[double]::Parse($pair[1],$inv))
}
function Measure-Processor {
    $values=@()
    for($i=0;$i -lt 12;$i++){
        Check-AC
        $values+=[StrixWork]::Run()
    }
    $score=($values | Measure-Object -Average).Average
    return @($score,$score)
}
$lock=$null
try {
    $lock=[IO.File]::Open((Join-Path $homeDir 'bench.lock'),'OpenOrCreate','ReadWrite','None')
    Write-Host 'STRIX BENCH   /   0.1     •     Windows x64' -ForegroundColor Cyan
    Write-Host (Get-CimInstance Win32_ComputerSystem).Model
    Write-Host (Get-CimInstance Win32_Processor | Select-Object -First 1).Name
    Get-CimInstance Win32_VideoController | ForEach-Object {Write-Host $_.Name}
    Check-AC
    $apps=@(Get-Process -Name GHelper -ErrorAction SilentlyContinue)
    if($apps.Count -ne 1){throw 'Запусти один экземпляр GHelper.exe и открой его главное окно.'}
    $gh=$apps[0]
    $cfg=Join-Path $env:APPDATA 'GHelper\config.json'
    if($gh.Path){
        $localCfg=Join-Path (Split-Path $gh.Path) 'config.json'
        if(Test-Path -LiteralPath $localCfg){$cfg=$localCfg}
    }
    if(Test-Path $pending){
        $saved=(Get-Content $pending -Raw).Trim()
        if($saved -notmatch '^[012]$'){throw 'Неверный файл восстановления.'}
        $original=[int]$saved
        if((Read-Host "Предыдущий тест прерван. Вернуть $($names[$original])? 1 = вернуть, 2 = оставить текущий") -eq '1'){Restore-Original}
        else {if((Read-Host 'Чтобы удалить отметку восстановления, введи 2 ещё раз') -ne '2'){return}; Remove-Item $pending}
        $cancel=$true
    }
    Write-Host '1   Тест процессора     ~ 3 мин'
    Write-Host '2   Тест в игре         ~ 5 мин'
    $choice=Read-Host 'Выбери 1 или 2'
    if($choice -notin '1','2'){return}
    $kind='cpu'
    if($choice -eq '2'){
        $kind='game'
        $pm=Get-PresentMon
        Get-Process | Where-Object {$_.MainWindowTitle} | Format-Table -Property @('Id','ProcessName') -AutoSize | Out-Host
        $gameProc=Get-Process -Id ([int](Read-Host 'Введи числовой Id игры из списка'))
        Write-Host 'После старта за 15 секунд вернись в игру. Оставь одинаковую сцену без меню, загрузок и лимита FPS.'
    }else{
        Add-Type -TypeDefinition @'
using System;
using System.Diagnostics;
using System.Threading;
using System.Threading.Tasks;
public static class StrixWork {
    static uint Block(uint x){
        for(int j=0;j<32768;j++){
            x ^= x << 13; x ^= x >> 17; x ^= x << 5;
        }
        return x;
    }
    public static double Run(){
        int n=Environment.ProcessorCount;
        int count=0;
        uint expected=Block(1234567);
        var watch=Stopwatch.StartNew();
        Parallel.For(0,n,i=>{
            int local=0;
            do {
                if(Block(1234567)!=expected) throw new Exception("CPU mismatch");
                local++;
            } while(watch.ElapsedMilliseconds<1000);
            Interlocked.Add(ref count,local);
        });
        return count*0.032768/watch.Elapsed.TotalSeconds;
    }
}
'@
    }
    Write-Host 'Будут активированы Balanced, Turbo и Silent с твоими текущими настройками.' -ForegroundColor Yellow
    Write-Host 'Используй стабильные профили. Остановка — Esc в этом окне. Не закрывай G-Helper.'
    if((Read-Host '1 = начать') -ne '1'){return}
    $null=Invoke-Metrics cpu @('0 10 10','1 12 12','2 5 5','2 5 5','1 12 12','0 10 10')
    foreach($m in 0,1,2){$null=Get-Button $m}
    Start-Sleep -Seconds 3
    $original=Read-Mode
    $dir=Join-Path $homeDir (Get-Date -Format 'yyyyMMdd-HHmmss')
    $null=New-Item $dir -ItemType Directory
    $report=Join-Path $dir 'result.txt'
    Write-Host "Отчёт  $report"
    Set-Content $pending $original -Encoding ASCII
    $changed=$true
    $rows=@()
    $index=0
    try {
        if($kind -eq 'game'){Start-Sleep -Seconds 15}
        foreach($m in 0,1,2,2,1,0){
            $index++
            Write-Host "[$index/6] $($names[$m])" -ForegroundColor Cyan
            Set-Profile $m
            for($i=0;$i -lt 8;$i++){Check-AC; Start-Sleep -Seconds 1}
            if((Read-Mode) -ne $m){throw 'Режим изменился.'}
            $power=0
            $temp=0
            if($kind -eq 'game'){$v=Measure-Game (Join-Path $dir "frames$index.csv")}
            else {$v=Measure-Processor}
            Check-AC
            if((Read-Mode) -ne $m){throw 'Профиль сменился во время замера.'}
            $rows+=("$m "+$v[0].ToString('F5',$inv)+' '+$v[1].ToString('F5',$inv))
            $line='{0}   {1:N1}' -f $names[$m],$v[0]
            if($kind -eq 'game'){$line+=' FPS    1% Low  {0:N1}' -f $v[1]}
            else {$line+=' млн итераций/с'}
            if($power -gt 0){$line+='   GPU {0:N1} Вт   {1:N2} FPS/Вт' -f $power,($v[0]/$power)}
            if($temp -gt 0){$line+='   пик GPU {0} °C' -f $temp}
            Write-Host $line
            Add-Content $report $line -Encoding UTF8
        }
    } finally {Restore-Original}
    $results=@(Invoke-Metrics $kind $rows)
    if($results.Count -ne 4){throw 'Неполный результат анализа.'}
    $summary=@('','Среднее за два прогона')
    foreach($j in 0,1,2){
        $parts=$results[$j].Split(' ')
        $line='{0,-10} {1:N1}' -f $names[$j],[double]::Parse($parts[1],$inv)
        if($kind -eq 'game'){$line+=' FPS    1% Low  {0:N1}' -f [double]::Parse($parts[2],$inv)}
        else {$line+=' млн итераций/с'}
        if($parts[3] -eq '1'){$line+='   большой разброс'}
        $summary+=$line
    }
    $best=[int]$results[3]
    if($best -lt 0){$summary+='Нет надёжного выбора. Повтори тест в одинаковых условиях.'}
    else {$summary+="Рекомендация для этого теста — $($names[$best])"}
    $summary | Add-Content $report -Encoding UTF8
    $summary | ForEach-Object {Write-Host $_ -ForegroundColor Cyan}
    if($best -ge 0 -and $best -ne $original -and (Read-Host '1 = применить рекомендацию, Enter = сохранить исходный режим') -eq '1'){
        Set-Content $pending $original -Encoding ASCII
        $changed=$true
        Set-Profile $best
        Remove-Item $pending
        $changed=$false
        Write-Host "Выбран $($names[$best])"
    }
} catch {Write-Host $_.Exception.Message -ForegroundColor Red}
finally {
    if($changed){
        try {Restore-Original} catch {Write-Host "Верни вручную $($names[$original]) в G-Helper или запусти тест заново для восстановления." -ForegroundColor Yellow}
    }
    if($lock){$lock.Dispose()}
}

