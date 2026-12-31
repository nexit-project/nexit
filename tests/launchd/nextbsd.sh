#!/bin/sh
# NextBSD's own tests of the running system, unchanged: Mach, launchd, configd,
# notifyd, syslogd, the network, disks, accounts, host names. It prints a line
# <NAME>-OK, <NAME>-FAIL or <NAME>-SKIP for each; all of it goes to the results.
log=/tmp/nexit-results/nextbsd.log
sh /usr/tests/freebsd-launchd-mach/run.sh >"$log" 2>&1
status=$?
grep -E '^[A-Z][A-Z0-9-]*-(OK|FAIL|SKIP)' "$log" | cut -c1-300 |
	sed -E -e 's/^([A-Z0-9-]*-OK)/ok - \1/' -e 's/^([A-Z0-9-]*-FAIL)/not ok - \1/' -e 's/^([A-Z0-9-]*-SKIP)/# \1/'
grep '^NEXTBSD-TEST-SUMMARY' "$log" || { echo "not ok - it stopped before its end"; tail -n 20 "$log"; exit 1; }
exit "$status"
