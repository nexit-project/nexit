#!/bin/sh
# Where Qt, Wayland, the projects they consist of and all they depend on really
# are, as paths. First every project in the list `places`; then every library
# that any program, library or plugin of them needs, down to the last one, as
# the dynamic linker finds it. The table is kept with the results as paths.txt.
tests=$(cd "$(dirname "$0")/.." && pwd)
results=/tmp/nexit-results
table=$results/paths.txt
work=$(mktemp -d) || exit 1
trap 'rm -rf "$work"' EXIT
mkdir -p "$results"
failed=0
bad() { echo "not ok - $*"; failed=1; }

echo "PROJECTS" >"$table"
project=
: >"$work/starts"
while read -r first rest; do
	case $first in
	'' | '#'*) continue ;;
	'['*) project=${first#\[}; project=${project%\]}; continue ;;
	only)
		directory=${rest%% *}
		set -f
		for pattern in ${rest#* }; do
			find -x / -path /tmp -prune -o -name "$pattern" ! -type d -print
		done | grep -v "^$directory/[^/]*$" >"$work/copies"
		set +f
		if [ -s "$work/copies" ]; then bad "libraries that should only be in $directory:"; cat "$work/copies"
		else echo "ok - there is one copy of each library, in $directory"; fi
		continue ;;
	in)
		file=${rest%% *} text=${rest#* }
		if grep -q "$text" "$file" 2>/dev/null; then
			echo "ok - $project: inside $file"; printf '%-20s inside %s\n' "$project" "$file" >>"$table"
		else bad "$project: not inside $file"; fi
		continue ;;
	esac
	found=0
	for path in $first; do # with the * of the list
		[ -e "$path" ] || continue
		found=1
		real=$(realpath "$path")
		[ "$real" = "$path" ] || real="$path -> $real"
		echo "ok - $project: $real"
		printf '%-20s %s\n' "$project" "$real" >>"$table"
		echo "$path" >>"$work/starts"
	done
	[ "$found" = 1 ] || bad "$project: $first is missing"
done <"$tests/places"

# Everything that belongs to them, also what is not in the list.
{
	cat "$work/starts"
	find /usr/local/lib -maxdepth 1 -name 'libQt6*.so.6'
	find /usr/local/lib/qt6 /usr/local/lib/gbm -name '*.so'
} | sort -u | while read -r f; do
	case $(head -c 4 "$f" | tail -c 3) in ELF) echo "$f" ;; esac
done >"$work/programs"

# <user>: / <name> => <path> (<address>), for many files in each run of ldd.
xargs -n 20 ldd <"$work/programs" >"$work/ldd" 2>"$work/errors"
awk '/^[^ \t].*:$/ { user = substr($0, 1, length($0) - 1); next }
	/=> not found/ { print $1, "-", user; next }
	$2 == "=>" { print $1, $3, user }' "$work/ldd" | sort -u >"$work/uses"
count=$(wc -l <"$work/programs" | tr -d ' ')
followed=$(grep -c '^[^[:space:]].*:$' "$work/ldd")
if [ "$count" -gt 0 ] && [ "$followed" = "$count" ]; then
	echo "ok - the libraries of $count programs, libraries and plugins were followed"
else
	bad "ldd read $followed of $count files"; head -n 20 "$work/errors"
fi

awk '$2 == "-" { print $1 ", needed by " $3 }' "$work/uses" >"$work/missing"
if [ -s "$work/missing" ]; then bad "libraries are missing:"; cat "$work/missing"
else echo "ok - none of their libraries is missing"; fi

# Plugins name their directory as /usr/local/lib/qt6/plugins/.../../../.., so the
# directories are resolved first.
awk '$2 != "-" { print $1, $2 }' "$work/uses" | sort -u | while read -r name path; do
	echo "$name $(realpath "$(dirname "$path")")/${path##*/}"
done | sort -u >"$work/libraries"
awk '$2 !~ "^/(lib|usr/lib|usr/lib/system|usr/local/lib|usr/local/llvm[0-9]+/lib)/[^/]*$"' "$work/libraries" >"$work/elsewhere"
if [ -s "$work/elsewhere" ]; then bad "libraries come from other directories:"; cat "$work/elsewhere"
else echo "ok - all of them are in /lib, /usr/lib, /usr/lib/system, /usr/local/lib or that of LLVM"; fi

awk '{ paths[$1] = paths[$1] " " $2; n[$1]++ } END { for (l in n) if (n[l] > 1) print l ":" paths[l] }' \
	"$work/libraries" >"$work/twice"
if [ -s "$work/twice" ]; then bad "programs use different copies of the same library:"; cat "$work/twice"
else echo "ok - all programs use the same copy of each library"; fi

{ echo; echo "DEPENDENCIES"; } >>"$table"
while read -r name path; do
	printf '%-36s %s\n' "$name" "$(realpath "$path")"
done <"$work/libraries" | tee -a "$table" | sed 's/^/# /'
echo "# $(wc -l <"$work/libraries" | tr -d ' ') libraries; the table is $table"
exit "$failed"
