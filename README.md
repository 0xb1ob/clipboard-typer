# Clipboard Typer

When **⌘V** doesn’t reach a [noVNC](https://novnc.com/) session, Clipboard Typer types the text for you. This macOS menu bar app turns plain text from your Mac clipboard into individual keystrokes. The remote machine only needs to accept keyboard input.

![The Mac clipboard contains “Hello, VM!”. Pressing Control, Option, and V types “Hello, VM!” into noVNC.](docs/shortcut.svg)

## Build and run

You’ll need **macOS 12 or later** and the **Xcode Command Line Tools**. If the tools are missing, run `xcode-select --install` first.

```sh
git clone https://github.com/0xb1ob/clipboard-typer.git
cd clipboard-typer
./build.sh
open "build/Clipboard Typer.app"
```

Look for the keyboard icon in the menu bar. The [build script](build.sh) compiles the app for your Mac’s architecture and signs it locally. It uses only macOS frameworks.

## Try it in noVNC

1. Turn off Caps Lock and make sure the Mac and the remote machine use matching keyboard layouts.
2. Copy `Hello, VM!` on your Mac. Click inside a text editor in the remote session.
3. Press and release <kbd>Control</kbd> + <kbd>Option</kbd> + <kbd>V</kbd>. Typing starts when you release the keys.
4. On first use, allow **Clipboard Typer** to send keystrokes in **System Settings → Privacy & Security → Accessibility**. On macOS 12, look under **System Preferences → Security & Privacy → Privacy**. Allow clipboard access if prompted. Return to the remote editor and try the shortcut again.

**To stop**, press the shortcut again or switch to another Mac app. To choose a different shortcut, click the keyboard icon and select **Change Shortcut**. Letter choices refer to US keyboard positions.

> [!WARNING]
> Keep the destination in focus. Switching tabs or fields in the same browser can redirect the remaining text. Each line break presses **Enter**, which can run a command or submit a form. **Tab** can move focus to another field.

## What can it type?

Clipboard Typer checks the entire text against your active Mac keyboard layout before sending any keys. It supports characters you can type with one key, with or without Shift, plus Tab and Enter. If even one character needs a dead key, Option, or a sequence of keys, the app cancels and reports its position.

| Symptom | What to check |
| --- | --- |
| The app beeps | Copy plain text. An empty clipboard or an image alone won’t work. |
| Punctuation comes out wrong | Compare the keyboard layouts on both machines. Try `A1!@#` in a text editor. |
| Typing never starts | Check Accessibility access and release all shortcut keys within five seconds. If the shortcut is taken, choose another in the keyboard menu. |
| Typing pauses | Release Shift, Control, Option, or Command to resume. |

## How it works

The [Objective-C implementation](ClipboardTyper.m) reads the clipboard when you trigger the shortcut and maps each character to a key code. Every 35 ms it sends a key-down and key-up pair, typing about 28 characters per second. The browser forwards those keystrokes to the remote session.

The app saves your shortcut preference locally. It keeps no clipboard history and makes no network requests.

[Report an issue](https://github.com/0xb1ob/clipboard-typer/issues/new) with your macOS version, browser, keyboard layouts, and a short example using non-sensitive text.
