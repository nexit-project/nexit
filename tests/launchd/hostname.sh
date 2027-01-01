#!/bin/sh
# The name of the computer, as Apple's hostnamed and mDNSResponder give it.
#
# NextBSD's suite has two checks for the same (HOSTNAMED-MDNS and
# HOSTNAMED-BONJOUR-RENAME). NextBSD takes their failures as warnings, since what
# they expect is not always what has to happen; here the rules are checked.
tools=/usr/tests/freebsd-launchd-mach
work=$(mktemp -d) || exit 1
helper=
failed=0
ok() { echo "ok - $*"; }
bad() { echo "not ok - $*"; failed=1; }
stop_helper() { [ -z "$helper" ] || { kill "$helper" 2>/dev/null; wait "$helper" 2>/dev/null; helper=; }; }
clean_up() {
	stop_helper
	"$tools/hostnameprefset" --clear >/dev/null 2>&1
	rm -rf "$work"
}
trap clean_up EXIT

# wait_for <seconds> <command>...
wait_for() {
	left=$1; shift
	until "$@" >/dev/null 2>&1; do
		left=$((left - 1)); [ "$left" -gt 0 ] || return 1
		sleep 1
	done
}
named() { [ "$(hostname)" = "$1" ]; }

[ -n "$(hostname)" ] && ok "the computer has a name ($(hostname))" || bad "the computer has a name"

# A name set by a person comes before all others.
"$tools/hostnameprefset" nexit-test-chosen >/dev/null 2>&1
wait_for 60 named nexit-test-chosen && ok "it takes the name that is set" || bad "it takes the name that is set (it is $(hostname))"
"$tools/hostnameprefset" --clear >/dev/null 2>&1

# Without one, the name that the network has for the address. Apple's hostnamed
# takes it whole, with .local; NextBSD's check is older, and expects it without.
"$tools/hostnamedmdnsset" nexit-test-network >"$work/network" 2>&1 &
helper=$!
wait_for 30 grep -q MDNSSET-READY "$work/network" || bad "the name is announced in the network"
# hostnamed is not told about new names in the network. It looks again when the
# lease changes, so give the lease a name and take it away. (--clear alone writes
# nothing when there is none.) The computer announces a name for its address too,
# and the answer can be that one: then ask again.
look_again() {
	"$tools/hostnamedhcpset" nexit-test-lease && "$tools/hostnamedhcpset" --clear
} >/dev/null 2>&1
for try in 1 2 3 4 5 6; do
	look_again
	wait_for 15 named nexit-test-network.local && break
done
named nexit-test-network.local && ok "without one, it takes the name that the network has for its address" ||
	bad "without one, it takes the name that the network has for its address (it is $(hostname))"
stop_helper

# Two that want the same name settle it: one keeps it and the other is told. Both
# ask at once, so either can win; but never may both have it. When the computer
# loses, it has to call itself <name>-2, which is seen in one of the tries.
renamed=0
settles=1
for try in 1 2 3 4 5 6 7 8; do
	name=nexit-test-twice$try
	"$tools/hostnamedbonjourset" "$name" >"$work/other" 2>"$work/other.errors" &
	helper=$!
	wait_for 30 grep -q BONJOURSET-READY "$work/other" || { bad "another one has the name $name"; settles=0; break; }
	"$tools/hostnameprefset" "$name" >/dev/null 2>&1
	settled() { named "$name-2" || { named "$name" && grep -q "register callback err" "$work/other.errors"; }; }
	if ! wait_for 60 settled; then
		bad "two with the name $name settle it (the computer is $(hostname))"; settles=0; cat "$work/other" "$work/other.errors"
	elif named "$name-2"; then
		renamed=1; ok "the other one keeps $name, the computer becomes $(hostname)"
	else
		echo "# the computer keeps $name, the other one is told"
	fi
	stop_helper
	"$tools/hostnameprefset" --clear >/dev/null 2>&1
	[ "$renamed" = 0 ] && [ "$settles" = 1 ] || break
done
[ "$renamed" = 1 ] || bad "the computer takes another name when its own is taken"
exit "$failed"
