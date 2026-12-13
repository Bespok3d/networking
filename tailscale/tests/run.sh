#!/bin/sh
# Regression tests for src/ts-run, run against fake tailscaled/tailscale stubs (no real binaries,
# no network, no device needed). Exercises the read-key-from-file + start/wait-for-socket/join/stop
# sequence that is the whole reason this wrapper exists; the daemon's own install.templates/
# install.service mechanism is covered by daemon/tests, not re-tested here.
set -e

HERE="$(cd "$(dirname "$0")" && pwd)"
TS_RUN="$HERE/../src/ts-run"
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT

fail() { echo "FAIL: $1" >&2; exit 1; }
# Stand in for the daemon rendering install.templates: write the auth key into the file ts-run reads,
# the same way a fresh install or a reconfigure re-render does.
render_key() { printf '%s\n' "$2" > "$1"; }

# A stub standing in for tailscaled: creates the socket file it was told to listen on, records its
# own pid, and sleeps until killed, so the test can exercise readiness-wait and stop/cleanup.
cat > "$WORK/tailscaled" <<'EOF'
#!/bin/sh
for arg in "$@"; do
  case "$arg" in
    --socket=*) SOCK="${arg#--socket=}" ;;
    --cleanup) echo "cleanup" > "$(dirname "$0")/cleanup-invoked"; exit 0 ;;
  esac
done
echo "$$" > "$(dirname "$0")/tailscaled-pid"
: > "$SOCK"
trap 'rm -f "$SOCK"; exit 0' TERM
while :; do sleep 1; done
EOF
chmod +x "$WORK/tailscaled"

# The CLI stub records calls and simulates connection and access failures. Like the real CLI, it
# reads the key from the file a "file:" value names, and records what it read.
cat > "$WORK/tailscale" <<'EOF'
#!/bin/sh
TEST_DIR="$(dirname "$0")"
record_key_read() {
  case "$1" in
    --auth-key=file:*) cat "${1#--auth-key=file:}" > "$TEST_DIR/tailscale-key-read" ;;
  esac
}
# The socket flag comes first, followed by the command and any subcommand.
case "$2:$3" in
  up:*)
    for arg in "$@"; do record_key_read "$arg"; done
    # Renamed into place, so a test waiting for this record never reads it half written.
    echo "$*" > "$TEST_DIR/tailscale-invoked.writing"
    mv "$TEST_DIR/tailscale-invoked.writing" "$TEST_DIR/tailscale-invoked"
    [ ! -f "$TEST_DIR/tailscale-should-fail" ]
    ;;
  status:*)
    : > "$TEST_DIR/tailscale-status-checked"
    if [ -f "$TEST_DIR/tailscale-offline" ]; then
      printf '%s\n' '{"BackendState": "Starting"}'
    elif [ -f "$TEST_DIR/tailscale-no-certs" ]; then
      printf '%s\n' '{"BackendState": "Running", "CertDomains": null}'
    else
      printf '%s\n' '{"BackendState": "Running",' ' "CertDomains": [' '  "printer.example.ts.net"' ' ]}'
    fi
    ;;
  set:*)
    echo "$*" > "$TEST_DIR/tailscale-set-invoked"
    [ ! -f "$TEST_DIR/tailscale-deny-ssh" ]
    ;;
  serve:status)
    if [ -f "$TEST_DIR/tailscale-port-used" ]; then
      printf '%s\n' '{"TCP": {"443": {"HTTPS": true}}}'
    else
      printf '%s\n' '{}'
    fi
    ;;
  serve:*)
    echo "$*" > "$TEST_DIR/tailscale-serve-invoked"
    trap 'echo "stopped" > "$TEST_DIR/tailscale-serve-stopped"; exit 0' TERM
    while :; do sleep 1; done
    ;;
  *) exit 1 ;;
esac
EOF
chmod +x "$WORK/tailscale"

cp "$TS_RUN" "$WORK/ts-run"
chmod +x "$WORK/ts-run"

wait_for() {
  path="$1"
  tries=0
  while [ ! -e "$path" ]; do
    tries=$((tries + 1))
    [ "$tries" -ge 50 ] && fail "timed out waiting for $path"
    sleep 0.2 2>/dev/null || sleep 1
  done
}

