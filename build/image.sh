#!/bin/sh
# Puts everything that was built into one disk image, BUILD_DIR/nexit.raw, that
# boots with UEFI. Usually run through CMake, see CMakeLists.txt.
#
# Layers, later ones over earlier ones:
#   the base system and the kernel   nexit-core (build/world.sh)
#   Apple's system layer             nexit-core (build/apple.sh)
#   nexit's own services             nexit-core/services
#   sudo and zsh                     nexit-core (build/contrib.sh)
#   libraries that are packages      the sysroot of nexit-qt
#   Qt                               nexit-qt
#   the compositor                   nexit-wayland
#   the desktop                      nexit-shell
#   Skal and Klara Files             nexit-apps
#   the tests                        tests/
#
# Apple's launchd is process 1, and what Apple's layer has replaces FreeBSD's: a
# file of the same name, its other names (hard links), and the parts listed in
# nexit-core/system/replaced. BUILD_DIR/replaced lists what was left out.
set -eu

repo=$(cd "$(dirname "$0")/.." && pwd)

: "${LLVM:=21}" "${LLVM_BIN:=/usr/lib/llvm-$LLVM/bin}"
: "${KERNCONF:=NEXIT}" "${TARGET:=amd64}" "${TARGET_ARCH:=amd64}"
: "${KERNEL_BUILD_DIR:=$HOME/nexit-build/kernel}"
: "${OS_BUILD_DIR:=$HOME/nexit-os-build}"
: "${QT_BUILD_DIR:=$HOME/nexit-qt-build}" "${WAYLAND_BUILD_DIR:=$HOME/nexit-wayland-build}"
: "${SHELL_BUILD_DIR:=$HOME/nexit-shell-build}" "${APPS_BUILD_DIR:=$HOME/nexit-apps-build}"
: "${BUILD_DIR:=$OS_BUILD_DIR/image}"

tree=$KERNEL_BUILD_DIR/obj$KERNEL_BUILD_DIR/src/$TARGET.$TARGET_ARCH
kernel=$tree/sys/$KERNCONF/kernel
hosttools=$tree/tmp/legacy/bin
world=$OS_BUILD_DIR/world/root
apple=$OS_BUILD_DIR/apple/root
services=$OS_BUILD_DIR/services/root
contrib=$OS_BUILD_DIR/contrib/root
tests=$OS_BUILD_DIR/tests/out
system=$repo/nexit-core/system
nextbsd=$repo/nexit-core/lib/nextbsd-userland
root=$BUILD_DIR/root
packages_url=https://pkg.freebsd.org/FreeBSD:15:amd64/latest

export MTOOLS_SKIP_CHECK=1

say() { printf '==> %s\n' "$*"; }
die() { printf 'error: %s\n' "$*" >&2; exit 1; }

check() {
	for tool in python3 rsync mkfs.fat mmd mcopy; do
		command -v "$tool" >/dev/null || die "$tool is missing; run: sudo apt install python3 rsync dosfstools mtools"
	done
	[ -f "$kernel" ] || die "there is no kernel $KERNCONF; build the target kernel"
	[ -f "$world/METALOG" ] || die "there is no base system; build the target world"
	[ -d "$apple/usr/lib/system" ] || die "Apple's system layer is not there; build the target apple"
	[ -x "$services/usr/libexec/deviced" ] || die "nexit's services are not there; build the target services"
	[ -x "$contrib/usr/bin/sudo" ] || die "sudo and zsh are not there; build the target contrib"
	[ -d "$QT_BUILD_DIR/nexit/usr/local/lib" ] || die "Qt is not there; build the target qt"
	[ -x "$WAYLAND_BUILD_DIR/nexit/usr/local/bin/nexit-compositor" ] || die "the compositor is not there; build the target wayland"
	[ -x "$SHELL_BUILD_DIR/nexit/usr/local/bin/klara" ] || die "the desktop is not there; build the target shell"
	[ -x "$APPS_BUILD_DIR/nexit/usr/local/bin/klara-files" ] || die "the programs are not there; build the target apps"
	[ -f "$tests/run.sh" ] || die "the tests are not there; build the target tests"
	for tool in makefs mkimg; do
		[ -x "$hosttools/$tool" ] || die "$hosttools/$tool is missing; build the target world"
	done
}

# Copies $1/usr/local over the tree, without what is only for compiling.
add_local() {
	rsync -a --exclude='/include' --exclude='*.a' --exclude='*.prl' --exclude='*.la' \
		--exclude='/lib/cmake' --exclude='/lib/qt6/mkspecs' --exclude='/lib/qt6/metatypes' \
		--exclude='pkgconfig' --exclude='/share/doc' --exclude='/share/man' \
		--exclude='/share/gir-1.0' --exclude='/share/locale' --exclude='/share/examples' \
		"$1/usr/local/" "$root/usr/local/"
}

