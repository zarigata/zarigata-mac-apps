<div align="center">

<img src="docs/assets/syncfoldr-icon.png" width="96" alt="">

# zarigata mac apps

**Small native Mac apps that do one job each.**
An SSH client, a folder backup for your NAS, and a skull that keeps your Mac awake.

[![CI](https://img.shields.io/github/actions/workflow/status/zarigata/zarigata-mac-apps/ci.yml?branch=main&style=flat-square&label=CI)](https://github.com/zarigata/zarigata-mac-apps/actions/workflows/ci.yml)
[![Release](https://img.shields.io/github/v/release/zarigata/zarigata-mac-apps?style=flat-square)](https://github.com/zarigata/zarigata-mac-apps/releases/latest)
[![License: MIT](https://img.shields.io/badge/license-MIT-c9a227?style=flat-square)](LICENSE)
![macOS 14+](https://img.shields.io/badge/macOS-14%2B-1b1a18?style=flat-square&logo=apple)

[Website](https://zarigata.github.io/zarigata-mac-apps/) · [Download](https://github.com/zarigata/zarigata-mac-apps/releases/latest) · [Report a problem](https://github.com/zarigata/zarigata-mac-apps/issues)

<img src="docs/assets/syncfoldr-nearby.png" width="820" alt="SyncFoldr listing the SMB servers, SFTP hosts and disks it found on the network">

</div>

## The apps

| | App | What it does | Size | Needs |
| --- | --- | --- | --- | --- |
| <img src="docs/assets/sshailer-icon.png" width="20" alt=""> | **[SShailer](SShailer/)** | SSH terminal, SFTP browser, port forwarding and a portable encrypted vault. A native PuTTY and Termora alternative | 9 MB | macOS 15, Apple Silicon |
| <img src="docs/assets/syncfoldr-icon.png" width="20" alt=""> | **[SyncFoldr](SyncFoldr/)** | Folder backup from your Mac to a NAS (SMB), an SFTP host or an external disk. Never deletes, keeps old versions | 3 MB | macOS 14 |
| <img src="docs/assets/crazy-1.svg" width="28" alt=""> | **[Coca](Coca/)** | A menu-bar skull that keeps your Mac and display awake with `caffeinate` | under 1 MB | macOS 14 |

All three are written in Swift with SwiftUI or AppKit. None of them has telemetry or an account, none phones home, and none needs a runtime installed first.

### SShailer

- Terminal tabs with password, keyboard-interactive, key and ssh-agent login; host keys checked against `known_hosts`
- SFTP browser on the same connection: drag and drop upload, download, rename, chmod, delete
- Local (`-L`), remote (`-R`) and SOCKS5 (`-D`) forwards that reconnect by themselves; toggle them from the menu bar
- Passwords and passphrases in the macOS Keychain; OpenSSH, PEM and PuTTY `.ppk` keys
- `.ssvlt` vault for a USB stick: AES-256-GCM, unlocked by an Argon2id password or a 24-word phrase

[Full README](SShailer/README.md) · [Website tour](https://zarigata.github.io/zarigata-mac-apps/sshailer/) · [Changelog](SShailer/CHANGELOG.md)

### SyncFoldr

- **Finds your destinations**: SMB servers and SFTP hosts on the network (Bonjour), plus mounted shares and external disks, in one list
- **Opens them for you**: pick a NAS and its shares show up in a menu; press Browse to mount the share and click to the folder you want
- Backs up new and changed files, never deletes on either side, and keeps the old version of anything it replaces
- Survives a slow or dropped NAS: it waits, reconnects and carries on, and a restart never starts over
- Resumable transfers, verified with SHA-256 before anything is replaced
- Watch mode, menu bar status and launch at login. Idles at 0% CPU and about 34 MB of memory
- Works with old NAS boxes: tested live against a Seagate BlackArmor that only speaks SMB1, as guest

[Full README](SyncFoldr/README.md) · [Core API](SyncFoldr/docs/syncfoldr-core-api.md)

### Coca

- Click the skull, turn it on, and your Mac stays awake; turn it off and the skull goes back to sleep
- If Coca quits or crashes, `caffeinate` stops with it, so your Mac never stays awake by accident
- One Swift file and six SVG frames that follow the menu bar's light or dark look

[Full README](Coca/README.md)

## Install

Each [release](https://github.com/zarigata/zarigata-mac-apps/releases/latest) has one zip per app and a `SHA256SUMS` file.

1. Download the zip, unzip it and drag the app to `/Applications`.
2. The apps are ad-hoc signed because there is no paid Apple Developer ID yet, so macOS blocks the first launch. Open the app once, then go to **System Settings → Privacy & Security** and click **Open Anyway**. Or in Terminal:

   ```sh
   xattr -dr com.apple.quarantine /Applications/SyncFoldr.app
   ```

## Build from source

You need the Xcode Command Line Tools (`xcode-select --install`). No Homebrew and no other package managers.

```sh
git clone https://github.com/zarigata/zarigata-mac-apps.git
cd zarigata-mac-apps

(cd SShailer  && scripts/build-app.sh)   # .build/app/SShailer.app, plus size and launch checks
(cd SyncFoldr && scripts/build-app.sh)   # build/SyncFoldr.app
(cd Coca      && ./install.sh)           # builds, installs to /Applications and starts it
```

Tests:

```sh
(cd SShailer  && swift test)
(cd SyncFoldr && swift test)
SYNCFOLDR_NAS=nas.local/Share swift test --filter NAS   # in SyncFoldr/: live sync against a real SMB share
```

## Repository layout

```
.
├── SShailer/     SSH and SFTP client     (Swift package, libssh2 vendored)
├── SyncFoldr/    Folder backup           (Swift package: SyncFoldrCore + app)
├── Coca/         Keep-awake menu bar app (one Swift file + SVG frames)
├── docs/         GitHub Pages site (landing page, SShailer tour, screenshots)
└── .github/      CI for all three apps and the release workflow
```

Each app folder stands on its own: its own `Package.swift` or build script, its own README and its own tests. Their git history from the old separate repositories is kept here.

## Releases

Pushing a tag such as `v2026.12.20` runs [CI](.github/workflows/ci.yml), which tests and builds all three apps and publishes one GitHub Release with `SShailer-macos-arm64.zip`, `SyncFoldr-macos-arm64.zip`, `Coca-macos-arm64.zip` and `SHA256SUMS`. The file names have no version in them, so `releases/latest/download/<name>` links keep working.

## Contributing

Issues and pull requests are welcome. Keep changes small and native: system frameworks first, no new dependencies for a few lines of code, and a test for any new logic. CI must pass on every pull request.

## License

[MIT](LICENSE) © 2026 zarigata. Third-party components used by SShailer are listed in [its README](SShailer/README.md#third-party-components).
