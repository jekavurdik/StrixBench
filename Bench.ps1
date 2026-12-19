$ErrorActionPreference='Stop'
$stage='Запуск'
$status='Прервано'
$diag=$null
$failedLog=$false
$seenFailure=$false
function Write-EventLine([string]$message,[string]$level='INFO'){
    try {
        $message=$message -replace '[\r\n\t]+',' '
        $entry='{0} [{1}] {2} | {3}' -f (Get-Date -Format 'HH:mm:ss.fff'),$level,$script:stage,$message
        [IO.File]::AppendAllText($script:diag,$entry+[Environment]::NewLine,[Text.Encoding]::UTF8)
    } catch {
        if(!$script:failedLog){Write-Host 'Не удалось записать журнал. Проверь доступ к папке и свободное место.' -ForegroundColor Yellow}
        $script:failedLog=$true
    }
}
function Set-Step([string]$name){
    $script:stage=$name
    Write-EventLine 'Начало'
}
function Write-Fault($record,[string]$level='ERROR'){
    if($level -eq 'ERROR'){$script:seenFailure=$true}
    try {
        $ex=$record.Exception
        $pos=$record.InvocationInfo
        $code=($record.FullyQualifiedErrorId -split ',')[0]
        if($code -notmatch '^[A-Za-z0-9._-]{1,90}$'){$code='ScriptError'}
        $detail="Bench.ps1 L$($pos.ScriptLineNumber):$($pos.OffsetInLine) | $($ex.GetType().FullName) | $($record.CategoryInfo.Category) | $code | HRESULT $('0x{0:X8}' -f $ex.HResult)"
        # Only the app's own throws use controlled strings. Other exceptions may include user input.
        if($ex.WasThrownFromThrowStatement -and $pos.ScriptName -eq $PSCommandPath -and $pos.Line -match '\bthrow\s+'){
            $detail+=' | '+$ex.Message
        }else{
            $detail+=' | '+$ex.GetBaseException().GetType().Name
            if($ex -is [ComponentModel.Win32Exception]){$detail+=" | Win32=$($ex.NativeErrorCode)"}
            if($ex.Response.StatusCode){$detail+=" | HTTP=$([int]$ex.Response.StatusCode)"}
        }
        Write-EventLine $detail $level
        $trace=@([regex]::Matches([string]$record.ScriptStackTrace,'(?i)Bench\.ps1:\D*?(\d+)') | ForEach-Object {$_.Groups[1].Value})
        if($trace.Count){Write-EventLine ('Строки вызовов '+($trace -join ' > ')) $level}
    } catch {Write-EventLine 'Ошибка при разборе исключения' $level}
}
$inv=[Globalization.CultureInfo]::InvariantCulture
$names=@('Balanced','Turbo','Silent')
$engine="$env:SystemRoot\System32\cscript.exe"
$homeDir=Join-Path $env:LOCALAPPDATA 'StrixBench'