# 1. A malformed auth key (no tskey-auth- prefix) must be rejected before tailscaled ever starts, and
# the refusal must not print it: a mistyped key is still most of a real one, and the service log is
# readable by every user on the printer.
BAD_HOME="$WORK/home-bad"
BAD_KEY="$WORK/key-bad"
render_key "$BAD_KEY" "not-a-real-key"
if "$WORK/ts-run" "$BAD_HOME" "$BAD_KEY" 2>"$WORK/refusal-log"; then
  fail "ts-run accepted a malformed auth key instead of rejecting it"
fi
[ -e "$BAD_HOME" ] && fail "ts-run touched the data dir before validating the auth key"
grep -q 'must start with tskey-auth-' "$WORK/refusal-log" || fail "a malformed auth key was not explained"
grep -q 'not-a-real-key' "$WORK/refusal-log" && fail "ts-run printed the rejected auth key into its log"

# 2. An auth key with embedded whitespace (a plausible copy-paste artifact) must be rejected too,
# again without printing it.
WS_KEY="$WORK/key-ws"
render_key "$WS_KEY" "tskey-auth-has space"
if "$WORK/ts-run" "$WORK/home-whitespace" "$WS_KEY" 2>"$WORK/refusal-log"; then
  fail "ts-run accepted an auth key containing whitespace instead of rejecting it"
fi
grep -q 'tskey-auth-has' "$WORK/refusal-log" && fail "ts-run printed the rejected auth key into its log"

# 2b. A missing key file (an unconfigured or half-installed plugin) must fail with a clear error
# rather than start tailscaled with an empty key.
if "$WORK/ts-run" "$WORK/home-missing" "$WORK/key-does-not-exist" 2>/dev/null; then
  fail "ts-run ran instead of failing on a missing auth key file"
fi

# 3. A well-formed key rendered into its file: tailscaled starts, the socket appears, tailscale up is
# invoked with the right socket and told to read the key FROM THE FILE (the reconfigure-friendly path,
# and the one that keeps the key off every command line), then stopping ts-run tears both down.
HOME_DIR="$WORK/home1"
KEY_FILE="$WORK/authkey"
render_key "$KEY_FILE" "tskey-auth-testonly-000000000000"
"$WORK/ts-run" "$HOME_DIR" "$KEY_FILE" &
RUN_PID=$!

wait_for "$WORK/tailscale-invoked"

grep -q -- "--socket=$HOME_DIR/tailscaled.sock" "$WORK/tailscale-invoked" \
  || fail "tailscale up was not called with the expected socket path"
grep -Fq -- "--auth-key=file:$KEY_FILE " "$WORK/tailscale-invoked" \
  || fail "tailscale up was not pointed at the rendered key file"
grep -q 'tskey-auth-testonly-000000000000' "$WORK/tailscale-invoked" \
  && fail "the auth key was passed on the tailscale command line"
grep -qx 'tskey-auth-testonly-000000000000' "$WORK/tailscale-key-read" \
  || fail "the key file handed to tailscale up does not hold the rendered key"
grep -q -- "--hostname=bespok3d-printer --ssh=false" "$WORK/tailscale-invoked" \
  || fail "the legacy settings must keep the default hostname and SSH off"
[ -f "$WORK/tailscaled-pid" ] || fail "tailscaled was never started"
# ts-run records the join only after `tailscale up` returns, which can land after the stub's own
# record above, so wait for it instead of checking it once.
wait_for "$HOME_DIR/joined"

kill -TERM "$RUN_PID"
wait "$RUN_PID" 2>/dev/null || true

[ -f "$WORK/cleanup-invoked" ] || fail "tailscaled --cleanup was not invoked on stop"
[ -e "$HOME_DIR/tailscaled.sock" ] && fail "tailscaled socket was not removed on stop"

