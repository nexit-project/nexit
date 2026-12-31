#!/bin/sh
# Cross-compiles nexit's base system (FreeBSD's "world": libc, sh, rc, ...) on
# Linux, from the same prepared sources as the kernel, and installs it to
# BUILD_DIR/root. Usually run through CMake, see CMakeLists.txt.
#
# Nothing needs root: who owns what is written to BUILD_DIR/root/METALOG, which
# build/image.sh gives to makefs.
set -eu

: "${LLVM:=21}" "${LLVM_BIN:=/usr/lib/llvm-$LLVM/bin}" "${JOBS:=$(nproc)}"
: "${TARGET:=amd64}" "${TARGET_ARCH:=amd64}"
: "${KERNEL_BUILD_DIR:=$HOME/nexit-build/kernel}" "${BUILD_DIR:=$HOME/nexit-os-build/world}"

src=$KERNEL_BUILD_DIR/src
obj=$KERNEL_BUILD_DIR/obj
root=$BUILD_DIR/root

# The compiler is the one of this computer, so none is built for nexit, which
# would take hours. What is left out can be put back here.
options="WITHOUT_TOOLCHAIN=yes WITHOUT_LLDB=yes WITHOUT_TESTS=yes WITHOUT_LIB32=yes
	WITHOUT_DEBUG_FILES=yes WITHOUT_GAMES=yes WITHOUT_EXAMPLES=yes
	WITHOUT_HTML=yes WITHOUT_MAN=yes WITHOUT_BHYVE=yes WITHOUT_BSNMP=yes
	WITH_DISK_IMAGE_TOOLS_BOOTSTRAP=yes"

say() { printf '==> %s\n' "$*"; }
die() { printf 'error: %s\n' "$*" >&2; exit 1; }

fbsd_make() {
	(
		# As in nexit-core's build/kernel.sh.
		unset MAKEFLAGS MFLAGS MAKELEVEL MAKEOVERRIDES GNUMAKEFLAGS KERNCONF LLVM MODULES \
			CC CXX CPP LD CFLAGS CXXFLAGS CPPFLAGS LDFLAGS DESTDIR
		cd "$src"
		# shellcheck disable=SC2086 # one argument for each option
		MAKEOBJDIRPREFIX=$obj ./tools/build/make.py --no-clean --cross-bindir="$LLVM_BIN" \
			TARGET="$TARGET" TARGET_ARCH="$TARGET_ARCH" $options "$@"
	)
}

world() {
	stamp=$KERNEL_BUILD_DIR/src.stamp
	[ -f "$stamp" ] || die "the sources are not prepared; build the kernel first"
	mkdir -p "$BUILD_DIR"
	want=$(cat "$stamp" "$0" | sha256sum | cut -d' ' -f1)
	[ "$(cat "$BUILD_DIR/stamp" 2>/dev/null || :)" != "$want" ] || { say "The base system is up to date"; return 0; }
	rm -f "$BUILD_DIR/stamp"

	say "Building the base system; the log is $BUILD_DIR/build.log"
	fbsd_make -j"$JOBS" buildworld >"$BUILD_DIR/build.log" 2>&1 ||
		{ grep -n -E 'error:|\*\*\* ' "$BUILD_DIR/build.log" | tail -n 30 >&2; die "the base system does not build; see $BUILD_DIR/build.log"; }

	say "Installing it to $root"
	rm -rf "${root:?}"
	mkdir -p "$root"
	fbsd_make -DNO_ROOT -DDB_FROM_SRC DESTDIR="$root" installworld >"$BUILD_DIR/install.log" 2>&1 &&
	fbsd_make -DNO_ROOT -DDB_FROM_SRC DESTDIR="$root" distribution >>"$BUILD_DIR/install.log" 2>&1 ||
		{ tail -n 30 "$BUILD_DIR/install.log" >&2; die "the base system cannot be installed; see $BUILD_DIR/install.log"; }
	[ -f "$root/METALOG" ] || die "installing left no METALOG"
	echo "$want" >"$BUILD_DIR/stamp"
	say "Done: $root"
}

case ${1:-world} in
world) world ;;
*) die "usage: build/world.sh world" ;;
esac
