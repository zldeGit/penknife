# 在 Windows 电脑上编译并安装到当前用户名下，不需要管理员权限。
#   install.ps1            编译、退出旧版、替换、重新打开
#   install.ps1 -Remote    从 ssh 里安装时用：退出和打开都放到已登录用户的桌面上做
param([switch]$Remote)
[Console]::OutputEncoding = [Text.Encoding]::UTF8
$ErrorActionPreference = 'Stop'
$root = Split-Path $PSScriptRoot
& "$PSScriptRoot\compile.ps1"
if ($LASTEXITCODE) { exit $LASTEXITCODE }

$dir = "$env:LOCALAPPDATA\Programs\Toolbox"
$exe = "$dir\Toolbox.exe"
function Start-App([string]$arguments) {
    if ($Remote) { & "$PSScriptRoot\insession.ps1" -Exe $exe -ArgLine $arguments -Task ToolboxInstall }
    elseif ($arguments) { Start-Process $exe $arguments } else { Start-Process $exe }
}
# 只认安装目录里的这一份，不按名字找。
function Get-Running { Get-Process Toolbox -ErrorAction SilentlyContinue | Where-Object { $_.Path -eq $exe } }

# 旧版以管理员身份运行时，普通权限的脚本看不到它的路径，也没法让它退出。
if (Get-Process Toolbox -ErrorAction SilentlyContinue | Where-Object { !$_.Path }) { throw '有一个以管理员身份运行的工具箱，请先在托盘菜单里退出它，再重新安装。' }
if (Get-Running) {
    Start-App '--quit'
    for ($i = 0; $i -lt 50 -and (Get-Running); $i++) { Start-Sleep -Milliseconds 200 }
    if (Get-Running) { throw '旧版没有退出，请在托盘菜单里手动退出后再装。' }
}
New-Item -ItemType Directory -Force $dir | Out-Null
Copy-Item "$root\build\Toolbox.exe" $exe -Force
if ((Get-FileHash $exe).Hash -ne (Get-FileHash "$root\build\Toolbox.exe").Hash) { throw '安装的文件和编译出来的不一致。' }

$link = (New-Object -ComObject WScript.Shell).CreateShortcut("$env:APPDATA\Microsoft\Windows\Start Menu\Programs\工具箱.lnk")
$link.TargetPath = $exe; $link.WorkingDirectory = $dir; $link.Description = '工具箱'; $link.Save()

Start-App ''
Start-Sleep 2
$p = Get-Running
if (!$p) { throw '已安装，但没有启动起来。日志在 %LOCALAPPDATA%\Toolbox\toolbox.log。' }
"已安装并启动：$exe（进程 $($p.Id)）"