# 3b. Reconfiguring re-renders the settings files and restarts the service. The next start uses
# the rotated key and preserves the configured hostname's case.
rm -f "$WORK/tailscale-invoked" "$WORK/tailscale-key-read" "$WORK/cleanup-invoked" "$WORK/tailscaled-pid"
render_key "$KEY_FILE" "tskey-auth-rotated-111111111111"
printf '%s\n' 'Workshop' > "$WORK/hostname"
"$WORK/ts-run" "$HOME_DIR" "$KEY_FILE" &
RUN_PID=$!
wait_for "$WORK/tailscale-invoked"
kill -TERM "$RUN_PID"
wait "$RUN_PID" 2>/dev/null || true
grep -qx 'tskey-auth-rotated-111111111111' "$WORK/tailscale-key-read" \
  || fail "a re-rendered key file did not take effect on the next start"
grep -Fq -- '--hostname=Workshop --ssh=false' "$WORK/tailscale-invoked" \
  || fail "the configured uppercase hostname did not reach tailscale up"
rm -f "$WORK/hostname"

# 4. A rejected first join (tailscale up exits nonzero on a printer that never joined): under
# `set -e` this must still run cleanup, not leave tailscaled orphaned. This is the failure mode a real
# expired/revoked auth key produces.
rm -f "$WORK/tailscale-invoked" "$WORK/cleanup-invoked" "$WORK/tailscaled-pid"
: > "$WORK/tailscale-should-fail"
REJECT_HOME="$WORK/home-reject"
REJECT_KEY="$WORK/key-reject"
render_key "$REJECT_KEY" "tskey-auth-rejected-000000000000"
if "$WORK/ts-run" "$REJECT_HOME" "$REJECT_KEY" >/dev/null 2>&1; then
  fail "ts-run should have exited nonzero when tailscale up was rejected"
fi
[ -f "$WORK/cleanup-invoked" ] || fail "a rejected join must still run tailscaled --cleanup"
[ -f "$WORK/tailscaled-pid" ] && kill -0 "$(cat "$WORK/tailscaled-pid")" 2>/dev/null \
  && fail "tailscaled was left running after a rejected join"
rm -f "$WORK/tailscale-should-fail"

# 4b. A printer that joined before (HOME_DIR, from test 3) starts with no network yet, the usual case
# at boot before the Wi-Fi associates: tailscale up fails, but tailscaled holds the saved login and
# reconnects on its own, so ts-run must keep it running instead of tearing it down. A later stop
# still runs cleanup.
rm -f "$WORK/tailscale-invoked" "$WORK/cleanup-invoked" "$WORK/tailscaled-pid"
: > "$WORK/tailscale-should-fail"
"$WORK/ts-run" "$HOME_DIR" "$KEY_FILE" 2>/dev/null &
RUN_PID=$!
wait_for "$WORK/tailscale-invoked"
sleep 1
kill -0 "$RUN_PID" 2>/dev/null || fail "ts-run exited on a failed join although this printer had joined before"
kill -0 "$(cat "$WORK/tailscaled-pid")" 2>/dev/null \
  || fail "tailscaled was torn down on a failed join although this printer had joined before"
[ -f "$WORK/cleanup-invoked" ] && fail "cleanup ran on a failed join although this printer had joined before"
kill -TERM "$RUN_PID"
wait "$RUN_PID" 2>/dev/null || true
[ -f "$WORK/cleanup-invoked" ] || fail "tailscaled --cleanup was not invoked on stop after an offline start"
rm -f "$WORK/tailscale-should-fail"

# 5. tailscaled crashing on its own after a successful join (not stopped by us) must still run
# cleanup, the same as the ZeroTier device-verify's own account of stop() vs a self-exit.
rm -f "$WORK/tailscale-invoked" "$WORK/cleanup-invoked" "$WORK/tailscaled-pid"
CRASH_HOME="$WORK/home-crash"
"$WORK/ts-run" "$CRASH_HOME" "$KEY_FILE" &
RUN_PID=$!
wait_for "$WORK/tailscaled-pid"
kill -KILL "$(cat "$WORK/tailscaled-pid")"
wait "$RUN_PID" 2>/dev/null || true
[ -f "$WORK/cleanup-invoked" ] || fail "tailscaled --cleanup was not invoked after tailscaled self-crashed"

