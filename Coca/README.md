# Coca

A skull in your Mac's menu bar that keeps the Mac awake.

![The six animation frames: two sleeping, four on coffee](docs/frames.png)

When it is off, the skull sleeps. When it is on, it drinks coffee and loses its mind, and your Mac and its display stay awake. Under the hood it runs Apple's built-in `caffeinate -di`.

One Swift file, six SVG frames, no dependencies.

## Install

Needs macOS 14 or later and the Xcode command line tools (`xcode-select --install`).

```sh
git clone https://github.com/zarigata/zarigata-mac-apps.git
cd zarigata-mac-apps/Coca
./install.sh
```

This builds the app into `/Applications/Coca.app`, starts it, and adds it to your login items so it opens when the Mac starts.

## Use

Click the skull, then **Turn on** or **Turn off**. **Quit** closes the app and lets the Mac sleep again.

If Coca crashes or is force quit, `caffeinate` stops with it, so the Mac never stays awake by accident.

## Stop it opening at login

System Settings → General → Login Items → turn off Coca.

## Uninstall

Quit Coca from its menu, then delete `/Applications/Coca.app`.

## Files

| File | What it is |
| --- | --- |
| `Coca.swift` | The whole app |
| `icons/` | Animation frames, 28×18 SVG, drawn as template images so they follow the menu bar's light or dark color |
| `install.sh` | Builds, installs and starts the app |

## License

MIT
