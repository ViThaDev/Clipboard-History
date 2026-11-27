# Clipboard History

[![Latest release](https://img.shields.io/github/v/release/ViThaDev/Clipboard-History?label=release&color=3b82f6)](https://github.com/ViThaDev/Clipboard-History/releases/latest) [![macOS](https://img.shields.io/badge/platform-macOS-1e293b)](https://github.com/ViThaDev/Clipboard-History/releases/latest) [![Buy Me a Coffee](https://img.shields.io/badge/Buy%20Me%20a%20Coffee-ViThaDev-ffdd00?logo=buymeacoffee&logoColor=black)](https://buymeacoffee.com/ViThaDev)

**Clipboard History** is a lightweight native macOS utility for accessing your recent clipboard items from a menu bar dropdown or floating panel — with global keyboard shortcuts, Finder cut/paste support, screenshot capture support, and 100% local storage.

## Features

- **Menu Bar & Floating Panel** — Browse and paste recent clipboard history items quickly from the menu bar or floating panel.
- **Global Keyboard Shortcuts** — Open your clipboard history and trigger actions from anywhere using customizable shortcuts.
- **Finder Cut & Paste Support** — Supports cut-and-move workflow in Finder alongside standard paste operations.
- **Screenshot Capture Support** — Integrated screenshot trigger with automatic history tracking.
- **100% Local & Private** — Runs completely locally on your Mac with no accounts, analytics, or network requests.

## Download

You can get the latest `.dmg` installer **[here](https://github.com/ViThaDev/Clipboard-History/releases/latest)**.

## Installation

1. Open the downloaded `.dmg` and drag **Clipboard History.app** into **Applications**.
2. If macOS Gatekeeper warns on first launch (ad-hoc signed build), run once in Terminal:
   ```bash
   xattr -cr "/Applications/Clipboard History.app"
   ```
3. Launch **Clipboard History** from Applications and grant Accessibility / Input Monitoring permissions in **System Settings → Privacy & Security** when prompted so global shortcuts and pasting work smoothly.

## Build from source

Requires Xcode on macOS:

```bash
./scripts/create-dmg.sh --adhoc
```

Or open `ClipboardHistory.xcodeproj` in Xcode and build the `ClipboardHistory` scheme directly.

## License

[MIT License](LICENSE)