# 6. Settings are per printer and apply after a saved login recovers from a slow boot. An SSH
# policy denial must leave the tailnet connected and still allow HTTPS to start.
rm -f "$WORK/tailscale-invoked"
printf '%s\n' 'my.printer' > "$WORK/hostname"
printf '%s\n' 'on' > "$WORK/ssh"
printf '%s\n' 'on' > "$WORK/https"
: > "$WORK/tailscale-should-fail"
: > "$WORK/tailscale-offline"
: > "$WORK/tailscale-deny-ssh"
"$WORK/ts-run" "$HOME_DIR" "$KEY_FILE" 2>"$WORK/access-log" &
RUN_PID=$!
wait_for "$WORK/tailscale-status-checked"
grep -Fq -- '--hostname=my.printer --ssh=false' "$WORK/tailscale-invoked" \
  || fail "the configured dotted hostname did not reach tailscale up"
[ ! -e "$WORK/tailscale-set-invoked" ] || fail "SSH was configured before Tailscale connected"
[ ! -e "$WORK/tailscale-serve-invoked" ] || fail "HTTPS was configured before Tailscale connected"
rm -f "$WORK/tailscale-offline"
wait_for "$WORK/tailscale-serve-invoked"
grep -qx -- "--socket=$HOME_DIR/tailscaled.sock set --ssh" "$WORK/tailscale-set-invoked" \
  || fail "the SSH toggle did not configure the plugin's tailscaled"
grep -q 'could not enable Tailscale SSH' "$WORK/access-log" || fail "SSH policy denial was not logged"
grep -qx -- "--socket=$HOME_DIR/tailscaled.sock serve --https=443 http://127.0.0.1:80" \
  "$WORK/tailscale-serve-invoked" || fail "HTTPS did not start a foreground proxy to the web interface"
kill -TERM "$RUN_PID"
wait "$RUN_PID"
wait_for "$WORK/tailscale-serve-stopped"
rm -f "$WORK/tailscale-should-fail" "$WORK/tailscale-deny-ssh" "$WORK/tailscale-serve-invoked"

# 7. Reapplying with both features disabled must stop publishing the plugin's HTTPS route and
# clear the SSH preference. A malformed hostname falls back without losing the connection.
rm -f "$WORK/tailscale-invoked" "$WORK/tailscale-set-invoked" "$WORK/tailscale-status-checked"
printf '%s\n' 'invalid..example' > "$WORK/hostname"
printf '%s\n' 'off' > "$WORK/ssh"
printf '%s\n' 'off' > "$WORK/https"
"$WORK/ts-run" "$HOME_DIR" "$KEY_FILE" 2>"$WORK/access-log" &
RUN_PID=$!
wait_for "$WORK/tailscale-invoked"
grep -q -- "--hostname=bespok3d-printer --ssh=false" "$WORK/tailscale-invoked" \
  || fail "turning off SSH or falling back from a malformed hostname failed"
kill -TERM "$RUN_PID"
wait "$RUN_PID"
[ ! -e "$WORK/tailscale-status-checked" ] || fail "turned-off settings still started the access worker"

# 8. A missing certificate setting or an existing Serve/Funnel listener prevents HTTPS without
# making the Tailscale service unavailable.
printf '%s\n' 'on' > "$WORK/https"
for HTTPS_BLOCKER in no-certs port-used; do
  : > "$WORK/tailscale-$HTTPS_BLOCKER"
  "$WORK/ts-run" "$HOME_DIR" "$KEY_FILE" 2>"$WORK/access-log" &
  RUN_PID=$!
  case "$HTTPS_BLOCKER" in
    no-certs) EXPECTED_LOG='HTTPS requires MagicDNS and HTTPS certificates' ;;
    port-used) EXPECTED_LOG='port 443 is already configured' ;;
  esac
  TRIES=0
  until grep -q -- "$EXPECTED_LOG" "$WORK/access-log"; do
    TRIES=$((TRIES + 1))
    [ "$TRIES" -lt 50 ] || fail "HTTPS did not report $HTTPS_BLOCKER"
    sleep 0.2
  done
  kill -0 "$RUN_PID" || fail "an HTTPS setup failure stopped the Tailscale service"
  [ ! -e "$WORK/tailscale-serve-invoked" ] || fail "HTTPS started with $HTTPS_BLOCKER"
  kill -TERM "$RUN_PID"
  wait "$RUN_PID"
  rm -f "$WORK/tailscale-$HTTPS_BLOCKER"
done

echo "All ts-run tests passed."
