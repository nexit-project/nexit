#!/bin/sh
# Runs the tests inside nexit: every program in the subdirectories, in the order
# of the layers. A program passes when it exits 0. The last line is the summary
# that build/vm.py looks for. With arguments, only those groups run.
dir=$(cd "$(dirname "$0")" && pwd)
results=/tmp/nexit-results
rm -rf /tmp/nexit-results
mkdir -p "$results"
passed=0
failed=0
failed_names=

for group in ${*:-system kernel mach apple launchd qt wayland shell}; do
	for t in "$dir/$group"/*; do
		[ -f "$t" ] && [ -x "$t" ] || continue
		name=$group/$(basename "$t")
		echo "--- $name"
		# NextBSD's tests wait for many things, one after the other.
		limit=600
		[ "$name" != launchd/nextbsd.sh ] || limit=5400
		if timeout -k 10 "$limit" "$t" 2>&1; then
			echo "PASS $name"
			passed=$((passed + 1))
		else
			echo "FAIL $name (exit status $?)"
			failed=$((failed + 1))
			failed_names="$failed_names $name"
		fi
	done
done 2>&1

[ "$failed" -eq 0 ] || echo "failed:$failed_names"
echo "nexit-tests: $passed passed, $failed failed"
[ "$failed" -eq 0 ]
