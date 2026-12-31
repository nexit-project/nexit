#!/bin/sh
# The compositor without a screen (headless, drawing on the processor): it
# starts, shows a Qt window at the top left, and stops when told to. A picture
# of its screen is checked and kept.
here=$(cd "$(dirname "$0")" && pwd)
bin=$here/../bin
results=/tmp/nexit-results
XDG_RUNTIME_DIR=$(mktemp -d /tmp/nexit-wayland.XXXXXX)
export XDG_RUNTIME_DIR
log=$results/compositor.log
failed=0

ok() { echo "ok - $1"; }
not_ok() { echo "not ok - $1"; failed=1; }
# Waits until file $1 contains $2, for at most $3 seconds.
wait_for() {
	n=0
	until grep -q "$2" "$1" 2>/dev/null; do
		[ "$n" -lt "$3" ] || return 1
		n=$((n + 1)); sleep 1
	done
}
finish() {
	[ -z "${window:-}" ] || kill "$window" 2>/dev/null
	[ -z "${compositor:-}" ] || kill "$compositor" 2>/dev/null
}
trap finish EXIT

WLR_BACKENDS=headless WLR_HEADLESS_OUTPUTS=1 WLR_RENDERER=pixman \
	/usr/local/bin/nexit-compositor >"$log" 2>&1 &
compositor=$!
if wait_for "$log" 'Running on WAYLAND_DISPLAY=' 60; then
	ok "the compositor starts"
else
	not_ok "the compositor starts"; cat "$log"; exit 1
fi
WAYLAND_DISPLAY=$(sed -n 's/.*WAYLAND_DISPLAY=//p' "$log" | head -n 1)
export WAYLAND_DISPLAY

echo "# the empty screen"
"$bin/wayland-screenshot" "$results/empty.ppm" 640,360=171a24 || failed=1

echo "# with a Qt window"
"$bin/wayland-window" >"$results/window.log" 2>&1 &
window=$!
if wait_for "$results/window.log" '^shown' 90; then
	ok "a Qt window is shown"
else
	not_ok "a Qt window is shown"; cat "$results/window.log" "$log"; exit 1
fi
"$bin/wayland-screenshot" "$results/window.ppm" 20,20=c02040 380,280=c02040 1000,600=171a24 || failed=1

kill "$window"; wait "$window" 2>/dev/null; window=
kill -0 "$compositor" 2>/dev/null && ok "the compositor outlives the window" || not_ok "the compositor outlives the window"
sleep 1
"$bin/wayland-screenshot" "$results/closed.ppm" 20,20=171a24 || failed=1

kill -TERM "$compositor"; wait "$compositor"; status=$?; compositor=
[ "$status" -eq 0 ] && ok "it stops cleanly" || not_ok "it stops cleanly (status $status)"
exit "$failed"