$pending=Join-Path $homeDir 'restore.txt'
$changed=$false
$cancel=$true
function Read-Mode {
    for($i=0;$i -lt 4;$i++){
        try {
            $m=(Get-Content -LiteralPath $cfg -Raw -Encoding UTF8 | ConvertFrom-Json).performance_mode
            if("$m" -match '^[012]$'){return [int]$m}
        } catch {if($i -eq 3){Write-Fault $_ 'WARN'}}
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
function Find-ProfileControl($controls,[int]$mode){
    $labels=switch($mode){
        0 {'Balanced','Баланс','Сбалансированный','Сбалансир.','Ausbalanciert','Gebalanceerd'}
        1 {'Turbo','Турбо'}
        2 {'Silent','Тихий','Тихо','Leise','Stil'}
    }
    $id='button'+$names[$mode]
    $exact=@($controls | Where-Object {$_.Id -eq $id})
    if($exact.Count -eq 1){return $exact[0]}
    if($exact.Count -gt 1){return}
    $byName=@($controls | Where-Object {$_.IsButton -and ($labels -contains $_.Label) -and $_.Id -notmatch '^button(Balanced|Turbo|Silent)$'})
    if($byName.Count -eq 1){return $byName[0]}
}
function Get-NativeButton([int]$mode){
    if(!('StrixButton' -as [type])){
        Add-Type -ReferencedAssemblies @('Accessibility.dll','System.dll') -TypeDefinition @'
using System;
using System.Collections.Generic;
using System.Runtime.InteropServices;
using Accessibility;

public sealed class StrixButton {
    delegate bool Callback(IntPtr window, IntPtr context);
    [DllImport("user32.dll")] static extern bool EnumWindows(Callback callback, IntPtr ctx);
    [DllImport("user32.dll")] static extern bool EnumChildWindows(IntPtr parent, Callback callback, IntPtr ctx);
    [DllImport("user32.dll")] static extern bool IsWindowVisible(IntPtr hwnd);
    [DllImport("user32.dll")] static extern bool IsWindowEnabled(IntPtr hwnd);
    [DllImport("user32.dll")] static extern uint GetWindowThreadProcessId(IntPtr hwnd, out uint pid);
    [DllImport("oleacc.dll")] static extern int AccessibleObjectFromWindow(IntPtr hwnd, uint objectId, ref Guid iid, [MarshalAs(UnmanagedType.Interface)] out IAccessible result);
    [DllImport("user32.dll",CharSet=CharSet.Unicode)] static extern int GetClassName(IntPtr hwnd,System.Text.StringBuilder text,int count);
    [DllImport("user32.dll",EntryPoint="SendMessageTimeoutW",CharSet=CharSet.Unicode,SetLastError=true)]
    static extern IntPtr ReadText(IntPtr hwnd,uint msg,UIntPtr size,System.Text.StringBuilder text,uint flags,uint timeout,out UIntPtr result);
    [DllImport("user32.dll",EntryPoint="SendMessageTimeoutW",SetLastError=true)]
    static extern IntPtr Click(IntPtr hwnd,uint msg,UIntPtr wp,IntPtr lp,uint flags,uint timeout,out UIntPtr result);
    public bool ByCaption {get; private set;}
    public static int NativeCount, NamedCount;
    static string Caption(IntPtr h){
        var cls=new System.Text.StringBuilder(128);
        if(GetClassName(h,cls,cls.Capacity)==0) return null;
        string type=cls.ToString();
        if(!type.Equals("Button",StringComparison.OrdinalIgnoreCase) &&
           !(type.StartsWith("WindowsForms",StringComparison.OrdinalIgnoreCase) &&
             type.IndexOf(".BUTTON.",StringComparison.OrdinalIgnoreCase)>=0)) return null;
        NativeCount++;
        UIntPtr result;
        var text=new System.Text.StringBuilder(96);
        if(ReadText(h,13,(UIntPtr)96u,text,2,100,out result)==IntPtr.Zero){
            if(Marshal.GetLastWin32Error()==5) Denied++;
            return null;
        }
        var label=text.ToString().Replace("&","").Trim();
        if(label.Length==0) return null;
        NamedCount++;
        return label;
    }
    IntPtr handle;
    uint owner;
    public string Label {get; private set;}
    public bool IsButton {get {return true;}}
    public string Id {get {return "";}}
    public bool Enabled {get {return IsWindowEnabled(handle);}}
    public static int Children, Accessible, Denied;
    static bool Matches(IntPtr window, uint process){
        uint pid;
        return GetWindowThreadProcessId(window, out pid)!=0 && pid==process && IsWindowVisible(window);
    }
    static IAccessible Read(IntPtr window){
        Guid iid=typeof(IAccessible).GUID;
        IAccessible obj;
        int hr=AccessibleObjectFromWindow(window,0xfffffffc,ref iid,out obj);
        if(hr==unchecked((int)0x80070005)) Denied++;
        return hr==0 ? obj : null;
    }
    public static StrixButton[] ListButtons(uint process){
        var items=new List<StrixButton>();
        NativeCount=NamedCount=Children=Accessible=Denied=0;
        EnumWindows(delegate(IntPtr window,IntPtr ctx){
            if(!Matches(window,process)) return true;
            EnumChildWindows(window,delegate(IntPtr child,IntPtr data){
                if(!Matches(child,process)) return true;
                Children++;
                try {
                    string caption=Caption(child);
                    var obj=Read(child);
                    if(obj!=null) Accessible++;
                    if(caption!=null && (obj==null || Convert.ToInt32(obj.get_accRole(0))!=43 || String.IsNullOrWhiteSpace(obj.get_accName(0)))){
                        items.Add(new StrixButton{handle=child,owner=process,Label=caption,ByCaption=true});
                        return true;
                    }
                    if(obj==null) return true;
                    if(Convert.ToInt32(obj.get_accRole(0))==43)
                        items.Add(new StrixButton{handle=child,owner=process,Label=(obj.get_accName(0)??"").Trim()});
                } catch(COMException) {} catch(UnauthorizedAccessException){Denied++;}
                  catch(ArgumentException) {} catch(InvalidCastException) {} catch(FormatException) {}
                return true;
            },IntPtr.Zero);
            return true;
        },IntPtr.Zero);
        return items.ToArray();
    }
    public void Invoke(){
        if(!Matches(handle,owner) || !Enabled) throw new InvalidOperationException();
        if(ByCaption){
            if(Caption(handle)!=Label || !Matches(handle,owner)) throw new InvalidOperationException();
            UIntPtr result;
            if(Click(handle,0xF5,UIntPtr.Zero,IntPtr.Zero,2,1000,out result)==IntPtr.Zero)
                throw new System.ComponentModel.Win32Exception(Marshal.GetLastWin32Error());
            return;
        }
        var obj=Read(handle);
        if(obj==null || Convert.ToInt32(obj.get_accRole(0))!=43 || (obj.get_accName(0)??"").Trim()!=Label)
            throw new InvalidOperationException();
        obj.accDoDefaultAction(0);
    }
}
'@
    }
    $gh.Refresh()
    if($gh.HasExited){return}
    $list=[StrixButton]::ListButtons($gh.Id)
    $found=Find-ProfileControl $list $mode
    Write-EventLine "MSAA $($names[$mode]) дочерних окон=$([StrixButton]::Children) доступно=$([StrixButton]::Accessible) отказов=$([StrixButton]::Denied) кнопок=$($list.Length) найдено=$([bool]$found)"
    Write-EventLine "Win32 кнопок=$([StrixButton]::NativeCount) подписей=$([StrixButton]::NamedCount) выбор по подписи=$([bool]$found.ByCaption)"
    if($found -and $found.Enabled){return $found}
}
function Get-Button([int]$mode){
    try {$primary=Get-UiaButton $mode} catch {Write-Fault $_ 'WARN';$primary=$null}
    if($primary){return $primary}
    return Get-NativeButton $mode
}
function Get-UiaButton([int]$mode){
    $gh.Refresh()
    if($gh.HasExited){throw 'G-Helper закрыт.'}
    $pidFilter=[Windows.Automation.PropertyCondition]::new([Windows.Automation.AutomationElement]::ProcessIdProperty,[int]$gh.Id)
    $windows=[Windows.Automation.AutomationElement]::RootElement.FindAll([Windows.Automation.TreeScope]::Children,$pidFilter)
    $scanned=0
    $controls=@(
        foreach($window in $windows){
            try {
                if($window.Current.IsOffscreen){continue}
                foreach($el in $window.FindAll([Windows.Automation.TreeScope]::Descendants,[Windows.Automation.Condition]::TrueCondition)){
                    $info=$el.Current
                    $scanned++
                    if($info.ProcessId -ne $gh.Id){continue}
                    $isButton=$info.ControlType -eq [Windows.Automation.ControlType]::Button
                    if($isButton -or $info.AutomationId -match '^button(Balanced|Turbo|Silent)$'){
                        [pscustomobject]@{Id=$info.AutomationId; Label=([string]$info.Name).Trim(); IsButton=$isButton; Enabled=$info.IsEnabled; Element=$el}
                    }
                }
            } catch {Write-Fault $_ 'WARN'}
        }
    )
    $found=Find-ProfileControl $controls $mode
    Write-EventLine "UIA $($names[$mode]) окон=$($windows.Count) просмотрено=$scanned элементов=$($controls.Count) найдено=$([bool]$found)"
    if(!$found){return}
    if(!$found.Enabled){Write-EventLine 'Кнопка отключена' 'WARN';return}
    $pattern=$null
    if($found.Element.TryGetCurrentPattern([Windows.Automation.InvokePattern]::Pattern,[ref]$pattern)){return $pattern}
    Write-EventLine 'InvokePattern недоступен' 'WARN'
}
function Set-Profile([int]$mode,[switch]$Probe) {
    Check-AC
    $target=$names[$mode]
    $current=Read-Mode
    Write-EventLine "Текущий $($names[$current]) | запрошен $target"
    if($current -eq $mode){return}
    $invoked=$false
    try {
        $button=Get-Button $mode
        if($button){$button.Invoke(); $invoked=$true}
    } catch {Write-Fault $_ 'WARN'}
    if($invoked){
        Start-Sleep -Seconds 3
        for($i=0;$i -lt 10;$i++){
            Check-AC
            if((Read-Mode) -eq $mode){Write-EventLine "Подтверждён $target";if($Probe){return $true};return}
            Start-Sleep -Milliseconds 500
        }
        Write-EventLine 'Автоматическое переключение не подтверждено' 'WARN'
    }
    if($Probe){Write-EventLine 'Проверка без ручной подмены завершена' 'WARN';return $false}
    $script:manualUsed=$true
    Write-EventLine "Ожидание ручного выбора $target" 'WARN'
    $hint=@('Сбалансированный','Турбо','Тихий')[$mode]
    Write-Host "В G-Helper выбери $target ($hint). Жду до 90 секунд. Enter нажимать не нужно." -ForegroundColor Yellow
    if($kind -eq 'game'){Write-Host 'После выбора сразу вернись в игру.'}
    for($i=0;$i -lt 90;$i++){
        Check-AC
        if((Read-Mode) -eq $mode){Write-EventLine "Подтверждён вручную $target";return}
        Start-Sleep -Seconds 1
    }
    throw "G-Helper не подтвердил режим $target за 90 секунд."
}
function Restore-Original {
    Set-Step "Восстановление $($names[$original])"
    $script:cancel=$false
    Start-Sleep -Seconds 3
    Set-Profile $original
    Remove-Item -LiteralPath $pending
    $script:changed=$false
    Write-EventLine "Восстановлен $($names[$original])"
    Write-Host "Восстановлен режим $($names[$original])." -ForegroundColor Green
}
function Invoke-Metrics($op,$lines){
    $out=@($lines | & $engine //nologo "$PSScriptRoot\metrics.js" $op)
    Write-EventLine "metrics.js $op exit=$LASTEXITCODE"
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
    if(!(Test-Path $smi)){Write-EventLine 'nvidia-smi недоступен' 'WARN';return}
    try {
        $sensor=[Diagnostics.Process]::new()
        $sensor.StartInfo.FileName=$smi
        $sensor.StartInfo.Arguments='-i 0 --query-gpu=power.draw,temperature.gpu --format=csv,noheader,nounits --loop-ms=1000'
        $sensor.StartInfo.UseShellExecute=$false
        $sensor.StartInfo.RedirectStandardOutput=$true
        $sensor.StartInfo.CreateNoWindow=$true
        $null=$sensor.Start()
        return $sensor
    } catch {Write-Fault $_ 'WARN';return}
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
        Write-EventLine "GPU отсчётов мощности=$($watts.Count) температуры=$($temps.Count)"
    } catch {Write-Fault $_ 'WARN'} finally {$sensor.Dispose()}
}
function Get-TraceReason([string]$message){
    $message=$message.Replace([string][char]0,'')
    if($message -match 'trace session named .*already running'){return 'ETW 183 — имя сеанса занято'}
    if($message -match 'access denied'){return 'ETW 5 — Windows отказала в доступе'}
    if($message -match 'failed to start trace session:\s*error code (\d{1,10})'){
        $number=$Matches[1]
        switch($number){
            '1450' {return 'ETW 1450 — недостаточно системных ресурсов для сеанса'}
            '87' {return 'ETW 87 — неверный параметр'}
            '5' {return 'ETW 5 — Windows отказала в доступе'}
            default {return "ETW Win32=$number"}
        }
    }
    if($message -match 'file not found'){return 'ETW 2 — файл не найден'}
    if($message -match 'path not found'){return 'ETW 3 — путь не найден'}
    if($message -match 'invalid --session_name'){return 'ETW — недопустимое имя сеанса'}
    if($message -match 'invalid --etl_file'){return 'ETW — повреждён файл трассировки'}
    if($message -match 'unrecognized option'){return 'PresentMon не распознал параметр'}
    return 'Дополнительный код Windows не получен'
}
function Invoke-Trace([int]$processId,[string]$file,[string]$variant){
    $session='StrixBench'+[guid]::NewGuid().ToString('N')
    $seconds=if($file){30}else{2}
    $opts="--process_id $processId --timed $seconds --terminate_after_timed --no_console_stats --session_name $session"
    if($variant -eq 'minimal'){$opts+=' --no_track_display --no_track_gpu --no_track_input'}
    if($file){$opts+=' --v1_metrics --output_file "'+$file+'"'}else{$opts+=' --no_csv'}
    $proc=[Diagnostics.Process]::new()
    $proc.StartInfo.FileName=$pm
    $proc.StartInfo.Arguments=$opts
    $proc.StartInfo.UseShellExecute=$false
    $proc.StartInfo.RedirectStandardError=$true
    $sensor=$null
    $started=$false
    try {
        $started=$proc.Start()
        $errorsTask=$proc.StandardError.ReadToEndAsync()
        $clock=[Diagnostics.Stopwatch]::StartNew()
        if($file -and !$proc.WaitForExit(200)){$sensor=Start-Sampling}
        while(!$proc.WaitForExit(500)){
            Check-AC
            if($clock.Elapsed.TotalSeconds -gt ($seconds+15)){throw 'Тайм-аут PresentMon.'}
        }
        $code=$proc.ExitCode
        $reason=if($code -eq 0){'OK'}else{Get-TraceReason $errorsTask.GetAwaiter().GetResult()}
        Write-EventLine "PresentMon $variant exit=$code | $reason"
        return [pscustomobject]@{Code=$code; Reason=$reason}
    } finally {
        if($sensor){Stop-Sampling $sensor}
        if($started -and !$proc.HasExited){$proc.Kill()}
        $proc.Dispose()
    }
}
function Test-Capture {
    Write-Host 'Проверка запуска PresentMon до выбора игры...'
    foreach($variant in 'full','minimal'){
        Check-AC
        $check=Invoke-Trace $PID '' $variant
        if($check.Code -eq 0){return $variant}
        if($check.Code -ne 6){break}
    }
    throw "Сеанс захвата не запущен. PresentMon exit=$($check.Code). $($check.Reason). Профили не менялись."
}
function Select-Game {
    while($true){
        Get-Process | Where-Object {$_.MainWindowTitle -or $_.ProcessName -in 'bfv','bf2042'} | Sort-Object ProcessName | Format-Table -Property @('Id','ProcessName') -AutoSize | Out-Host
        $entry=Read-Host 'PID игры или точное имя процесса без .exe. Enter обновляет список, Q отменяет'
        if($entry -eq 'q'){return}
        if(!$entry){continue}
        $value=0
        if([int]::TryParse($entry,[ref]$value)){
            $choices=@(Get-Process -Id $value -ErrorAction SilentlyContinue)
        }else{
            $nameOnly=$entry.Trim() -replace '\.exe$',''
            $choices=@(Get-Process | Where-Object {$_.ProcessName -eq $nameOnly})
        }
        if($choices.Count -eq 1 -and $choices[0].Id -gt 4 -and $choices[0].Id -ne $PID){
            Write-Host "Выбран процесс $($choices[0].ProcessName) ($($choices[0].Id))"
            return $choices[0]
        }
        Write-Host 'Не удалось однозначно определить игру. Укажи её PID.' -ForegroundColor Yellow
    }
}
function Measure-Game($file){
    if($gameProc.HasExited){throw 'Игра закрыта.'}
    $capture=Invoke-Trace $gameProc.Id $file $script:traceMode
    if($capture.Code -eq 6 -and $script:traceMode -eq 'full'){
        $script:traceMode='minimal'
        $file=$file+'.retry.csv'
        $capture=Invoke-Trace $gameProc.Id $file $script:traceMode
    }
    if($capture.Code -ne 0){throw "PresentMon exit=$($capture.Code). $($capture.Reason)"}
    if(!(Test-Path -LiteralPath $file)){throw 'Захват запущен, но CSV не создан. Проверь процесс игры и наличие кадров.'}
    $lines=@(Import-Csv -LiteralPath $file | ForEach-Object {
        if($_.MsBetweenPresents -and $_.SwapChainAddress){$_.SwapChainAddress+' '+$_.MsBetweenPresents}
    })
    Write-EventLine "Строк PresentMon=$($lines.Count)"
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
    $folder=Join-Path $homeDir 'Reports'
    $null=[IO.Directory]::CreateDirectory($folder)
    $diag=Join-Path $folder ("StrixBench_{0}_{1}.txt" -f (Get-Date -Format 'yyyyMMdd_HHmmss_fff'),$PID)
    Write-EventLine "StrixBench 0.2.4 | $(Get-Date -Format 'yyyy-MM-dd') | Windows $([Environment]::OSVersion.Version) | PS $($PSVersionTable.PSVersion) | x64=$([Environment]::Is64BitProcess)"
    Set-Step 'Загрузка модулей Windows'
    Add-Type -AssemblyName @('System.Windows.Forms','UIAutomationClient','UIAutomationTypes')
    Set-Step 'Проверка второго экземпляра'
    $lock=[IO.File]::Open((Join-Path $homeDir 'bench.lock'),'OpenOrCreate','ReadWrite','None')
    Write-Host 'STRIX BENCH   /   0.2.4     •     Windows x64' -ForegroundColor Cyan
    Set-Step 'Оборудование'
    $model=(Get-CimInstance Win32_ComputerSystem).Model
    $cpu=(Get-CimInstance Win32_Processor | Select-Object -First 1).Name
    Write-Host "$model / $cpu"
    Write-EventLine "Модель=$model | CPU=$cpu"
    Get-CimInstance Win32_VideoController | ForEach-Object {
        Write-Host $_.Name
        Write-EventLine "GPU=$($_.Name) | driver=$($_.DriverVersion)"
    }
    Set-Step 'Питание'
    Write-EventLine "AC=$([Windows.Forms.SystemInformation]::PowerStatus.PowerLineStatus)"
    Check-AC
    Set-Step 'Поиск G-Helper'
    $apps=@(Get-Process -Name GHelper -ErrorAction SilentlyContinue)
    Write-EventLine "Экземпляров G-Helper=$($apps.Count)"
    if($apps.Count -ne 1){throw 'Запусти один экземпляр GHelper.exe и открой его главное окно.'}
    $gh=$apps[0]
    try {
        $principal=[Security.Principal.WindowsPrincipal]::new([Security.Principal.WindowsIdentity]::GetCurrent())
        Write-EventLine "StrixBench с повышенными правами=$($principal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator))"
    } catch {Write-EventLine 'Уровень прав не определён' 'WARN'}
    try {
        $version=$gh.MainModule.FileVersionInfo.FileVersion
        if(!$version){$version='не определена'}
        Write-EventLine "G-Helper $version"
    } catch {Write-Fault $_ 'WARN'}
    $cfg=Join-Path $env:APPDATA 'GHelper\config.json'
    if($gh.Path){
        $localCfg=Join-Path (Split-Path $gh.Path) 'config.json'
        if(Test-Path -LiteralPath $localCfg){$cfg=$localCfg}
    }
    Write-EventLine "Конфигурация доступна=$(Test-Path -LiteralPath $cfg)"
    if(Test-Path $pending){
        $saved=(Get-Content $pending -Raw).Trim()
        if($saved -notmatch '^[012]$'){throw 'Неверный файл восстановления.'}
        $original=[int]$saved
        if((Read-Host "Предыдущий тест прерван. Вернуть $($names[$original])? 1 = вернуть, 2 = оставить текущий") -eq '1'){Restore-Original}
        else {if((Read-Host 'Чтобы удалить отметку восстановления, введи 2 ещё раз') -ne '2'){return}; Remove-Item $pending}
        $cancel=$true
    }
    Set-Step 'Выбор теста'
    $status='Отменено'
    Write-Host '1   Тест процессора     ~ 3 мин'
    Write-Host '2   Тест в игре         ~ 5 мин'
    Write-Host '3   Проверка переключения без нагрузки'
    $choice=Read-Host 'Выбери 1, 2 или 3'
    if($choice -eq '3'){
        $kind='probe'
        Set-Step 'Быстрая проверка переключения'
        Write-Host 'Открой окно G-Helper и оставь его видимым. Будет временно выбран Silent или Balanced, затем исходный режим.'
        if((Read-Host '1 = начать проверку') -ne '1'){return}
        Start-Sleep -Seconds 3
        Check-AC
        $original=Read-Mode
        $targetMode=if($original -eq 2){0}else{2}
        Write-EventLine "Проверка $($names[$original]) > $($names[$targetMode]) > $($names[$original])"
        Set-Content -LiteralPath $pending -Value $original -Encoding ASCII
        $changed=$true
        $status='Прервано'
        $script:manualUsed=$false
        $ok=Set-Profile $targetMode -Probe
        Restore-Original
        if($ok -and !$script:manualUsed){
            $status='Оба переключения подтверждены автоматически'
        }else{
            $status='Автоматическое переключение не подтверждено'
        }
        Write-Host $status
        return
    }
    if($choice -notin '1','2'){return}
    $kind='cpu'
    if($choice -eq '2'){
        $kind='game'
        Set-Step 'Подготовка PresentMon 2.6.1'
        $pm=Get-PresentMon
        Set-Step 'Проверка сеанса ETW'
        $script:traceMode=Test-Capture
        Set-Step 'Выбор процесса игры'
        $gameProc=Select-Game
        if(!$gameProc){return}
        Write-Host 'После старта за 15 секунд вернись в игру. Оставь одинаковую сцену без меню, загрузок и лимита FPS.'
    }else{
        Set-Step 'Подготовка теста CPU'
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
    $status='Прервано'
    Set-Step "Проверка metrics.js ($kind)"
    $null=Invoke-Metrics cpu @('0 10 10','1 12 12','2 5 5','2 5 5','1 12 12','0 10 10')
    Write-Host 'Следи за подсказками. Если кнопка недоступна, программа попросит выбрать профиль вручную.'
    Start-Sleep -Seconds 3
    Set-Step 'Чтение исходного режима'
    $original=Read-Mode
    Write-EventLine "Исходный профиль $($names[$original])"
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
            Set-Step "$kind $index/6 $($names[$m]) — переключение"
            Set-Profile $m
            for($i=0;$i -lt 8;$i++){Check-AC; Start-Sleep -Seconds 1}
            if((Read-Mode) -ne $m){throw 'Режим изменился.'}
            Set-Step "$kind $index/6 $($names[$m]) — замер"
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
            Write-EventLine $line
            Write-Host $line
            Add-Content $report $line -Encoding UTF8
        }
    } catch {
        Write-Fault $_
        throw
    }
    Restore-Original
    Set-Step 'Сравнение результатов'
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
    foreach($item in $summary){if($item){Write-EventLine $item}}
    $summary | Add-Content $report -Encoding UTF8
    $summary | ForEach-Object {Write-Host $_ -ForegroundColor Cyan}
    if($best -ge 0 -and $best -ne $original -and (Read-Host '1 = применить рекомендацию, Enter = сохранить исходный режим') -eq '1'){
        Set-Content $pending $original -Encoding ASCII
        $changed=$true
        Set-Step "Применение $($names[$best])"
        Set-Profile $best
        Remove-Item $pending
        $changed=$false
        Write-Host "Выбран $($names[$best])"
    }
    $status='Завершено'
} catch {
    if(!$seenFailure){Write-Fault $_}
    $status='Ошибка'
    if($_.Exception.Message -in 'Остановлено по Esc.','Загрузка отменена.'){$status='Отменено'}
    Write-Host $_.Exception.Message -ForegroundColor Red
}
finally {
    if($changed){
        try {Restore-Original} catch {Write-Fault $_; $status='Ошибка восстановления'; Write-Host "Верни вручную $($names[$original]) в G-Helper или запусти тест заново для восстановления." -ForegroundColor Yellow}
    }
    if($lock){$lock.Dispose()}
    $stage='Итог'
    Write-EventLine $status
    if($diag -and [IO.File]::Exists($diag)){
        Write-Host "Файл для отправки в чат — $diag" -ForegroundColor Cyan
        if($status -like 'Ошибка*'){
            try {Start-Process "$env:SystemRoot\explorer.exe" -ArgumentList ('/select,"'+$diag+'"')} catch {}
        }
    }else{Write-Host 'Журнал не создан.' -ForegroundColor Yellow}
    if($status -like 'Ошибка*'){exit 2}
}

