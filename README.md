# Penknife

一个轻量的 macOS 效率工具合集，常驻菜单栏。截图、剪贴板历史、窗口管理、快捷键打开应用、AI 助手、键盘鼠标调整、防止休眠，都在一个应用里。

用 Swift 6 写成，不带任何第三方库。

> A lightweight, dependency-free macOS menu bar toolkit: screenshots, clipboard history, window management, app hotkeys, AI on selected text, input device tweaks and sleep prevention. The interface is currently in Simplified Chinese only.

目前是早期版本（0.1.0）。应用里显示的名字是“工具箱”。

## 功能

| 工具 | 能做什么 |
|---|---|
| 截图 | 按下快捷键就定格画面，自动框选窗口和窗口里的区域。可以画箭头、画方框、打码、取色、提取文字、贴在屏幕上，或发给 AI 提问 |
| 剪贴板历史 | 记住复制过的文字和图片，可以搜索、置顶。识别到时间戳、JSON、Base64、网址编码、JWT 时，旁边会出现转换按钮 |
| 窗口管理 | 左右上下半屏、最大化、居中、缩小居中、移到下一块显示器 |
| 快捷键打开应用 | 给任意应用设快捷键：没开就启动，开着就切到最前面，再按一次隐藏 |
| AI 助手 | 在任何软件里选中文字，按快捷键翻译、润色、解释、总结。指令可以自己增删 |
| 键盘与鼠标 | 触控板防误触、鼠标滚轮反向（触控板不变）、点击反馈、显示按键、在 Windows App 里互换 Option 和 Command |
| 防止休眠 | 接电时保持唤醒，合盖、开盖可以分开设，可以定时结束 |

快捷键除了键盘组合，还支持妙控板三指轻点，也能区分左右两侧的修饰键。

## 安装

目前只提供源码，需要自己编译。

需要：

- macOS 26 或更新的版本
- Xcode 27（目前只在这个版本上编译过）
- [XcodeGen](https://github.com/yonaskolb/XcodeGen)

```bash
brew install xcodegen
git clone https://github.com/zldeGit/penknife.git
cd penknife
make install
open /Applications/Toolbox.app
```

`make install` 会把编译好的应用放到 `/Applications/Toolbox.app`，已经有同名应用时会替换它。

默认用临时签名，不需要苹果开发者账号。缺点是每次重新编译后，系统授权要重新给一遍。经常改代码的话，按 [Config/Signing.xcconfig](Config/Signing.xcconfig) 里的说明换成自己的证书。

## 需要的授权

只在用到对应功能时才需要：

| 授权 | 用在哪里 |
|---|---|
| 屏幕录制 | 截图 |
| 辅助功能 | 窗口管理、取选中的文字、自动粘贴、框选窗口里的区域、滚轮反向、点击反馈、显示按键、触控板防误触、区分左右修饰键 |
| 读取剪贴板 | 剪贴板历史 |
| 后台运行 | 防止休眠 |

## 隐私

- 没有统计，没有账号。只有使用 AI 功能时才联网，内容只发给你自己填的那个服务。
- AI 接口按 OpenAI 的格式调用，地址、模型、密钥都由你填。密钥存在系统钥匙串里。
- 剪贴板历史存在本机的 `~/Library/Application Support/Toolbox`，没有加密。密码管理器声明不要记录的内容会跳过，也可以随时暂停或清空。

## 已知限制

- 界面只有简体中文。
- 三指轻点、触控板防误触和合盖不休眠用到了苹果没有公开承诺的系统接口，升级 macOS 后可能失效。也因为这个，上不了 App Store。
- 触控板防误触、合盖不休眠还没有在很多机型上试过，遇到问题欢迎反馈。

## Windows 版

[windows/](windows/) 目录里有一个 C# 写的 Windows 11 版本，功能大体对应，说明见 [windows/README.md](windows/README.md)。项目以 macOS 为主，Windows 版只做附带维护，新功能不保证同步。

## 参与开发

见 [CONTRIBUTING.md](CONTRIBUTING.md)。

## 许可证

[MIT](LICENSE)
