#!/bin/sh
# loginwindow: the first account, passwords, the lock screen and logging out.
# This script is also the program that it starts, in the place of klara.
results=/tmp/nexit-results
log=$results/login-steps
user=nexit-test

ask() { # ask <verb> [<word>...]; what is answered, without the number
	echo "7 $*" >&3
	IFS= read -r line <&3
	echo "${line#7 }"
}
step() { echo "$1: $2" >>"$log"; }

if [ -n "${NEXIT_LOGIN_FD:-}" ]; then
	state=/tmp/nexit-login-state
	for last; do :; done
	if [ "$last" = --login ]; then
		step "window as" "$(id -un)"
		step "accounts" "$(ask accounts)"
		step "no name" "$(ask create '..%2Fx' X good)"
		step "created" "$(ask create $user '%D0%98%D0%B2%D0%B0%D0%BD%20Test' 'a%20good%25one')"
		step "twice" "$(ask create another Another good)"
		step "then" "$(ask accounts)"
		step "unlock here" "$(ask unlock x)"
		step "root" "$(ask login root '')"
		step "wrong" "$(ask login $user good)"
		step "right" "$(ask login $user 'a%20good%25one')"
		exec sleep 1000
	fi
	step "desktop as" "$(id -un) in $(pwd) with $(id -Gn | tr ' ' '\n' | grep -cx admin) admin, locked ${NEXIT_LOCKED:-0}"
	step "ready" "$(ask ready)"
	if [ ! -e "$state" ]; then
		: >"$state"
		step "login here" "$(ask login $user 'a%20good%25one')"
		step "lock" "$(ask locked)"
		exit 5
	fi
	step "guess" "$(ask unlock good)"
	step "unlocked" "$(ask unlock 'a%20good%25one')"
	step "who" "$(/usr/libexec/consoleuser show | cut -d' ' -f1)"
	rm -f "$state"
	exit 0
fi

daemon=/System/Library/LaunchDaemons/org.nexit.shell.plist
failed=0
saved=$(mktemp -d /tmp/nexit-accounts.XXXXXX)
cp -p /Local/Library/DirectoryServices/*.plist "$saved/"
launchctl unload "$daemon"
: >"$log"; chmod 666 "$log"
rm -f /tmp/nexit-login-state /var/db/loginwindow.last
/usr/libexec/loginwindow /bin/sh "$(cd "$(dirname "$0")" && pwd)/login.sh" &
server=$!
n=90
# The second login window says that the person has logged out.
until [ "$(grep -c '^window as' "$log")" -ge 2 ] || [ "$n" -eq 0 ]; do n=$((n - 1)); sleep 1; done
kill "$server"; wait "$server"
rm -rf "/Local/Users/$user"
cp -p "$saved"/*.plist /Local/Library/DirectoryServices/
rm -rf "$saved" /var/db/loginwindow.last
launchctl load "$daemon"

sed '/^window as/{x;s/^/x/;/xx/{x;q;};x;}' "$log" >"$results/login"
expected="window as: _windowserver
accounts: ok 
no name: error This%20account%20name%20cannot%20be%20used%2E
created: ok
twice: error This%20computer%20has%20accounts%20already%2E
then: ok  nexit%2Dtest %D0%98%D0%B2%D0%B0%D0%BD%20Test
unlock here: error That%20cannot%20be%20done%2E
root: error There%20is%20no%20such%20account%2E
wrong: error The%20password%20is%20wrong%2E
right: ok
desktop as: $user in /Local/Users/$user with 1 admin, locked 0
ready: ok
login here: error That%20cannot%20be%20done%2E
lock: ok
desktop as: $user in /Local/Users/$user with 1 admin, locked 1
ready: ok
guess: error The%20password%20is%20wrong%2E
unlocked: ok
who: $user
window as: _windowserver"
if [ "$(cat "$results/login")" = "$expected" ]; then
	echo "ok - the first account, passwords, the lock screen and logging out"
else
	echo "not ok - loginwindow"; failed=1
	echo "$expected" | diff - "$results/login"
fi
exit "$failed"
