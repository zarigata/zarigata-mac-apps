<div align="center">

<img src="../docs/assets/sshailer-icon.png" width="128" alt="">

# SShailer

**A free, native SSH client for Mac.** Terminal, SFTP, port forwarding, saved passwords and keys, and a
USB-portable encrypted vault — in one small Swift app. A PuTTY and Termora alternative for macOS.

[![Release](https://img.shields.io/github/v/release/zarigata/zarigata-mac-apps?display_name=tag&sort=semver&style=flat-square)](https://github.com/zarigata/zarigata-mac-apps/releases/latest)
[![License: MIT](https://img.shields.io/badge/license-MIT-blue?style=flat-square)](LICENSE)
[![Platform](https://img.shields.io/badge/macOS%2015%2B-Apple%20Silicon-black?style=flat-square&logo=apple)](https://github.com/zarigata/zarigata-mac-apps/releases/latest)
[![Stars](https://img.shields.io/github/stars/zarigata/zarigata-mac-apps?style=flat-square)](https://github.com/zarigata/zarigata-mac-apps/stargazers)
[![Tests](https://img.shields.io/github/actions/workflow/status/zarigata/zarigata-mac-apps/ci.yml?branch=main&style=flat-square&label=tests)](https://github.com/zarigata/zarigata-mac-apps/actions)

[Download for Mac](https://zarigata.github.io/zarigata-mac-apps/sshailer/) · [Website](https://zarigata.github.io/zarigata-mac-apps/sshailer/) · [Releases](https://github.com/zarigata/zarigata-mac-apps/releases/latest) · [Changelog](CHANGELOG.md)

</div>

---

SShailer is an SSH and SFTP client written in Swift with SwiftUI and AppKit — not a web app, not a
Java app, not an Electron shell. The download is one 9 MB `.app` that uses about 40–75 MB of memory
while you work. It speaks SSH through libssh2 1.11 and OpenSSL 3.6, keeps secrets in the macOS
Keychain, and can carry your hosts and keys on a USB stick inside an encrypted `.ssvlt` vault that
only this app can open.

> Status: **0.1 — early public build.** The core is solid and self-tested; the extra safety
> features are on the [roadmap](#roadmap). Follow the repo to hear about each release.

## Why SShailer

| | SShailer | PuTTY on Mac | Termora |
|---|---|---|---|
| Native macOS app (SwiftUI, AppKit) | ✅ | ❌ Windows app through XQuartz | ❌ Java UI |
| One small download, no runtime to install | ✅ 9 MB | ~5 MB + XQuartz (~100 MB) | Installer with bundled runtime |
| SFTP file browser built in | ✅ | ❌ separate command-line tools | ✅ |
| Saved passwords and passphrases | ✅ macOS Keychain | ✅ | ✅ |
| PuTTY `.ppk`, OpenSSH and PEM keys | ✅ | `.ppk` only | ✅ |
| Portable vault for USB drives (`.ssvlt`) | ✅ | ❌ | ❌ |
| Unlock a vault with a 24-word phrase instead of a password | ✅ | ❌ | ❌ |
| Local (`-L`), remote (`-R`) and SOCKS5 (`-D`) forwards per host, auto-reconnect | ✅ | ✅ (no reconnect) | ✅ |
| Forward toggles in the menu bar, PAC export for the SOCKS proxy | ✅ | ❌ | ❌ |
| AI Copilot on the session (local model, secrets redacted before sending) | ✅ | ❌ | ❌ |
| Command Guard and Paste Guardian ask before a destructive command or paste runs | ✅ | ❌ | ❌ |
| Session timeline with search and asciinema export | ✅ | ❌ | ❌ |
| Secrets printed to the terminal are masked in the timeline and exports | ✅ | ❌ | ❌ |
| Key Health (weak, duplicate, unused, stale keys) | ✅ | ❌ | ❌ |
| Host Radar: reachability and latency of saved hosts in the sidebar | ✅ | ❌ | ❌ |
| Import hosts from `~/.ssh/config` and PuTTY sessions (`.reg`) | ✅ | ❌ | ❌ |
| Zero telemetry | ✅ | ✅ | not documented |

## Features

### SSH terminal
- Tabs, themes, resize, colors, mouse reporting — a real terminal, not a text view.
- Password, keyboard-interactive, public-key and ssh-agent authentication.
- Host key fingerprints checked against `known_hosts`; unknown hosts get a trust-on-first-use prompt,
  changed keys are refused.
- Keep-alive: a dead connection is noticed within about 30 seconds, and SShailer reconnects port
  forwards by itself.

### Hosts, passwords and keys
- Host book with groups, tags and notes. One SSH connection per host is shared by every tab, the
  SFTP browser and the port forwards (a second tab costs a channel, not a handshake).
- Passwords and key passphrases live in the **macOS Keychain**, never in plain files.
- Generate Ed25519, RSA 4096 or ECDSA keys; import OpenSSH, PEM and **PuTTY `.ppk`** (v2 and v3);
  copy fingerprints; **deploy a public key** to the server you are connected to.
- **Key Health** at the top of the Keys window: RSA keys below 2048 bits, two files that hold the
  same key, keys no saved host uses, key files older than two years, and which hosts use each key.
- **Host Radar** (off by default, Settings → General): the sidebar shows each host's latency in
  milliseconds or "unreachable", probed every 30 seconds with a TCP connection.

- **Import** (Settings → Import): hosts from `~/.ssh/config` (key files, forwards) and PuTTY sessions
  from a Windows `.reg` export; known hosts come straight from `~/.ssh/known_hosts`.

### Portable encrypted vault (`.ssvlt`)
- Put your hosts and keys in one file on a USB drive and open it on any Mac with SShailer.
- AES-256-GCM, Argon2id password (`fast` / `balanced` / `paranoid`) **or a 24-word BIP39 phrase** you
  can memorise.
- Copies merge (Lamport clocks, union by id, 30-day tombstones), writes are atomic with three
  rolling backups, and the vault locks itself when the drive is unmounted or the Mac sleeps
  (`⇧⌘L` locks on demand).

### SFTP browser
- Browse remote files in a window: navigate, upload (drag and drop too), download, open, rename,
  chmod, delete.

### Port forwarding
- Per host: local forwards (`ssh -L`), remote forwards (`ssh -R`) and SOCKS5 dynamic forwards
  (`ssh -D`); port 0 lets the system pick a free one.
- Listeners reconnect when the connection drops; the Forwards window shows every tunnel and copies
  the rules as `ssh_config` lines or a PAC file for the SOCKS proxy.
- A menu bar item toggles any forward without opening the window and locks the vault.

### Command Guard and Paste Guardian
- Pressing Return on a destructive command (`rm -rf /`, `mkfs`, `dd` to a disk, `git push --force`,
  `git reset --hard`, `DROP DATABASE`, `shutdown`, a fork bomb, …) asks **"Run this command?"**
  with the reason first. "Run Anyway" is one click; every guard has a switch in Settings → Safety.
- A paste with several lines, control characters, hidden (zero-width or bidi) characters or a risky
  command shows a preview first, so a web page cannot slip a hidden command into your shell.

### Session timeline and Secret Masker (⇧⌘T)
- Every command with its time and output, searchable, exportable to asciinema `.cast` (replay with
  `asciinema play`), plain text or a Markdown runbook. The timeline lives in memory only.
- Secrets that scroll by (`PASSWORD=…`, tokens, API keys, private key blocks) are masked in the
  timeline and in every export; the status bar shows how many. The terminal screen is not altered.

### AI Copilot (⌥⌘A)
- A panel beside the terminal with one click per question: **Explain** what happened, **Fix** the
  error, write a **Command** from plain English, **Summarize** the session as a runbook, turn the
  working commands into a **Snippet** — or ask anything about the session.
- Runs on your own Mac with **Ollama** (`127.0.0.1:11434`), **LM Studio** (`127.0.0.1:1234/v1`) or
  any OpenAI-compatible server (llama.cpp, vLLM). Settings → AI probes the usual ports for you.
  "Local models only" (on by default) refuses any endpoint that is not this Mac.
- Secrets never leave the terminal: passwords, tokens, API keys, URLs with credentials, private key
  blocks and long random strings are replaced with `[redacted]` before the prompt is built, and the
  panel shows how many items it removed. History lives in memory only.
- The model never types for you. A proposed command gets an **Insert at prompt** button that puts
  one line at the cursor; you press Return yourself.

### Small and quiet
- About 9 MB on disk, 40–75 MB of memory in use.
- No account, no cloud, no analytics. The app only opens the connections you configure.
  "Check for updates" in Settings asks GitHub Releases only when you click it.

## Download and install

1. Download **SShailer-macos-arm64.zip** from the [website](https://zarigata.github.io/zarigata-mac-apps/sshailer/)
   or the [latest release](https://github.com/zarigata/zarigata-mac-apps/releases/latest).
   Requires **macOS 15 or later on Apple Silicon**. Verify the file with `SHA256SUMS`:
   `shasum -a 256 SShailer-macos-arm64.zip`.
2. Unzip and drag **SShailer.app** to `/Applications`.
3. The build is ad-hoc signed (no Apple Developer ID yet), so macOS blocks the first launch:
   open it once, then go to **System Settings → Privacy & Security**, scroll to the "SShailer was
   blocked" message and click **Open Anyway**. You only do this once. Or, in Terminal:
   ```sh
   xattr -dr com.apple.quarantine /Applications/SShailer.app
   ```
4. Add a host (`⇧⌘N`), connect, accept the host key after checking its fingerprint.

## Build from source

You need the Xcode Command Line Tools (`xcode-select --install`) — about 5 minutes on an M-series Mac:

```sh
git clone https://github.com/zarigata/zarigata-mac-apps.git
cd zarigata-mac-apps/SShailer
scripts/build-app.sh        # release build → .build/app/SShailer.app + size/launch checks
scripts/release.sh          # dist/SShailer-macos-arm64.zip + dist/SHA256SUMS
```

`swift test` runs the unit tests (needs full Xcode; with Command Line Tools only the test bundles
are compiled by `scripts/run-tests.sh`). End-to-end self-tests that spin up a throwaway `sshd`:
`scripts/spike-ssh.sh`, and `sshail vault|keys|keychain|forwards|guard|ai|import|fuzz` from the `sshail` tool
(`swift build -c release --product sshail`). CI runs the same against a local `sshd` on every push. Memory budgets use `phys_footprint`, not `ps` RSS.

## Roadmap

- Termora import (its exports are encrypted).
- Notarized builds (waiting on a Developer ID).

## Security notes

- Secrets go to the Keychain; vaults are AES-256-GCM with the header as AAD and Argon2id or
  PBKDF2-HMAC-SHA512 key derivation. The file format is documented in `Sources/VaultCore/Vault.swift`.
- SShailer never phones home. The Copilot calls only the endpoint configured in Settings → AI, and
  redacts secrets from the terminal text before building the prompt.
- Found a problem? Open an [issue](https://github.com/zarigata/zarigata-mac-apps/issues) or a pull request.

## Third-party components

libssh2 1.11.1 (BSD-3-Clause, vendored in `Vendor/libssh2` with its `COPYING`), OpenSSL 3.6 via
[openssl-spm](https://github.com/Lakr233/openssl-spm) (Apache-2.0), SwiftTerm (MIT),
argon2-swift (MIT, CC0-1.0 for the Argon2 reference code), swift-argument-parser and swift-png
(Apache-2.0).

## License

[MIT](LICENSE) © 2026 zarigata. PuTTY and Termora are trademarks of their owners; SShailer is not
affiliated with either project.

---

<div align="center">

If SShailer saves you time, [follow @zarigata on GitHub](https://github.com/zarigata) and
[★ star the repo](https://github.com/zarigata/zarigata-mac-apps/stargazers) — it is what makes the project
findable.

</div>
