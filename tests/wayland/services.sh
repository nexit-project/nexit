#!/bin/sh
# The compositor as a service of launchd, on the kernel's own input devices:
# launchd starts seatd and the compositor, seatd opens the devices for it, and
# launchd starts the compositor again when it dies. The two jobs exist only
# while the test runs; nexit's own session stops for that long. Without a screen, which needs a graphics driver.
here=$(cd "$(dirname "$0")" && pwd)
bin=$here/../bin
results=/tmp/nexit-results
dir=$(mktemp -d /tmp/nexit-session.XXXXXX)
log=$results/session.log
export XDG_RUNTIME_DIR="$dir"
failed=0

ok() { echo "ok - $1"; }
not_ok() { echo "not ok - $1"; failed=1; }
check() { # check <what> <command>...
	what=$1; shift
	if "$@" >/dev/null 2>&1; then ok "$what"; else not_ok "$what"; fi
}
# until_true <seconds> <command>...
until_true() {
	n=$1; shift
	until "$@" >/dev/null 2>&1; do
		[ "$n" -gt 0 ] || return 1
		n=$((n - 1)); sleep 1
	done
}
# The process of a job; nothing when it does not run.
pid_of() { launchctl list | awk -v label="$1" '$3 == label && $1 ~ /^[0-9]+$/ { print $1 }'; }
runs() { [ -n "$(pid_of "$1")" ]; }
runs_not() { ! runs "$1"; }
# job <label> <environment as "KEY=value ..."> <program> [<argument>...]
job() {
	label=$1 environment=$2; shift 2
	{
		echo '<?xml version="1.0" encoding="UTF-8"?>'
		echo '<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">'
		echo "<plist version=\"1.0\"><dict><key>Label</key><string>$label</string><key>ProgramArguments</key><array>"
		for argument; do echo "<string>$argument</string>"; done
		echo '</array><key>EnvironmentVariables</key><dict>'
		for pair in $environment; do echo "<key>${pair%%=*}</key><string>${pair#*=}</string>"; done
		echo '</dict><key>RunAtLoad</key><true/><key>KeepAlive</key><true/><key>ThrottleInterval</key><integer>1</integer>'
		echo "<key>StandardOutPath</key><string>$log</string><key>StandardErrorPath</key><string>$log</string></dict></plist>"
	} >"$dir/$label.plist"
	chmod 644 "$dir/$label.plist"
}
seatd=org.nexit.test.seatd
compositor=org.nexit.test.compositor
daemons=/System/Library/LaunchDaemons
session="org.nexit.shell org.nextbsd.WindowServer org.nexit.seatd"
finish() {
	launchctl unload "$dir/$compositor.plist" 2>/dev/null
	launchctl unload "$dir/$seatd.plist" 2>/dev/null
	until_true 30 runs_not $seatd
	rm -rf "$dir"
	for own in org.nexit.seatd org.nextbsd.WindowServer org.nexit.shell; do launchctl load "$daemons/$own.plist"; done
}
trap finish EXIT
: >"$log"
for own in $session; do
	launchctl unload "$daemons/$own.plist"
	check "$own stops" until_true 30 runs_not "$own"
done
rm -f /var/run/seatd.sock

# nexit, like NextBSD, has one console and no others to switch to, so seatd does
# not have to watch for that.
job $seatd "SEATD_VTBOUND=0" /usr/local/bin/seatd -g wheel
launchctl load "$dir/$seatd.plist"
if until_true 30 test -S /var/run/seatd.sock && until_true 10 runs $seatd; then
	ok "launchd starts seatd"
else
	not_ok "launchd starts seatd"; cat "$log"; exit 1
fi
set -- /dev/input/event*
check "the kernel has input devices" [ -c "$1" ]
LIBSEAT_BACKEND=seatd "$bin/wayland-seat" "$1" || failed=1

job $compositor "XDG_RUNTIME_DIR=$dir LIBSEAT_BACKEND=seatd WLR_BACKENDS=headless,libinput WLR_HEADLESS_OUTPUTS=1 WLR_RENDERER=pixman" \
	/usr/local/bin/nexit-compositor
launchctl load "$dir/$compositor.plist"
if until_true 60 grep -q 'Running on WAYLAND_DISPLAY=' "$log"; then
	ok "launchd starts the compositor"
else
	not_ok "launchd starts the compositor"; cat "$log"; exit 1
fi
WAYLAND_DISPLAY=$(sed -n 's/.*WAYLAND_DISPLAY=//p' "$log" | head -n 1)
export WAYLAND_DISPLAY
first=$(pid_of $compositor)
check "the compositor got the input devices from seatd" sh -c "procstat -f $first | grep -q input/event"
echo "# a program that also uses notifyd"
"$bin/wayland-services" || failed=1

# Programs come and go; the compositor must keep nothing of them.
files() { procstat -f "$first" | wc -l | tr -d ' '; }
"$bin/wayland-screenshot" >/dev/null; sleep 1
before=$(files)
n=0
while [ "$n" -lt 30 ]; do "$bin/wayland-screenshot" >/dev/null || failed=1; n=$((n + 1)); done
"$bin/wayland-window" >"$results/session-window.log" 2>&1 &
window=$!
check "a Qt window is shown" until_true 90 grep -q '^shown' "$results/session-window.log"
kill -KILL "$window"; wait "$window" 2>/dev/null
same_files() { [ "$(files)" -le "$before" ]; }
if until_true 10 same_files; then ok "no open files are left of 31 programs"
else not_ok "no open files are left of 31 programs ($before before, $(files) now)"; fi
check "it is still the same compositor" [ "$(pid_of $compositor)" = "$first" ]

kill -KILL "$first"
again() { now=$(pid_of $compositor); [ -n "$now" ] && [ "$now" != "$first" ] && [ "$(grep -c 'Running on WAYLAND_DISPLAY=' "$log")" -ge 2 ]; }
check "launchd starts it again after it was killed" until_true 60 again
check "with the same name for programs" \
	[ "$(sed -n 's/.*WAYLAND_DISPLAY=//p' "$log" | tail -n 1)" = "$WAYLAND_DISPLAY" ]
check "and programs can connect again" "$bin/wayland-screenshot"

launchctl unload "$dir/$compositor.plist"
check "launchd stops it" until_true 30 runs_not $compositor
check "its socket is gone" [ ! -e "$dir/$WAYLAND_DISPLAY" ]
launchctl unload "$dir/$seatd.plist"
check "launchd stops seatd" until_true 30 runs_not $seatd
[ "$failed" -eq 0 ] || { echo "# log of both"; tail -n 60 "$log"; }
exit "$failed"
