#!/bin/sh
# The graphical session that nexit starts by itself: seatd, the compositor on
# the real screen, and the desktop (nexit-shell) on all of it, as the person at
# the screen and not as root. A picture of the screen is kept.
here=$(cd "$(dirname "$0")" && pwd)
bin=$here/../bin
results=/tmp/nexit-results
failed=0

ok() { echo "ok - $1"; }
not_ok() { echo "not ok - $1"; failed=1; }
check() { # check <what> <command>...
	what=$1; shift
	if "$@" >/dev/null 2>&1; then ok "$what"; else not_ok "$what"; fi
}
until_true() { # until_true <seconds> <command>...
	n=$1; shift
	until "$@" >/dev/null 2>&1; do
		[ "$n" -gt 0 ] || return 1
		n=$((n - 1)); sleep 1
	done
}
pid_of() { launchctl list | awk -v label="$1" '$3 == label && $1 ~ /^[0-9]+$/ { print $1 }'; }
runs() { [ -n "$(pid_of "$1")" ]; }
program() { ps -o comm= -p "$(pid_of "$1")" | grep -qx "$2"; }
owner() { [ "$(ps -o user= -p "$(pid_of "$1")" | tr -d ' ')" = "$2" ]; }

runtime=/var/run/user/$(id -u admin)
export XDG_RUNTIME_DIR="$runtime"
# A picture of one color takes next to nothing when packed.
picture() {
	WAYLAND_DISPLAY=wayland-0 "$bin/wayland-screenshot" "$results/$1.ppm" >"$results/$1.log" 2>&1 &&
		[ "$(gzip -c "$results/$1.ppm" | wc -c)" -gt 100000 ]
}
keep_logs() { cp /var/log/seatd.log /var/log/windowserver.log /var/log/nexit-shell.log "$results/" 2>/dev/null; }
trap keep_logs EXIT

check "launchd runs seatd" until_true 60 runs org.nexit.seatd
check "launchd runs the compositor" until_true 120 program org.nextbsd.WindowServer nexit-compositor
check "launchd runs the desktop" until_true 120 program org.nexit.shell klara
check "the compositor is not root" owner org.nextbsd.WindowServer admin
check "the desktop is not root" owner org.nexit.shell admin
check "the compositor draws on the real screen" grep -q 'Drawing on /dev/ttyv0' /var/log/windowserver.log
check "it has a keyboard and a mouse" [ "$(grep -c 'Input device: ' /var/log/windowserver.log)" -ge 2 ]
check "the desktop is on the screen" until_true 300 picture desktop
check "all of it can be drawn" sh -c "! grep -qE 'Failed to (link|build|create)' /var/log/nexit-shell.log"
check "the kernel leaves it the keyboard" sh -c "! grep -q 'kernel keeps reading' /var/log/windowserver.log"
check "programs can connect to the desktop" [ -S "$runtime/klara-0" ]

WAYLAND_DISPLAY=klara-0 "$bin/wayland-window" >"$results/desktop-window.log" 2>&1 &
window=$!
check "a program shows a window in it" until_true 120 grep -q '^shown' "$results/desktop-window.log"
sleep 5
check "with a picture of it" picture desktop-window
kill "$window"; wait "$window" 2>/dev/null

first=$(pid_of org.nexit.shell)
kill -KILL "$first"
again() { now=$(pid_of org.nexit.shell); [ -n "$now" ] && [ "$now" != "$first" ] && program org.nexit.shell klara; }
check "launchd starts the desktop again after it was killed" until_true 120 again
check "and it is on the screen again" until_true 300 picture desktop-again
[ "$failed" -eq 0 ] || { echo "# logs"; tail -n 30 /var/log/windowserver.log /var/log/nexit-shell.log; }
exit "$failed"
