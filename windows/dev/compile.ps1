# 编译。只用系统自带的 .NET Framework 4.8.1 和 Visual Studio 生成工具（或 .NET SDK）里的编译器，不下载任何东西。
#   compile.ps1                          编译正式程序 build\Penknife.exe
#   compile.ps1 -Tests                   编译测试程序 build\tests.exe（全部工具）
#   compile.ps1 -Tests -Tools Clipboard  只带上指定的工具
#   compile.ps1 -Tests -Quiet            测试程序不带命令行窗口，放到用户桌面上跑时用
param([switch]$Tests, [string[]]$Tools, [switch]$Quiet)
[Console]::OutputEncoding = [Text.Encoding]::UTF8
$ErrorActionPreference = 'Stop'
$root = Split-Path $PSScriptRoot
$out = Join-Path $root 'build'
New-Item -ItemType Directory -Force $out | Out-Null
$fx = "$env:windir\Microsoft.NET\Framework64\v4.0.30319"
$winmd = "$env:windir\System32\WinMetadata"

# 界面自动化接口的声明从系统文件里现场生成，编译时直接并进程序，不会多出一个文件。
$interop = Join-Path $out 'Interop.UIAutomationClient.dll'
if (!(Test-Path $interop)) {
    Add-Type -TypeDefinition @'
using System;using System.Reflection;using System.Reflection.Emit;using System.Runtime.InteropServices;using System.Runtime.InteropServices.ComTypes;
public class TlbSink : ITypeLibImporterNotifySink {
  [DllImport("oleaut32", CharSet = CharSet.Unicode, PreserveSig = false)] static extern void LoadTypeLibEx(string f, int k, out ITypeLib t);
  public void ReportEvent(ImporterEventKind k, int c, string m) { }
  public Assembly ResolveRef(object t) { return null; }
  public static void Convert(string source, string dir, string name) {
    ITypeLib lib; LoadTypeLibEx(source, 2, out lib);
    var old = Environment.CurrentDirectory; Environment.CurrentDirectory = dir;
    try { new TypeLibConverter().ConvertTypeLibToAssembly(lib, name, TypeLibImporterFlags.SafeArrayAsSystemArray, new TlbSink(), null, null, "UIAutomationClient", null).Save(name); }
    finally { Environment.CurrentDirectory = old; }
  }
}
'@
    [TlbSink]::Convert("$env:windir\System32\UIAutomationCore.dll", $out, 'Interop.UIAutomationClient.dll')
}

$refs = @('mscorlib', 'System', 'System.Core', 'System.Xaml', 'System.Xml', 'System.Net.Http', 'WPF\WindowsBase', 'WPF\PresentationCore', 'WPF\PresentationFramework',
    'System.Runtime', 'System.Runtime.WindowsRuntime', 'System.Runtime.InteropServices.WindowsRuntime') | ForEach-Object { "/r:$fx\$_.dll" }
$refs += 'Foundation', 'Media', 'Globalization', 'Graphics', 'Storage' | ForEach-Object { "/r:$winmd\Windows.$_.winmd" }

$files = @(Get-ChildItem "$root\src\Core" -Recurse -Filter *.cs)
if ($Tools) { $Tools = $Tools -split ','; foreach ($t in $Tools) { $files += Get-ChildItem "$root\src\Tools\$t" -Recurse -Filter *.cs } }
else { $files += Get-ChildItem "$root\src\Tools", "$root\src\App" -Recurse -Filter *.cs }
$name = 'Penknife.exe'; $target = 'winexe'
if ($Tests) {
    $name = 'tests.exe'; $target = if ($Quiet) { 'winexe' } else { 'exe' }
    # 测试文件按工具命名（ClipboardTests.cs 等）；只编一部分工具时，只带上对应的测试。
    $files = @($files | Where-Object { $_.Name -ne 'Program.cs' }) + @(Get-ChildItem "$root\tests" -Filter *.cs | Where-Object {
        $f = $_.Name; !$Tools -or $f -eq 'Harness.cs' -or $f -like 'Core*' -or ($Tools | Where-Object { $f -like "$_*" }) })
}
$options = @('/nologo', '/nostdlib+', "/target:$target", '/platform:x64', '/optimize+', '/unsafe+', '/debug:embedded', '/deterministic+', '/utf8output', '/codepage:65001',
    '/langversion:latest', '/nullable:disable', '/nowarn:1701,1702', "/win32manifest:$root\res\app.manifest", "/resource:$root\res\Theme.xaml,Theme.xaml", "/link:$interop", "/out:$out\$name",
    # 出错记录里会带源文件的位置，换成相对的，免得把这台电脑的用户名带进程序里。
    "/pathmap:$root=Penknife")
if (Test-Path "$root\res\Penknife.ico") { $options += "/win32icon:$root\res\Penknife.ico", "/resource:$root\res\Penknife.ico,Penknife.ico" }
$rsp = Join-Path $out "$name.rsp"
@($options + $refs | ForEach-Object { if ($_ -match '^(/(?:r|resource|link|out|win32manifest|win32icon|pathmap):)(.*)$') { $v = $Matches[2] -split ',', 2; $Matches[1] + '"' + $v[0] + '"' + $(if ($v[1]) { ',' + $v[1] }) } else { $_ } }) + @($files | ForEach-Object { '"' + $_.FullName + '"' }) | Set-Content $rsp -Encoding UTF8

$csc = Get-ChildItem 'C:\Program Files*\Microsoft Visual Studio\*\*\MSBuild\Current\Bin\Roslyn\csc.exe' -ErrorAction SilentlyContinue | Select-Object -Last 1
if ($csc) { & $csc.FullName /noconfig "@$rsp" }
else {
    $dll = Get-ChildItem 'C:\Program Files\dotnet\sdk\*\Roslyn\bincore\csc.dll' -ErrorAction SilentlyContinue | Select-Object -Last 1
    if (!$dll) { throw '没有找到 C# 编译器。请安装 Visual Studio 生成工具，或 .NET SDK。' }
    & dotnet exec $dll.FullName /noconfig "@$rsp"
}
if ($LASTEXITCODE -ne 0) { exit $LASTEXITCODE }
"编译完成：$out\$name  $([math]::Round((Get-Item "$out\$name").Length / 1KB)) KB"