# What to leave out of the base system, as patterns for rsync.
replaced() {
	{
		sed -e 's/[[:space:]]*#.*//' -e '/^[[:space:]]*$/d' "$system/replaced"
		(cd "$apple" && find . ! -type d ! -name METALOG -printf '/%P\n') >"$BUILD_DIR/apple.files"
		(cd "$nextbsd/overlay/private/etc" && find . ! -type d -printf '/etc/%P\n') >>"$BUILD_DIR/apple.files"
		# FreeBSD's files with the same name, and their other names.
		(cd "$world" && find . ! -type d -printf '%i\t/%P\n') | awk -F '\t' '
			NR == FNR { apple[$0]; next }
			{ inode[NR] = $1; name[NR] = $2; if ($2 in apple) gone[$1] }
			END { for (n in name) if (inode[n] in gone) print name[n] }' "$BUILD_DIR/apple.files" - |
			sed 's/[][*?\\]/\\&/g'
	} | sort -u
}

# Services, settings and directories of Apple's layer: NextBSD's, then ours.
add_system() {
	overlay=$nextbsd/overlay
	{
		sed -e 's/[[:space:]]*#.*//' -e '/^[[:space:]]*$/d' -e 's|.*|/System/Library/LaunchDaemons/&.plist|' "$system/services.off"
		# For running programs of Linux and FreeBSD in directories of their own.
		printf '%s\n' '/usr/local' '/usr/bin/runappimage' '/usr/sbin/nextbsd-*' '/usr/share/man/man8/nextbsd-*' \
			/private .keep
	} >"$BUILD_DIR/overlay.exclude"
	rsync -a --exclude-from="$BUILD_DIR/overlay.exclude" "$overlay/" "$root/"
	rsync -a --exclude=.keep --exclude=/etc/pam.d/test_iter1 "$overlay/private/" "$root/"

	mkdir -p "$root/System/Library/CoreServices" "$root/System/Library/Extensions" "$root/System/Library/LaunchAgents"
	rsync -a "$system/etc/" "$root/etc/"
	rsync -a --exclude=.gitkeep "$system/LaunchDaemons/" "$root/System/Library/LaunchDaemons/"
	cp "$system/SystemVersion.plist" "$root/System/Library/CoreServices/SystemVersion.plist"
	# Apple's own settings for its logs and notifications.
	cp "$nextbsd/src/syslog/syslogd.tproj/asl.conf.osx" "$root/etc/asl.conf"
	cp "$nextbsd/src/Libnotify/notifyd/notify.conf.MacOSX" "$root/etc/notify.conf"

	# dsjoin writes the time server of a directory between these two lines.
	printf '\n%s\n%s\n' '# BEGIN directory server (managed by dsjoin and dsleave; do not edit)' \
		'# END directory server' >>"$root/etc/ntp.conf"

	# Apple's programs know /etc, /var and /tmp as /private/etc, and so on.
	mkdir -p "$root/private" "$root/Network" "$root/Volumes"
	for d in etc var tmp; do ln -sfn "../$d" "$root/private/$d"; done
	for d in Applications Library/Extensions Library/LaunchAgents Library/LaunchDaemons \
		Library/DirectoryServices Library/Logs/CrashReporter \
		Library/Preferences/SystemConfiguration Users; do
		mkdir -p "$root/Local/$d"
	done
	# The administrators, whom sudoers and adduser --admin mean, and the first one.
	cp "$system/DirectoryServices/"*.plist "$root/Local/Library/DirectoryServices/"
	for d in db/launchd.db/com.apple.launchd db/dhcpclient log/com.apple.launchd log/asl/Logs \
		log/powermanagement vm; do
		mkdir -p "$root/var/$d"
	done
	chmod 700 "$root/var/vm"
}

