#!/usr/bin/env bash
# Launch smoke test for the Linux app (make smoke; CI runs it): starts the
# built app with an isolated GLASSMUX_HOME and an empty Ghostty config, and
# checks that it answers on its socket, that a terminal runs a shell
# (which writes a file through `glassmux send`), that frames are
# presented, and that GTK logs no criticals.
#
# Without a display (CI) it runs under Xvfb with Mesa's software renderer
# (llvmpipe), and without a session bus under dbus-run-session.
set -euo pipefail

root=$(cd "$(dirname "$0")/.." && pwd)
bin=$root/.build/debug

# A private session bus has no accessibility service; GTK would warn.
if [[ -z ${DBUS_SESSION_BUS_ADDRESS:-} ]] && command -v dbus-run-session >/dev/null; then
  GTK_A11Y=none exec dbus-run-session -- "$0" "$@"
fi

tmp=$(mktemp -d)
app=
xvfb=
# Stopping the app reports its SIGTERM status; that's not the test's.
cleanup() {
  if [[ -n $app ]]; then kill "$app" 2>/dev/null || true; wait "$app" 2>/dev/null || true; fi
  if [[ -n $xvfb ]]; then kill "$xvfb" 2>/dev/null || true; fi
  rm -rf "$tmp"
}
trap cleanup EXIT
fail() {
  echo "✗ smoke test: $1"
  echo "--- app log"
  cat "$tmp/app.log" 2>/dev/null || true
  exit 1
}

if [[ -z ${DISPLAY:-} && -z ${WAYLAND_DISPLAY:-} ]]; then
  command -v Xvfb >/dev/null || fail "no display and no Xvfb (apt install xvfb)"
  Xvfb :97 -screen 0 1280x800x24 -nolisten tcp >"$tmp/xvfb.log" 2>&1 &
  xvfb=$!
  export DISPLAY=:97 GDK_BACKEND=x11 LIBGL_ALWAYS_SOFTWARE=1
  for _ in $(seq 50); do [[ -e /tmp/.X11-unix/X97 ]] && break; sleep 0.1; done
fi

export GLASSMUX_HOME=$tmp/home GLASSMUX_SOCKET=$tmp/gmx.sock XDG_CONFIG_HOME=$tmp/config
cli=$bin/glassmux
"$bin/GlassmuxLinux" >"$tmp/app.log" 2>&1 &
app=$!

for _ in $(seq 100); do
  "$cli" ping >/dev/null 2>&1 && break
  kill -0 "$app" 2>/dev/null || fail "the app exited"
  sleep 0.2
done
"$cli" ping >/dev/null 2>&1 || fail "no answer on the socket"
"$cli" ls | grep -q shell || fail "no shell workspace in glassmux ls"

# The shell may still be starting: retry until it has run the command.
for _ in $(seq 50); do
  "$cli" send shell "echo ok > $tmp/ok" >/dev/null 2>&1 || true
  [[ -s $tmp/ok ]] && break
  sleep 0.2
done
[[ $(cat "$tmp/ok" 2>/dev/null) == ok ]] || fail "the terminal's shell didn't run what was sent"

grep -q "presenting .* frames" "$tmp/app.log" || fail "no frames presented"
if grep -E "CRITICAL|Gtk-WARNING" "$tmp/app.log"; then fail "GTK complained"; fi
echo "✓ smoke test passed ($(grep -o 'presenting [A-Z-]* frames' "$tmp/app.log" | head -1))"
