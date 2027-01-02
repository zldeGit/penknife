<img src="docs/images/icon.png" width="128" alt="Penknife">

# Penknife

[简体中文](README.md) | English

A lightweight macOS menu bar toolkit that appears only when you press a hotkey. Written in Swift 6 with no third-party libraries.

**[Download the latest version](https://github.com/zldeGit/penknife/releases/latest)** · Requires macOS 26 or later on Apple silicon

## Three things worth trying first

### Take a screenshot, then draw, pixelate or pin it

<img src="docs/images/capture.en.png" width="620" alt="A screenshot with an arrow, a box and a pixelated phone number, with a row of buttons below">

Press the hotkey and the screen freezes, so open menus and tooltips can be captured too. The image stays where it was, with a row of buttons next to it: arrows, boxes, pixelate, extract text, or pin it on top of other windows for reference. Copy, the most used one, is closest to your pointer, and every button has a single-key shortcut.

Press Return to paste the image straight into the AI app you used last (Claude, ChatGPT, Codex, Orca, or Claude Code and Codex in a terminal), then keep typing. It’s never sent automatically.

### Copy something, then convert it right there

<img src="docs/images/clipboard.en.png" width="560" alt="Clipboard history with convert buttons next to a timestamp and JSON">

Clipboard history recognizes timestamps, JSON, Base64, URL-encoded text and JWTs, and offers a convert button next to them, so you don’t need a web tool. Press ⌘1 to ⌘9 to paste one of the first nine items.

### Select text, then ask AI

<img src="docs/images/ai.en.png" width="760" alt="Selected English text with its translation in a small window next to it">

Select text in any app and press a hotkey to translate, polish, explain or summarize it. The answer appears as it’s written, and ⌘Return replaces the original. With nothing selected, it uses the text or image you just copied. Translations can be read aloud, and single English words come with their pronunciation. It uses your own AI service, and you can add your own commands.

The images use demo data.

## All features

| | Tool | What it does |
|---|---|---|
| <img src="docs/images/tool-screenshot.png" width="32" alt=""> | **Screenshot** | Freezes the screen when you press the hotkey and detects windows and areas inside them. Draw arrows and boxes, pixelate, pick colors, extract text, pin images to the screen, press Return to paste them into an AI app, or ask your own AI service about them |
| <img src="docs/images/tool-clipboard.png" width="32" alt=""> | **Clipboard History** | Remembers text and images you copy, with search, pinning and ⌘1–⌘9 to paste directly. Offers one-click conversion for timestamps, JSON, Base64, URL-encoded text and JWTs |
| <img src="docs/images/tool-windows.png" width="32" alt=""> | **Window Management** | Halves, maximize, center, shrink and center, move to the next display |
| <img src="docs/images/tool-apps.png" width="32" alt=""> | **App Hotkeys** | One hotkey per app: launch it, bring it to the front, or hide it if it’s already in front |
| <img src="docs/images/tool-ai.png" width="32" alt=""> | **AI Assistant** | Select text in any app and press a hotkey to translate, polish, explain or summarize it. Add your own commands |
| <img src="docs/images/tool-input.png" width="32" alt=""> | **Keyboard & Mouse** | Trackpad palm guard, reversed mouse wheel (trackpad unchanged), click feedback, keystroke display, modifier keys per app (for example, swap Option and Command only in a remote desktop) |
| <img src="docs/images/tool-sleep.png" width="32" alt=""> | **Prevent Sleep** | Keeps your Mac awake on power, with separate options for lid open and closed, and an optional timer |

Hotkeys can also be a middle or side mouse button or a three-finger tap on a trackpad, and can tell left and right modifier keys apart.

## Install

1. Download `Penknife-<version>.zip` from the [releases page](https://github.com/zldeGit/penknife/releases/latest), unzip it, and drag `Penknife.app` into Applications.
2. The first time you open it, macOS blocks it because it can’t verify the developer. The project has no paid Apple developer account, so the app isn’t notarized. Click Done.
3. Open System Settings › Privacy & Security, scroll down to Penknife, click Open Anyway, and enter your password. You only need to do this once.

The first time it opens, a setup guide suggests three hotkeys and explains the permissions. Nothing you copy is recorded until you click Get Started.

To update, download the new version and replace the old one in Applications. Your settings are kept.

### Build it yourself

Requirements:

- macOS 26 or later
- Xcode 27 (the only version it has been built with so far)
- [XcodeGen](https://github.com/yonaskolb/XcodeGen)

```bash
brew install xcodegen
git clone https://github.com/zldeGit/penknife.git
cd penknife
make install
open /Applications/Penknife.app
```

`make install` puts the app at `/Applications/Penknife.app` and replaces any app already there with that name.

Builds are ad-hoc signed by default, so no Apple developer account is needed. The downside is that macOS asks for permissions again after every rebuild. If you rebuild often, copy `Config/Signing.local.xcconfig.example` to `Config/Signing.local.xcconfig` and fill in your own team ID.

## Language

The interface is available in English and Simplified Chinese and follows your system language. Any other system language shows English. To choose a language for this app only, go to System Settings › General › Language & Region › Applications.

## Permissions

Each one is needed only for the features listed:

| Permission | Used for |
|---|---|
| Screen Recording | Screenshots |
| Accessibility | Moving windows, reading selected text, automatic pasting (including screenshots into AI apps), detecting areas inside windows, reversed scrolling, click feedback, keystroke display, palm guard, telling left and right modifier keys apart |
| Reading the clipboard | Clipboard history |
| Running in the background | Sleep prevention |

## Privacy

- No analytics and no account. The app goes online only when you use an AI feature, and sends content only to the service you set up.
- AI requests use the OpenAI format. You provide the address, model and API key. The key is stored in the macOS Keychain.
- Clipboard history is stored unencrypted on your Mac in `~/Library/Application Support/Toolbox` (an earlier name). Content that password managers mark as private is skipped. You can pause recording or clear the history at any time.

## Known limitations

- Three-finger tap, the palm guard, word pronunciations and staying awake with the lid closed rely on system interfaces that Apple doesn’t officially support. They may break after a macOS update, and they rule out the App Store.
- The palm guard and lid-closed mode haven’t been tested on many Mac models. Reports are welcome.
- Code comments, logs and most project documents are in Chinese.

## Windows

[windows/](windows/) contains a Windows 11 version written in C#, with roughly the same features and a Chinese-only interface. macOS is the main focus. The Windows version is maintained on the side and may not get new features.

## Contributing

Issues and pull requests in English are welcome. See [CONTRIBUTING.md](CONTRIBUTING.md) (in Chinese).

## License

[MIT](LICENSE)
