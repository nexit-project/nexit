#!/bin/sh
# The base system: our kernel, the file system, processes and services.
failed=0
check() { # check <what> <command>...
	what=$1; shift
	if "$@" >/dev/null 2>&1; then echo "ok - $what"; else echo "not ok - $what"; failed=1; fi
}
uname -a
check "the kernel is NEXIT" [ "$(uname -i)" = NEXIT ]
check "it has Mach" sysctl -n mach.syscall.mach_reply_port
check "the kernel and the base system are of one version ($(uname -K))" [ "$(uname -K)" = "$(uname -U)" ]
check "the root file system is ours" sh -c 'mount | grep -q "^/dev/ufs/nexit on / "'
check "it can be written to" sh -c 'echo nexit >/root/.test && rm /root/.test'
check "passwd keeps its setuid bit" [ -u /usr/bin/passwd ]
check "root's files belong to root" [ "$(stat -f %Su:%Sg /etc/master.passwd)" = root:wheel ]
check "accounts are found" id daemon
check "the loopback interface is up" ping -c 1 -t 5 127.0.0.1
check "libraries are found without a list of directories" [ ! -e /var/run/ld-elf.so.hints ]
check "there are no unknown libraries" sh -c '! ldd /usr/local/bin/nexit-compositor | grep -q "not found"'
exit "$failed"
