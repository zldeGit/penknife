#!/bin/bash
# 在 Windows 电脑上编译并运行测试。
#   dev/check.sh 名字 工具 [测试类过滤]
# 例：dev/check.sh clip Clipboard            每个"名字"在远端有自己的目录，可以几份同时跑
#     dev/check.sh all "" ""                 全部工具
# 测试画出来的图片会取回到 build/out-名字。环境变量 PCHOST 换电脑，SESSION=1 表示放到已登录的桌面上跑。
# 桌面上跑的几份如果都会用剪贴板（类名带 Clipboard 的），不能同时跑，系统剪贴板只有一个。
set -euo pipefail
cd "$(dirname "$0")/.."
name=$1; tools=${2:-}; filter=${3:-}
host=${PCHOST:-pc}
remote() { ssh -o BatchMode=yes "$host" "$1"; }
base=$(remote 'echo %USERPROFILE%' | tr -d '\r\n' | sed 's/ *$//')
dir="$base\\toolbox-win\\$name"; unix=${dir//\\//}
remote "(for %d in (src tests build\\out) do @if exist \"$dir\\%d\" rmdir /s /q \"$dir\\%d\") & (if not exist \"$dir\" mkdir \"$dir\") & exit 0"
COPYFILE_DISABLE=1 tar -cf - src tests res dev | remote "tar -xf - -C \"$unix\""
powershell="powershell -NoProfile -ExecutionPolicy Bypass -File"
arg=""; [ -n "$tools" ] && arg="-Tools $tools"
[ -n "${SESSION:-}" ] && arg="$arg -Quiet"
remote "$powershell \"$dir\\dev\\compile.ps1\" -Tests $arg"
if [ -n "${SESSION:-}" ]; then
  remote "$powershell \"$dir\\dev\\insession.ps1\" -Exe \"$dir\\build\\tests.exe\" -ArgLine \"result.txt $filter\" -Wait \"$dir\\build\\result.txt\" -Seconds 240 -Task Toolbox_$name" || true
else
  remote "\"$dir\\build\\tests.exe\" - $filter" || status=$?
fi
mkdir -p "build/out-$name"
remote "if exist \"$dir\\build\\out\" (tar -cf - -C \"$unix/build/out\" .)" | tar -xf - -C "build/out-$name" 2>/dev/null || true
exit ${status:-0}
