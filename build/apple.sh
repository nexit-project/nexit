#!/bin/sh
# Cross-compiles Apple's system layer (libmach, libdispatch, libxpc,
# CoreFoundation, launchd, configd, notifyd, ...) and its tests for nexit, into
# BUILD_DIR/root. Usually run through CMake, see CMakeLists.txt.
#
# The work is done by NextBSD's build-userland.sh, from nexit-core's
# lib/nextbsd-userland, against the base system that build/world.sh compiled.
# It runs in a copy, to which the patches in nexit-core's system/patches are
# applied; the submodule is never changed.
set -eu

repo=$(cd "$(dirname "$0")/.." && pwd)
userland=$repo/nexit-core/lib/nextbsd-userland
nextbsd_kernel=$repo/nexit-core/kernel/nextbsd-kernel
patches=$repo/nexit-core/system/patches

: "${LLVM:=21}" "${LLVM_BIN:=/usr/lib/llvm-$LLVM/bin}"
: "${TARGET:=amd64}" "${TARGET_ARCH:=amd64}"
: "${KERNEL_BUILD_DIR:=$HOME/nexit-build/kernel}" "${WORLD_BUILD_DIR:=$HOME/nexit-os-build/world}"
: "${BUILD_DIR:=$HOME/nexit-os-build/apple}"

freebsd=$KERNEL_BUILD_DIR/src
obj=$KERNEL_BUILD_DIR/obj
src=$BUILD_DIR/src
root=$BUILD_DIR/root
log=$BUILD_DIR/build.log

say() { printf '==> %s\n' "$*"; }
die() { printf 'error: %s\n' "$*" >&2; exit 1; }

# The patch names in order.
series() { sed -e 's/[[:space:]]*#.*//' -e '/^[[:space:]]*$/d' "$patches/series"; }

apple() {
	command -v bash >/dev/null || die "bash is missing"
	[ -f "$WORLD_BUILD_DIR/stamp" ] || die "the base system is not built; run build/world.sh first"
	commit=$(git -C "$userland" rev-parse HEAD) || die "cannot read nexit-core/lib/nextbsd-userland"
	kernel_commit=$(git -C "$nextbsd_kernel" rev-parse HEAD) || die "cannot read nexit-core/kernel/nextbsd-kernel"
	mkdir -p "$BUILD_DIR"
	want=$({ echo "$commit $kernel_commit"; cat "$WORLD_BUILD_DIR/stamp" "$0"
		for p in $(series); do cat "$patches/$p"; done; } | sha256sum | cut -d' ' -f1)
	[ "$(cat "$BUILD_DIR/stamp" 2>/dev/null || :)" != "$want" ] || { say "Apple's system layer is up to date"; return 0; }
	rm -f "$BUILD_DIR/stamp"

	say "Copying nextbsd-userland $commit"
	rm -rf "${src:?}" "${root:?}" "$BUILD_DIR/empty"
	mkdir -p "$src" "$root" "$BUILD_DIR/empty"
	git -C "$userland" archive --format=tar "$commit" | tar -xf - -C "$src"
	for p in $(series); do
		say "Patch $p"
		patch -d "$src" -p1 --forward --fuzz=0 --silent <"$patches/$p" || die "$p does not apply"
	done

	# In the headers that FreeBSD's build uses, many are links to its source.
	# Installing a header of Apple over one would write into the kernel's source.
	tmp=$obj$freebsd/$TARGET.$TARGET_ARCH/tmp
	[ -d "$tmp/usr/include" ] || die "$tmp/usr/include is missing; build the target world"
	find "$tmp/usr/include" -type l | while read -r link; do
		file=$(readlink -f "$link") || die "$link leads nowhere"
		case $file in
		"$freebsd"/*) [ ! -f "$file" ] || cp --remove-destination -p "$file" "$link" ;;
		esac
	done

	say "Building Apple's system layer; the log is $log"
	# It takes the headers and libraries from SYSROOT into those of FreeBSD's
	# build. They are there already, from the base system, so it gets nothing.
	env -u MAKEFLAGS -u MFLAGS -u MAKELEVEL -u LLVM \
		T="$TARGET" TA="$TARGET_ARCH" SRCTREE="$freebsd" MAKEOBJDIRPREFIX="$obj" \
		CROSS_BINDIR="$LLVM_BIN" SYSROOT="$BUILD_DIR/empty" DESTDIR="$root" \
		KERNEL_DEFS="$nextbsd_kernel" \
		bash "$src/build-userland.sh" >"$log" 2>&1 || {
		grep '^==> \[' "$log" | tail -n 1 >&2
		grep -n -E 'error:|FAIL|\*\*\* ' "$log" | tail -n 30 >&2
		die "Apple's system layer does not build; see $log"
	}
	echo "$want" >"$BUILD_DIR/stamp"
	say "Done: $root"
}

case ${1:-apple} in
apple) apple ;;
*) die "usage: build/apple.sh apple" ;;
esac
