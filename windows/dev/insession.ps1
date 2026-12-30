# 从 ssh 里把一个程序放到已登录用户的桌面上运行（普通权限）。用一次性的计划任务实现，跑完就删。
param([string]$Exe, [string]$ArgLine = '', [string]$Wait = '', [int]$Seconds = 30, [string]$Task = 'ToolboxDevRun')
[Console]::OutputEncoding = [Text.Encoding]::UTF8
$ErrorActionPreference = 'Stop'
if ($Wait -and (Test-Path $Wait)) { Remove-Item $Wait }
$param = @{ Execute = $Exe; WorkingDirectory = (Split-Path $Exe) }
if ($ArgLine) { $param.Argument = $ArgLine }
$principal = New-ScheduledTaskPrincipal -UserId (whoami) -LogonType Interactive -RunLevel Limited
$settings = New-ScheduledTaskSettingsSet -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries -Priority 4 -ExecutionTimeLimit ([TimeSpan]::Zero)
Register-ScheduledTask -TaskName $Task -Action (New-ScheduledTaskAction @param) -Principal $principal -Settings $settings -Force | Out-Null
# 上面的 -Priority 4 是正常优先级。计划任务默认是 7，程序会一直以"低于正常"的优先级运行。
try {
    Start-ScheduledTask -TaskName $Task
    if ($Wait) {
        $watch = [Diagnostics.Stopwatch]::StartNew()
        while ($watch.Elapsed.TotalSeconds -lt $Seconds) {
            Start-Sleep -Milliseconds 200
            if ((Test-Path $Wait) -and (Select-String -Path $Wait -Pattern '^DONE' -Quiet)) { break }
            # 程序已经退出（例如一启动就出错）就不用再等。
            if ($watch.Elapsed.TotalSeconds -gt 3 -and (Get-ScheduledTask -TaskName $Task).State -ne 'Running') { break }
        }
        if (Test-Path $Wait) { Get-Content $Wait -Encoding UTF8 } else { '没有等到结果文件' }
    } else { Start-Sleep 1 }
} finally { Unregister-ScheduledTask -TaskName $Task -Confirm:$false }
