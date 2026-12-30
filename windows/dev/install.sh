#!/bin/bash
# 在 Mac 上执行：把代码传到 Windows 电脑，编译、安装并重新打开。换电脑：PCHOST=laptop dev/install.sh
set -euo pipefail
cd "$(dirname "$0")/.."
host=${PCHOST:-pc}
base=$(ssh -o BatchMode=yes "$host" 'echo %USERPROFILE%' | tr -d '\r\n' | sed 's/ *$//')
dir="$base\\toolbox-win\\app"
ssh -o BatchMode=yes "$host" "(if exist \"$dir\\src\" rmdir /s /q \"$dir\\src\") & (if not exist \"$dir\" mkdir \"$dir\") & exit 0"
COPYFILE_DISABLE=1 tar -cf - src res dev | ssh -o BatchMode=yes "$host" "tar -xf - -C \"${dir//\\//}\""
ssh -o BatchMode=yes "$host" "powershell -NoProfile -ExecutionPolicy Bypass -File \"$dir\\dev\\install.ps1\" -Remote"
