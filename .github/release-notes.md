One zip per app, all Apple Silicon. Check the files against `SHA256SUMS` with `shasum -a 256 -c SHA256SUMS`.

| File | App | Needs |
| --- | --- | --- |
| `SShailer-macos-arm64.zip` | SSH, SFTP and port forwarding | macOS 15 |
| `SyncFoldr-macos-arm64.zip` | Two-way folder sync for NAS, SMB, SFTP and disks | macOS 14 |
| `Coca-macos-arm64.zip` | Keeps your Mac awake from the menu bar | macOS 14 |

## Install

1. Unzip and drag the app to `/Applications`.
2. The apps are ad-hoc signed (no Apple Developer ID yet), so macOS blocks the first launch.
   Open the app once, then go to **System Settings → Privacy & Security** and click **Open Anyway**.
   Or in Terminal: `xattr -dr com.apple.quarantine /Applications/<App>.app`.

Website: https://zarigata.github.io/zarigata-mac-apps/ · Changes per app: see each app's folder in the repository.
