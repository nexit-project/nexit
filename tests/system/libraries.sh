#!/bin/sh
# Where the dynamic linker really takes the libraries of Qt and Wayland from:
# all from /usr/local/lib, and Apple's from /usr/lib/system.
tests=$(cd "$(dirname "$0")/.." && pwd)
qt6=/usr/local/lib/qt6
failed=0

# places <program or library> <pattern of names> <directory they have to come from>
places() {
	list=$(ldd "$1" 2>&1)
	if echo "$list" | grep -q 'not found'; then
		echo "not ok - $1 finds its libraries"; echo "$list" | grep 'not found'; failed=1; return
	fi
	# Plugins name their directory as /usr/local/lib/qt6/plugins/.../../../..
	list=$(echo "$list" | awk -v name="^($2)" '$1 ~ name && $2 == "=>" { print $1, $3 }' |
		while read -r library path; do echo "$library $(realpath "$(dirname "$path")")/${path##*/}"; done)
	wrong=$(echo "$list" | awk -v dir="$3" 'NF && $2 != dir "/" $1')
	if [ -z "$list" ]; then
		echo "not ok - $1 uses $2"; failed=1
	elif [ -n "$wrong" ]; then
		echo "not ok - $1 takes $2 from $3"; echo "$wrong"; failed=1
	else
		echo "ok - $1 takes $(echo "$list" | wc -l | tr -d ' ') libraries ($2) from $3"
	fi
}

wayland='libwayland|libwlroots|libxkbcommon|libinput|libseat|libdrm|libpixman'
places /usr/local/bin/nexit-compositor "$wayland" /usr/local/lib
places "$tests/bin/wayland-window" libQt6 /usr/local/lib
places "$tests/qt/quick" libQt6 /usr/local/lib
for plugin in "$qt6"/plugins/platforms/libqwayland*.so "$qt6"/plugins/wayland-shell-integration/libxdg-shell.so; do
	places "$plugin" libQt6 /usr/local/lib
	places "$plugin" "$wayland" /usr/local/lib
done
places "$tests/qt/dispatch" 'libsystem_|libCoreFoundation' /usr/lib/system
places /sbin/launchd 'libsystem_|liblaunch|libxpc' /usr/lib/system
exit "$failed"
