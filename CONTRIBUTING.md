# 参与开发

欢迎提问题和改进。改动比较大时，请先开一个 issue 说一下想法，免得白写。

## 几条原则

- **轻量优先。** 不引入第三方库，优先用系统自带的能力。
- **不做多余的后台工作。** 功能尽量只在按下快捷键时干活，能用系统通知就不轮询。
- **涉及快慢、大小的改动，先量再说。** 在说明里附上数字。

以 macOS 版为主。Windows 版欢迎修问题，新功能不要求两边同步。

## 编译和测试

```bash
brew install xcodegen
make build     # 编译
make test      # 运行全部测试
make check-text  # 编译，并检查界面文字有没有漏写英文
make install   # 安装到 /Applications，安装前请先退出正在运行的 Penknife
```

`Penknife.xcodeproj` 由 `project.yml` 生成，不要直接改它。

测试只在进程内模拟，不会发送真实按键，也不会请求 AI。

Windows 版的编译和测试方法见 [windows/README.md](windows/README.md)。

## 目录

| 位置 | 内容 |
|---|---|
| `Toolbox/App`（`Toolbox` 是早期的名字） | 外壳：菜单栏图标、主窗口 |
| `Toolbox/Core` | 公共部分：快捷键、悬浮窗、AI 接口、日志 |
| `Toolbox/Tools` | 每个工具一个目录 |
| `PowerAgent` | 防止休眠用的后台小程序 |
| `Tests` | 测试 |
| `Config` | 签名设置 |
| `windows` | Windows 版 |

加一个新工具：在 `Toolbox/Tools` 下建目录，再到 `Toolbox/App/RootView.swift` 里加上它的名称、状态和界面。

## 界面文字

界面有中文和英文，都写在 `Toolbox/Resources/Localizable.xcstrings` 里，中文原文就是每一条的名字。加新文字时：

- `Text("…")`、`Button("…")` 这类直接写中文就会自动翻译。其他地方要写成 `String(localized: "…")`。
- 一句话写完整，不要用加号把几段拼起来，因为英文的语序不一样。
- 在 `Localizable.xcstrings` 里补上英文，然后运行 `make check-text`。

日志和代码注释用中文就行，不用翻译。

## 提交

- 提交信息写成 `类型: 中文描述`，例如 `fix: 修复键盘重连后改键失败`。常用类型有 `feat`、`fix`、`docs`、`refactor`、`test`。
- 一个合并请求只做一件事，并说明在什么机型、什么系统版本上试过。
- 不要提交自己的签名设置、密钥，也不要在截图和日志里留下个人信息。

提交的代码按 [MIT 许可证](LICENSE) 发布。
