# Changelog

All notable changes to SShailer are documented here. The format follows
[Keep a Changelog](https://keepachangelog.com/en/1.1.0/) and the project uses
[semantic versioning](https://semver.org/).

## [Unreleased]

### Added

- Remote port forwards (`ssh -R`) per host: the server listens and sends
  connections back through SShailer to a host this Mac reaches.
- Menu bar extra: every forward of every host as a toggle (● = listening),
  "Port Forwards…" and "Lock Vault".
- "Copy PAC" in the Forwards window: a proxy auto-config file that routes
  through the enabled SOCKS5 forwards.

### Added (Phase 7)

- AI Copilot panel (`⌥⌘A`, toolbar sparkles): Explain, Fix, Command, Summarize,
  Snippet and free questions about the current session; answers stream in as
  Markdown, with "Insert at prompt" (one line, never auto-run) and Copy code.
- Settings → AI: Ollama or any OpenAI-compatible endpoint (LM Studio,
  llama.cpp, vLLM), "Detect local servers" (probes 11434/1234/8080/8000),
  model, temperature, context lines, "Local models only" (default on).
- Secret redaction before any terminal text leaves the Mac: assignments
  (`PASSWORD=…`), flags (`sshpass -p …`, `mysql -p…`), Authorization headers,
  URL credentials, known token shapes (AWS, GitHub, Slack, OpenAI, Google,
  JWT), private key blocks and long mixed alphanumeric runs; the panel shows
  the number of redacted items. History is in memory only.
- `sshail ai` self-test (redaction; `SPIKE_AI_LIVE=1` adds live Ollama
  streaming over both protocols) and A1 self-test Copilot checks.

### Added (Phase 8)

- Command Guard: before Return runs a destructive command (`rm -rf /`, `mkfs`,
  `dd` to a disk, `git push --force`, `git reset --hard`, `DROP DATABASE`,
  `shutdown`, a fork bomb, …), SShailer asks "Run this command?" with the
  reason. Every switch is in Settings → Safety.
- Paste Guardian: a paste with several lines, control characters, hidden
  (zero-width or bidi) characters or a risky command shows a preview first.
- Session Timeline (`⇧⌘T`): every command with its time and output, search,
  export to asciinema `.cast`, plain text or a Markdown runbook. In memory only.
- Secret Masker: secrets printed to the terminal (`PASSWORD=…`, tokens, private
  key blocks) are masked in the timeline and every export; the status bar shows
  how many. The screen itself is never altered.
- Key Health in the Keys window: RSA below 2048 bits, two files with the same
  key, keys no host uses, key files older than two years, and which hosts use
  each key.
- Host Radar (off by default): reachability and latency of every saved host in
  the sidebar, probed every 30 seconds over a TCP connection.
- `sshail guard` self-test and A1 self-test checks for all of the above.

### Added (Phase 9)

- Settings → Import: hosts from `~/.ssh/config` (host name, user, port, key files in order,
  local/remote/SOCKS5 forwards; wildcard and `Match` blocks are skipped with a reason, `ProxyJump`
  is noted on the host) and PuTTY sessions from a Windows `.reg` export (SSH sessions only).
- Hosts that are already saved with the same host, port and user are left alone.
- `sshail import` self-test for both parsers.

### Added (Phase 10)

- App icon, drawn by `scripts/make-icon.swift` (a squircle tile with the `>_`
  prompt) and packed into every build; the website and READMEs show it too.
- First launch shows a welcome with the three ways in: Quick Connect (`⌘N`),
  a saved host (`⇧⌘N`, which now exists) and Settings → Import.
- Settings → General → Updates: the version and a "Check for updates" button
  that asks GitHub Releases. Nothing runs in the background; the app connects
  only when you click.
- VoiceOver labels on every toolbar button.
- `SSHAILER_SIGNING_IDENTITY` in `scripts/build-app.sh` selects a Developer ID
  certificate for release builds (ad-hoc stays the default).

### Added (Phase 11)

- `sshail fuzz`: coverage-guided-style mutation fuzzing of every parser (vault
  header and payload, key files, `.ppk`, `ssh_config`, PuTTY registry and hex,
  mnemonic, command guard, redactor, agent messages). About 7,000 damaged
  inputs per second; a crash, a trap or a call over 0.5 s fails the run.
- CI runs the end-to-end self-tests against a local `sshd` on every push
  (`scripts/spike-ssh.sh` with `SPIKE_EXTRA`), including the fuzz run.
- `sshail vault` refuses damaged and junk vault files without crashing and
  times a cold Balanced unlock (budget 1.5 s).
- The A1 self-test checks that every button in the window has a VoiceOver name.

### Fixed

- The redactor missed secrets in names such as `db_password=` (the unit test
  that caught it was failing in CI).

### Fixed (security review)

A review of the whole app found no critical issue; these are the high and
medium findings, all covered by `sshail` self-tests and the A1 self-test.

- SFTP: a file name from the server that contained `..` or was empty could
  point outside the folder that was open. SShailer now uses the last path
  component of every name and refuses `.`, `..` and empty names.
- Vault: a key file name could contain a path. Names must now match
  `[A-Za-z0-9._-]{1,64}`, and the resolved path must stay inside the vault
  folder.
- Port forwards: an empty, `*` or `::` bind address now listens on
  `127.0.0.1` only, as OpenSSH does. `0.0.0.0` still listens on every
  interface, and an imported `ssh_config` bind address follows the same rule.
- Port forwards: a SOCKS5 client that never finished its handshake held a
  tunnel open forever. The handshake now times out after 10 seconds, and a
  listener holds at most 256 tunnels (the SSH side caps forwarded channels
  at 256 too).
- Copilot: "Insert at prompt" typed the first line of a code block, but a
  Windows line ending (`\r\n`) inside that line kept the whole block in one
  piece, and a `\r` would have pressed Return. Inserted text never contains
  a CR or LF. Links in an answer are shown as plain text, so model output
  over untrusted terminal text cannot open a URL.
- Command Guard: rules were anchored to the start of a command, so `sudo -u
  root rm -rf /`, `env X=1 rm -rf ~`, `rm -rf /` inside `$( … )` and
  `rm -r -f /` were not caught. Rules on command words now match anywhere in
  a command segment. New rules: `diskutil eraseDisk`, `wipefs -a`,
  `git checkout -- .`, `git restore .`, `git stash clear`, `DROP USER/VIEW/
  FUNCTION`, `DELETE FROM t` without `WHERE`, `find / … -delete`, `find …
  -exec rm`, `rsync --delete`, `killall -1`, `chown -Rf … /`.
- Paste Guardian: a carriage return in pasted text ran the lines as separate
  commands but was not counted as a line break. CR and `\r\n` now split the
  paste, count as control characters, and a paste that ends in a line break
  is flagged as running at once.
- Password authentication wiped past the end of its private copy of the
  password when the secret contained a NUL byte (the copy is a C string).
  The length now comes from the copy itself.
- Vault: the Argon2id parameters in a vault header were used as they were,
  so a damaged or hostile file could ask for gigabytes of memory. Memory is
  capped at 1 GiB, iterations at 16 and parallelism at 8; anything larger is
  refused as a corrupted file. Lamport clocks wrap instead of trapping.
- SSH keys: a key file larger than 256 KiB is refused before it is read.
- A remote-forward port that is listed twice no longer traps when the menu
  bar extra is built.

## [0.1.0] - 2026-12-19

First public build. Everything is native Swift; the app is about 8 MB and sits
around 40–75 MB of memory with a few tabs open.

### Added

- Terminal tabs over SSH (libssh2 1.11 + OpenSSL 3.6): password,
  keyboard-interactive, public-key and ssh-agent authentication; host key
  fingerprint checking with known_hosts and a trust-on-first-use prompt;
  keep-alive so dead connections are noticed within about 30 seconds.
- Host book: profiles with groups, tags and notes; one connection per host is
  shared by every tab, the SFTP browser and port forwards.
- Passwords and key passphrases saved in the macOS Keychain
  (`com.sshailer.host`, `com.sshailer.key`), never in plain files.
- Keys: generate keys, import OpenSSH, PEM and PuTTY `.ppk` (v2 and v3)
  private keys, fingerprints, and deploy a public key to an open session.
- Portable vault `.ssvlt` for USB drives: hosts and keys in one AES-256-GCM
  file, unlocked with an Argon2id password or a 24-word BIP39 phrase; merges
  copies, keeps tombstones for 30 days, writes atomically with three rolling
  backups, auto-locks when the drive unmounts or the Mac sleeps.
- SFTP browser window: navigate, upload (drag and drop too), download, open,
  rename, chmod and delete.
- Port forwards per host: local (`ssh -L`) and SOCKS5 dynamic (`ssh -D`)
  listeners that reconnect by themselves; copy the rules as `ssh_config` lines.
- Self-tests for every subsystem (`sshail smoke|vault|keys|keychain|forwards`,
  `SShailer --self-test`).

### Not yet

- The AI Copilot panel, the differentiators (Paste Guard, Timeline, Secret
  Masker, Key Health, Host Radar) and importers from other clients.
- Notarized builds: the app is ad-hoc signed, so macOS asks once before the
  first launch.

[0.1.0]: https://github.com/zarigata/zarigata-mac-apps/releases/tag/v0.1.0
