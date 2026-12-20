# SyncFoldr

A native macOS two-way folder sync app for people who keep work on a Mac, a NAS and an external disk. Pair a folder on this Mac with a local disk, an SMB share or an SFTP host, and SyncFoldr keeps both sides in step without silently overwriting work.

## Features

- **Two-way sync** — compares both trees against the last sync manifest (size and modified date), copies changes in either direction, and propagates deletions.
- **Conflict handling** — per-job policy: keep both, prefer this Mac, prefer destination, or newest wins. Losing versions are saved as sibling conflict copies; nothing is discarded.
- **Trash for deletions** — deletions are moved to `_SyncFoldr Trash/<job name>/<timestamp>/` on the destination side, or to `~/Library/Application Support/SyncFoldr/trash/<jobID>/<timestamp>/` locally, unless "keep deleted versions" is turned off.
- **Verified, resumable transfers** — files stream into hidden `.syncfoldr-part` files, resume from the existing partial, are SHA-256 verified before an atomic rename, and are retried with backoff on failure.
- **Link profiling and adaptive concurrency** — a small probe measures write/read MB/s, latency, interface link speed and free space, classifies the link (local SSD/HDD, SMB LAN, SFTP, slow), and recommends worker and chunk counts. Override workers per job if needed.
- **Continuous sync and menu bar** — FSEvents watches the source folder with a debounce and a fallback scan timer; the menu bar extra shows overall and per-job status and offers Sync now, Pause/Resume, Open and Quit even when the window is closed.
- **Launch at login** — optional `SMAppService.mainApp` registration from Settings.
- **Destinations** — local folder, SMB share, SFTP.
- **Nearby list** — the destination form lists SMB servers and SFTP hosts found over Bonjour, plus mounted network shares and external disks. Picking an SMB server fills in its address and offers its shares (listed as guest) in a menu next to the Share field. **Browse** mounts the share (typed password, Keychain or guest) and opens it in the standard folder picker so you click to the subfolder instead of typing it; picking a disk opens the picker on that disk.
- **Plan preview** — dry-run scan that lists grouped action counts, total bytes and per-file reasons without writing anything.

## Build and run

Requires macOS 14 or later and the Xcode Command Line Tools (`swift`, `codesign`). No Homebrew or third-party packages.

```sh
./scripts/build-app.sh          # swift build -c release, assemble and ad-hoc sign build/SyncFoldr.app
open build/SyncFoldr.app        # launch
```

`./scripts/run.sh` builds the app if it is missing and opens it; `./scripts/run.sh --binary` runs the executable directly. `swift build` alone compiles the package without producing the app bundle. The build strips local symbols, so the app is about 3 MB.

The app icon lives in `assets/AppIcon.icns`; regenerate it with `swift scripts/make-icon.swift`.

### Testing against a real NAS

The core suite runs offline. To also run a live two-way sync against an SMB share (it works in a throwaway `syncfoldr-test-*` folder and removes it afterwards):

```sh
SYNCFOLDR_NAS=cube.local/DRIVE2 swift test --filter NAS        # guest
SYNCFOLDR_NAS=nas.local/Backup/alice swift test --filter NAS     # user, password from Keychain
```

## Authentication by destination

| Destination | How it authenticates |
| --- | --- |
| Local folder | No credentials; the folder is accessed directly. |
| SMB share | Username and password, or guest access when no password is saved (older NAS boxes such as a Seagate BlackArmor, SMB1). The password is stored in your login Keychain under service `com.syncfoldr.smb`, account `user@host/share`, and is read only by Core when mounting the share. It is never written to `jobs.json` or logs. Shares are mounted privately under `~/Library/Application Support/SyncFoldr/mounts/<hash>` with `/sbin/mount_smbfs` and unmounted when the sync finishes. |
| SFTP | SSH keys or `ssh-agent` only. Enable Remote Login on the Mac peer (System Settings > General > Sharing > Remote Login) and make sure your key is authorized there. An optional private key path can be set per job; commands run in batch mode with `/usr/bin/ssh` and `/usr/bin/sftp`. **Password authentication is not supported.** |

## Safety model

- Both sides are compared against the manifest from the last successful sync; unchanged files are left alone and a first run on identical trees records a baseline without copying.
- Conflicts never lose data: the policy picks the main version and the other is saved as a conflict copy; every conflict is recorded with its resolution and saved-as path.
- With "keep deleted versions" on, a deletion moves the file to trash instead of removing it, on both local and remote destinations.
- A destination file is never replaced until the partial upload passes checksum verification; downloads are verified in a temporary file before being renamed over the source.
- Every relative path is validated to stay inside the root (no absolute paths, no `..`, no NUL), and `.syncfoldr-part` files are always excluded.
- Pause and cancel are cooperative and leave partial files for resume; profiling failure is non-fatal.
- The SMB password stays in Keychain; SFTP keys never leave the key files and agent.

## Known v1 limitations

- No block-level delta sync; a changed file is transferred whole (resuming partials where possible).
- No SFTP password authentication.
- No cloud providers (Dropbox, iCloud Drive, Google Drive and similar).
- SMB goes through the system `mount_smbfs`, which still negotiates SMB1 with old NAS firmware; verified against a Seagate BlackArmor.
- No background LaunchAgent or daemon: SyncFoldr must be running as a menu-bar app (optionally launch at login) for continuous sync and scheduled watchers.
- Not sandboxed or Mac App Store distributed; ad-hoc signed for local use.
- No iOS companion app.
- Conflict copies use a timestamp suffix and are not auto-merged.

## Project layout

- `Sources/SyncFoldrCore` — models, planner, backends (local, SMB, SFTP), coordinator, link profiler, watcher, Keychain.
- `Sources/SyncFoldr` — SwiftUI app: `SyncFoldrApp.swift`, `State/AppModel.swift`, `Theme/`, `Components/`, `Views/`.
- `Tests/SyncFoldrCoreTests` — Core test suite.
- `docs/syncfoldr-core-api.md` — binding API contract between Core and the app.
- `scripts/build-app.sh`, `scripts/run.sh` — packaging and launch helpers.
