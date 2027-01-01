#!/bin/sh
# Apple's launchd is process 1, its services run and answer, and what they
# replace of FreeBSD is gone.
failed=0
check() { # check <what> <command>...
	what=$1; shift
	if "$@" >/dev/null 2>&1; then echo "ok - $what"; else echo "not ok - $what"; failed=1; fi
}
jobs=$(launchctl list)
echo "$jobs"
running() { echo "$jobs" | awk -v label="$1" '$3 == label && $1 ~ /^[0-9]+$/ { found = 1 } END { exit !found }'; }
apples() { ldd "$1" | grep -q '/usr/lib/system/'; }

check "process 1 is launchd" [ "$(ps -o comm= -p 1)" = launchd ]
for service in com.apple.notifyd com.apple.syslogd com.apple.configd com.apple.kextd \
	com.apple.IPConfiguration com.apple.mDNSResponder com.apple.DiskArbitration \
	com.apple.hostnamed org.nextbsd.PreferencesMonitor org.nextbsd.getty org.nexit.deviced; do
	check "$service runs" running "$service"
done
check "syslogd is Apple's" apples /usr/sbin/syslogd
check "shutdown is Apple's" apples /sbin/shutdown

# The sockets for news about devices belong to launchd, so they stay when deviced does not.
pkill -9 -x deviced
i=0
until pgrep -q -x deviced || [ "$i" -ge 30 ]; do sleep 1; i=$((i + 1)); done
check "launchd starts deviced again after it was killed" pgrep -x deviced
check "its sockets are there" [ -S /var/run/devd.seqpacket.pipe -a -S /var/run/devd.pipe ]

mark="nexit-test-$$"
/usr/tests/freebsd-launchd-mach/test_bsd_logger nexit "$mark"
i=0
until grep -q "$mark" /var/log/system.log 2>/dev/null || [ "$i" -ge 30 ]; do sleep 1; i=$((i + 1)); done
check "a message to syslog arrives in /var/log/system.log" grep -q "$mark" /var/log/system.log
check "configd keeps values" /usr/tests/freebsd-launchd-mach/configtest
check "the network has an address from IPConfiguration" sh -c 'ifconfig | grep -q "inet 10\.0\.2\."'
check "there is a default route" route -n get default
check "a name server is set" grep -q ^nameserver /etc/resolv.conf
check "Directory Services have the group of the administrators" sh -c 'getent group admin | grep -q "^admin:[^:]*:5000:"'
check "the user admin is an administrator" sh -c 'id -Gn admin | grep -qw wheel'
check "nobody can log in as admin before a password is set" [ "$(getent passwd admin | cut -d: -f2)" = "*" ]
# The names are those of FreeBSD's drivers, not of macOS. The same machine as in build/vm.py.
ioreg >/tmp/nexit-results/ioreg.txt
for device in pci vtblk vtnet atkbd; do
	check "IOKit's registry has the device $device" grep -q "+-o $device  <class $device>" /tmp/nexit-results/ioreg.txt
done
check "sw_vers knows the system" sh -c 'sw_vers -productName | grep -qx nexit'

for old in /sbin/init /etc/rc /etc/rc.conf /sbin/devd /sbin/dhclient /usr/sbin/cron /usr/sbin/newsyslog \
	/sbin/resolvconf /sbin/kldload /usr/sbin/freebsd-update; do
	check "FreeBSD's $old is gone" [ ! -e "$old" ]
done
for old in init devd cron dhclient moused; do
	check "no $old runs" sh -c "! pgrep -x $old"
done
check "no zombies" sh -c '! ps -ax -o stat= | grep -q ^Z'
exit "$failed"
