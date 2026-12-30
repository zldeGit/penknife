# 在 Windows 电脑上编译并安装到当前用户名下，不需要管理员权限。
#   install.ps1            编译、退出旧版、替换、重新打开
#   install.ps1 -Remote    从 ssh 里安装时用：退出和打开都放到已登录用户的桌面上做
param([switch]$Remote)
[Console]::OutputEncoding = [Text.Encoding]::UTF8
$ErrorActionPreference = 'Stop'
$root = Split-Path $PSScriptRoot
& "$PSScriptRoot\compile.ps1"
if ($LASTEXITCODE) { exit $LASTEXITCODE }

$dir = "$env:LOCALAPPDATA\Programs\Penknife"
$exe = "$dir\Penknife.exe"
# 早期叫“工具箱”，装在这里。装新版时让它退出，装好后删掉旧程序和旧的开始菜单图标，设置不动。
$oldDir = "$env:LOCALAPPDATA\Programs\Toolbox"
$oldExe = "$oldDir\Toolbox.exe"
$menu = "$env:APPDATA\Microsoft\Windows\Start Menu\Programs"
function Start-App([string]$arguments, [string]$path = $script:exe) {
    if ($Remote) { & "$PSScriptRoot\insession.ps1" -Exe $path -ArgLine $arguments -Task ToolboxInstall }
    elseif ($arguments) { Start-Process $path $arguments } else { Start-Process $path }
}
# 只认安装目录里的这一份，不按名字找。
function Get-Running { Get-Process Penknife, Toolbox -ErrorAction SilentlyContinue | Where-Object { $_.Path -eq $exe -or $_.Path -eq $oldExe } }

# 旧版以管理员身份运行时，普通权限的脚本看不到它的路径，也没法让它退出。
if (Get-Process Penknife, Toolbox -ErrorAction SilentlyContinue | Where-Object { !$_.Path }) { throw '有一个以管理员身份运行的 Penknife，请先在托盘菜单里退出它，再重新安装。' }
if (Get-Running) {
    Start-App '--quit' (Get-Running | Select-Object -First 1).Path
    for ($i = 0; $i -lt 50 -and (Get-Running); $i++) { Start-Sleep -Milliseconds 200 }
    if (Get-Running) { throw '旧版没有退出，请在托盘菜单里手动退出后再装。' }
}
New-Item -ItemType Directory -Force $dir | Out-Null
Copy-Item "$root\build\Penknife.exe" $exe -Force
if ((Get-FileHash $exe).Hash -ne (Get-FileHash "$root\build\Penknife.exe").Hash) { throw '安装的文件和编译出来的不一致。' }

$link = (New-Object -ComObject WScript.Shell).CreateShortcut("$menu\Penknife.lnk")
$link.TargetPath = $exe; $link.WorkingDirectory = $dir; $link.Description = 'Penknife'; $link.Save()

if (Test-Path $oldExe) {
    Remove-Item $oldExe, "$menu\工具箱.lnk" -ErrorAction SilentlyContinue
    if (!(Get-ChildItem $oldDir -Force)) { Remove-Item $oldDir }
}

Start-App ''
Start-Sleep 2
$p = Get-Running
if (!$p) { throw '已安装，但没有启动起来。日志在 %LOCALAPPDATA%\Toolbox\toolbox.log。' }
"已安装并启动：$exe（进程 $($p.Id)）"
