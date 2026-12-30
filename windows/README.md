# Penknife（Windows 版）

和上一级目录里的 Mac 版功能对应。C# 写成，只用 Windows 11 自带的 .NET Framework 4.8.1，不装运行库，不带第三方组件，装好后只有一个 `Penknife.exe`。

## 编译和安装

在 Windows 上（PowerShell）：

```powershell
powershell -ExecutionPolicy Bypass -File dev\install.ps1
```

它会编译、退出旧版、装到 `%LOCALAPPDATA%\Programs\Penknife`，再重新打开。不需要管理员权限。

编译器用 Visual Studio 生成工具或 .NET SDK 里自带的那一份，有其中一个就行，不会下载东西。

在 Mac 上，通过 ssh 装到 Windows 电脑：

```bash
dev/install.sh             # 装到 ssh 名为 pc 的电脑
PCHOST=laptop dev/install.sh   # 换一台，laptop 是 ssh 配置里的名字
```

## 测试

```bash
dev/check.sh all "" ""                  # 传过去、编译、跑全部测试
dev/check.sh clip Clipboard             # 只测一个工具
SESSION=1 dev/check.sh all "" ""        # 放到已登录的桌面上跑（热键、剪贴板、密钥这几项只有这样才能测）
```

测试画出来的界面图片在 `build/out-名字/`。

## 目录

| 位置 | 内容 |
|---|---|
| `src/App` | 外壳：启动、托盘图标、主窗口 |
| `src/Core` | 公共部分：快捷键、悬浮窗、界面部件、AI 接口、剪贴板读写、系统接口声明 |
| `src/Tools` | 每个工具一个目录 |
| `res` | 界面样式、应用图标、程序清单 |
| `dev` | 编译、测试、安装脚本 |
| `tests` | 测试 |

加一个新工具：在 `src/Tools` 下写一个实现 `ITool` 的类，再到 `src/App/ToolboxApp.cs` 的清单里加一行。

## 数据放在哪

早期叫“工具箱”（Toolbox），数据的位置沿用旧名字，升级后设置不丢。

| 内容 | 位置 |
|---|---|
| 设置、剪贴板历史 | `%APPDATA%\Toolbox` |
| AI 密钥 | 系统的凭据管理器，名字是 `Toolbox/ai-api-key` |
| 截图 | 图片\截图 |
| 日志 | `%LOCALAPPDATA%\Toolbox\toolbox.log`，不记按键、剪贴板内容和密钥 |
