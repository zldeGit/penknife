<img src="docs/images/icon.png" width="128" alt="Penknife">

# Penknife

简体中文 | [English](README.en.md)

一个轻量的 macOS 菜单栏工具合集，按快捷键时才出现。用 Swift 6 写成，不带任何第三方库。

**[下载最新版](https://github.com/zldeGit/penknife/releases/latest)** · 需要 macOS 26 或更新的版本、苹果芯片的 Mac

## 最值得一试的三件事

### 截图后直接画、打码、贴在屏幕上

<img src="docs/images/capture.zh.png" width="620" alt="截图后画箭头、方框和打码，下面是一排操作按钮">

按下快捷键画面就定格，展开的菜单和悬浮提示也能截到。截完的图留在原位，旁边出现一排按钮：画箭头、画方框、打码、提取文字、贴在屏幕上对照着看。最常用的“复制”离鼠标最近，每个按钮都有单键。

按回车，图会直接贴进你最近用过的 AI 软件（Claude、ChatGPT、Codex、Orca，或终端里的 Claude Code、Codex），你接着打字就行，不会自动发送。

### 复制之后，直接转换

<img src="docs/images/clipboard.zh.png" width="560" alt="剪贴板历史列表，时间戳和 JSON 旁边有转换按钮">

剪贴板历史会认出时间戳、JSON、Base64、网址编码和 JWT，旁边直接给出转换按钮，不用再打开网页工具。前九条按 ⌘1 到 ⌘9 直接粘贴。

### 选中文字，直接问 AI

<img src="docs/images/ai.zh.png" width="760" alt="选中英文后，旁边的小窗口显示译文">

在任何软件里选中文字，按快捷键翻译、润色、解释或总结，回答边生成边显示，按 ⌘回车替换原文。没选中时处理刚复制的文字或图片。翻译可以朗读，单个英文单词会显示音标。用你自己的 AI 接口，指令也可以自己增删。

图中内容都是演示数据。

## 全部功能

| | 工具 | 能做什么 |
|---|---|---|
| <img src="docs/images/tool-screenshot.png" width="32" alt=""> | **截图** | 按下快捷键就定格画面，自动框选窗口和窗口里的区域。可以画箭头、画方框、打码、取色、提取文字、贴在屏幕上，按回车贴进 AI 软件的输入框，或发给自己的 AI 接口提问 |
| <img src="docs/images/tool-clipboard.png" width="32" alt=""> | **剪贴板历史** | 记住复制过的文字和图片，可以搜索、置顶，按 ⌘1 到 ⌘9 直接粘贴。识别到时间戳、JSON、Base64、网址编码、JWT 时，旁边会出现转换按钮 |
| <img src="docs/images/tool-windows.png" width="32" alt=""> | **窗口管理** | 左右上下半屏、最大化、居中、缩小居中、移到下一块显示器 |
| <img src="docs/images/tool-apps.png" width="32" alt=""> | **快捷键打开应用** | 给任意应用设快捷键：没开就启动，开着就切到最前面，再按一次隐藏 |
| <img src="docs/images/tool-ai.png" width="32" alt=""> | **AI 助手** | 在任何软件里选中文字，按快捷键翻译、润色、解释、总结。指令可以自己增删 |
| <img src="docs/images/tool-input.png" width="32" alt=""> | **键盘与鼠标** | 触控板防误触、鼠标滚轮反向（触控板不变）、点击反馈、显示按键、按应用改修饰键（例如只在远程桌面里互换 Option 和 Command） |
| <img src="docs/images/tool-sleep.png" width="32" alt=""> | **防止休眠** | 接电时保持唤醒，合盖、开盖可以分开设，可以定时结束 |

快捷键除了键盘组合，还支持鼠标中键、侧键和妙控板三指轻点，也能区分左右两侧的修饰键。

## 安装

1. 从[发布页](https://github.com/zldeGit/penknife/releases/latest)下载 `Penknife-版本号.zip`，解压后把 `Penknife.app` 拖进“应用程序”。
2. 第一次打开会被系统拦住，提示无法验证开发者。这是因为项目没有购买苹果开发者账号，没经过苹果的公证。先点“完成”。
3. 打开“系统设置 › 隐私与安全性”，往下找到 Penknife，点“仍要打开”，再输入电脑密码。只需要做一次。

第一次打开时会出现引导页，推荐三个快捷键，并说明需要哪些授权。在你点“开始使用”之前，不会记录剪贴板。

更新时下载新版，替换掉“应用程序”里的旧版就行，设置都会保留。

### 自己编译

需要：

- macOS 26 或更新的版本
- Xcode 27（目前只在这个版本上编译过）
- [XcodeGen](https://github.com/yonaskolb/XcodeGen)

```bash
brew install xcodegen
git clone https://github.com/zldeGit/penknife.git
cd penknife
make install
open /Applications/Penknife.app
```

`make install` 会把编译好的应用放到 `/Applications/Penknife.app`，已经有同名应用时会替换它。

默认用临时签名，不需要苹果开发者账号。缺点是每次重新编译后，系统授权要重新给一遍。经常改代码的话，按 [Config/Signing.xcconfig](Config/Signing.xcconfig) 里的说明换成自己的证书。

## 界面语言

有简体中文和英文，跟随系统语言。系统是其他语言时显示英文。想单独给它指定语言，在“系统设置 › 通用 › 语言与地区 › 应用程序”里添加。

## 需要的授权

只在用到对应功能时才需要：

| 授权 | 用在哪里 |
|---|---|
| 屏幕录制 | 截图 |
| 辅助功能 | 窗口管理、取选中的文字、自动粘贴（包括把截图贴进 AI 软件）、框选窗口里的区域、滚轮反向、点击反馈、显示按键、触控板防误触、区分左右修饰键 |
| 读取剪贴板 | 剪贴板历史 |
| 后台运行 | 防止休眠 |

## 隐私

- 没有统计，没有账号。只有使用 AI 功能时才联网，内容只发给你自己填的那个服务。
- AI 接口按 OpenAI 的格式调用，地址、模型、密钥都由你填。密钥存在系统钥匙串里。
- 剪贴板历史存在本机的 `~/Library/Application Support/Toolbox`（沿用早期的名字），没有加密。密码管理器声明不要记录的内容会跳过，也可以随时暂停或清空。

## 已知限制

- 三指轻点、触控板防误触、单词音标和合盖不休眠用到了苹果没有公开承诺的系统接口，升级 macOS 后可能失效。也因为这个，上不了 App Store。
- 触控板防误触、合盖不休眠还没有在很多机型上试过，遇到问题欢迎反馈。

## Windows 版

[windows/](windows/) 目录里有一个 C# 写的 Windows 11 版本，功能大体对应，界面只有中文，说明见 [windows/README.md](windows/README.md)。项目以 macOS 为主，Windows 版只做附带维护，新功能不保证同步。

## 参与开发

见 [CONTRIBUTING.md](CONTRIBUTING.md)。

## 许可证

[MIT](LICENSE)
