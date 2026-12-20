#!/bin/bash
# Integration check: run a throwaway non-root sshd and exercise SSHCore end to end — handshake,
# host-key verify, public-key + agent auth, exec, PTY, multiplexed channels, SFTP, direct-tcpip,
# known_hosts, negative cases (plan Appendix A, A3/A4). CI runs it after the unit tests.
#
# Needs no admin rights and never touches ~/.ssh.
# Env: SPIKE_DIR (fixture directory), SPIKE_PORT (2222), SPIKE_CONFIG (release),
#      SPIKE_BIN (use this sshail instead of building one),
#      SPIKE_EXTRA (more `sshail` subcommands to run against the same sshd, space separated).
set -euo pipefail
cd "$(dirname "$0")/.."

WORK="${SPIKE_DIR:-$HOME/.cache/sshailer-spike}"
PORT="${SPIKE_PORT:-2222}"
CONFIG="${SPIKE_CONFIG:-release}"
mkdir -p "$WORK"
USER_NAME="$(id -un)"

echo "==> provisioning keys in $WORK"
rm -f "$WORK/host_key" "$WORK/host_key.pub" "$WORK/client_key" "$WORK/client_key.pub" "$WORK/known_hosts"
ssh-keygen -q -t ed25519 -N '' -C spike-host -f "$WORK/host_key"
ssh-keygen -q -t ed25519 -N '' -C spike-client -f "$WORK/client_key"
cp "$WORK/client_key.pub" "$WORK/authorized_keys"
FINGERPRINT="$(ssh-keygen -lf "$WORK/host_key.pub" | awk '{print $2}')"

cat > "$WORK/sshd_config" <<EOF
Port $PORT
ListenAddress 127.0.0.1
HostKey $WORK/host_key
PidFile $WORK/sshd.pid
AuthorizedKeysFile $WORK/authorized_keys
PasswordAuthentication no
KbdInteractiveAuthentication no
PubkeyAuthentication yes
UsePAM no
StrictModes no
Subsystem sftp internal-sftp
PerSourcePenalties no
AcceptEnv SSHAILER
LogLevel VERBOSE
EOF

echo "==> starting sshd on 127.0.0.1:$PORT (pid file $WORK/sshd.pid)"
/usr/sbin/sshd -D -f "$WORK/sshd_config" -E "$WORK/sshd.log" &
SSHD_PID=$!
cleanup() { kill "$SSHD_PID" 2>/dev/null || true; [ -n "${SSH_AGENT_PID:-}" ] && ssh-agent -k >/dev/null 2>&1 || true; }
trap cleanup EXIT
# Wait for the "Server listening" line instead of probing the port (a probe with no
# auth attempt counts against sshd's per-source limits).
for _ in $(seq 1 50); do grep -q "Server listening" "$WORK/sshd.log" 2>/dev/null && break; sleep 0.1; done
grep -q "Server listening" "$WORK/sshd.log" || { echo "sshd did not start:"; cat "$WORK/sshd.log"; exit 1; }

echo "==> starting a private ssh-agent with the client key (for the .agent auth path)"
eval "$(ssh-agent -s)" >/dev/null
ssh-add -q "$WORK/client_key"

BIN="${SPIKE_BIN:-.build/$CONFIG/sshail}"
if [ -z "${SPIKE_BIN:-}" ]; then
  echo "==> building sshail ($CONFIG)"
  swift build -c "$CONFIG" --product sshail 2>&1 | grep -E "error:|warning:|complete" || true
fi

echo "==> running smoke checks"
set +e
SPIKE_PORT="$PORT" SPIKE_USER="$USER_NAME" SPIKE_KEY="$WORK/client_key" SPIKE_FINGERPRINT="$FINGERPRINT" SPIKE_DIR="$WORK" \
  SPIKE_VAULT_DIR="$WORK/vault-scratch" "$BIN" smoke
STATUS=$?
for extra in ${SPIKE_EXTRA:-}; do
  echo "==> sshail $extra"
  SPIKE_PORT="$PORT" SPIKE_USER="$USER_NAME" SPIKE_KEY="$WORK/client_key" SPIKE_FINGERPRINT="$FINGERPRINT" SPIKE_DIR="$WORK" \
    SPIKE_VAULT_DIR="$WORK/vault-scratch" "$BIN" "$extra" || STATUS=1
done
set -e
echo "==> sshd log tail:"; tail -5 "$WORK/sshd.log" | sed 's/^/    /'
exit $STATUS