assemble() {
	mkdir -p "$BUILD_DIR" "$root"
	say "The base system, without what Apple's layer replaces"
	replaced >"$BUILD_DIR/replaced"
	# --delete makes the tree new when there is one from an earlier run; -H keeps
	# hard links, of which /rescue has many.
	rsync -aH --delete --delete-excluded --exclude=/METALOG --exclude-from="$BUILD_DIR/replaced" "$world/" "$root/"
	mkdir -p "$root/boot/kernel" "$root/usr/local"
	cp "$kernel" "$root/boot/kernel/kernel"
	say "$(wc -l <"$BUILD_DIR/replaced") files and directories of FreeBSD are replaced, see $BUILD_DIR/replaced"

	say "Apple's system layer"
	rsync -aH --exclude=/METALOG --exclude=/usr/include --exclude=/usr/lib/debug --exclude='*.a' "$apple/" "$root/"
	add_system

	say "nexit's services, sudo and zsh"
	rsync -a "$services/" "$root/"
	rsync -a "$contrib/" "$root/"
	chmod 0440 "$root/etc/sudoers"

	say "Packages, Qt, the compositor and the desktop"
	add_local "$QT_BUILD_DIR/sysroot"
	# What only running programs need: a font, and LLVM, with which Mesa draws.
	python3 "$repo/nexit-qt/build/packages.py" "$QT_BUILD_DIR/downloads/packagesite.yaml" \
		"$packages_url" "$QT_BUILD_DIR/downloads" dejavu llvm19-lite >"$BUILD_DIR/packages" ||
		die "the packages cannot be downloaded"
	tar --zstd -xf "$(grep '/dejavu-' "$BUILD_DIR/packages")" -C "$root" --warning=no-unknown-keyword --exclude='+*' 2>/dev/null
	tar --zstd -xf "$(grep '/llvm19-lite-' "$BUILD_DIR/packages")" -C "$root" --warning=no-unknown-keyword \
		--wildcards '*/llvm19/lib/libLLVM*.so*' 2>/dev/null
	# As pkg(8) does when it installs: the settings are made from the samples.
	find "$root/usr/local/etc" -name '*.sample' | while read -r f; do
		[ -e "${f%.sample}" ] || cp "$f" "${f%.sample}"
	done
	add_local "$QT_BUILD_DIR/nexit"
	for part in "$WAYLAND_BUILD_DIR" "$SHELL_BUILD_DIR"; do
		add_local "$part/nexit"
		# Their services, for launchd.
		rsync -a "$part/nexit/System/" "$root/System/"
	done
	add_local "$APPS_BUILD_DIR/nexit"

	say "The tests"
	mkdir -p "$root/usr/tests/nexit"
	rsync -a "$tests/" "$root/usr/tests/nexit/"

	cat >"$root/boot/loader.conf" <<-'END'
	vfs.root.mountfrom="ufs:/dev/ufs/nexit"
	init_path="/sbin/launchd"
	console="comconsole,efi"
	boot_multicons="YES"
	boot_serial="YES"
	autoboot_delay="2"
	END
}

libraries() {
	say "Checking the libraries"
	python3 "$repo/build/libraries.py" "$LLVM_BIN/llvm-readelf" "$root" "$repo/build/places" "$BUILD_DIR/paths.txt" \
		/usr/local/bin/nexit-compositor /usr/local/bin/klara \
		/usr/local/bin/klara-files /usr/local/bin/skal /usr/local/bin/skal-terminal /usr/tests/nexit /sbin/launchd /bin/launchctl \
		/usr/sbin/configd /usr/sbin/notifyd /usr/lib/system \
		/usr/libexec/deviced /usr/libexec/loginwindow /usr/bin/sudo /bin/zsh \
		/usr/local/lib/libQt6WaylandClient.so.6 /usr/local/lib/libQt6WaylandCompositor.so.6 \
		/usr/local/lib/libQt6Quick.so.6 /usr/local/lib/libQt6Multimedia.so.6 \
		/usr/local/lib/qt6/plugins/platforms ||
		die "libraries are missing or not in their places"
}

disk() {
	say "Making the file system"
	set -- "$world/METALOG"
	[ ! -f "$apple/METALOG" ] || set -- "$@" "$apple/METALOG"
	python3 "$repo/build/manifest.py" "$root" "$@" >"$BUILD_DIR/manifest"
	(cd "$root" && "$hosttools/makefs" -t ffs -B little -N "$root/etc" -M 3g -b 20% -f 20% \
		-o version=2,label=nexit,softupdates=1 "$BUILD_DIR/root.ufs" "$BUILD_DIR/manifest") >"$BUILD_DIR/makefs.log" 2>&1 ||
		{ tail -n 20 "$BUILD_DIR/makefs.log" >&2; die "makefs failed; see $BUILD_DIR/makefs.log"; }

	truncate -s 0 "$BUILD_DIR/esp.fat"
	truncate -s 64M "$BUILD_DIR/esp.fat"
	mkfs.fat -F 32 -n NEXITESP "$BUILD_DIR/esp.fat" >/dev/null
	mmd -i "$BUILD_DIR/esp.fat" ::/EFI ::/EFI/BOOT
	mcopy -i "$BUILD_DIR/esp.fat" "$root/boot/loader.efi" ::/EFI/BOOT/BOOTX64.EFI
	"$hosttools/mkimg" -s gpt -f raw -p "efi/nexitesp:=$BUILD_DIR/esp.fat" \
		-p "freebsd-ufs/nexitroot:=$BUILD_DIR/root.ufs" -o "$BUILD_DIR/nexit.raw.part"
	mv "$BUILD_DIR/nexit.raw.part" "$BUILD_DIR/nexit.raw"
	truncate -s 0 "$BUILD_DIR/root.ufs"
	say "Done: $BUILD_DIR/nexit.raw ($(du -h "$BUILD_DIR/nexit.raw" | cut -f1))"
}

case ${1:-image} in
image) check; assemble; libraries; disk ;;
libraries) libraries ;;
*) die "usage: build/image.sh image|libraries" ;;
esac
