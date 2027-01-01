#!/bin/sh
# Cross-compiles programs that are neither Apple's nor FreeBSD's, sudo and zsh,
# for nexit, into BUILD_DIR/root. Usually run through CMake, see CMakeLists.txt.
#
# The work is done by NextBSD's build-contrib.sh, in a copy of nexit-core's
# lib/nextbsd-contrib, against the same FreeBSD libraries as Qt. Their settings
# (/etc/sudoers, /etc/pam.d/sudo, /etc/shells) are in nexit-core's system/etc.
set -eu

repo=$(cd "$(dirname "$0")/.." && pwd)
contrib=$repo/nexit-core/lib/nextbsd-contrib

: "${LLVM:=21}" "${LLVM_BIN:=/usr/lib/llvm-$LLVM/bin}"
: "${TARGET:=amd64}" "${TARGET_ARCH:=amd64}"
: "${QT_BUILD_DIR:=$HOME/nexit-qt-build}" "${BUILD_DIR:=$HOME/nexit-os-build/contrib}"

programs="sudo zsh"
src=$BUILD_DIR/src
root=$BUILD_DIR/root
sysroot=$QT_BUILD_DIR/sysroot

say() { printf '==> %s\n' "$*"; }
die() { printf 'error: %s\n' "$*" >&2; exit 1; }

[ -f "$contrib/build-contrib.sh" ] || die "nexit-core/lib/nextbsd-contrib is empty; in nexit-core run: git submodule update --init lib/nextbsd-contrib"
[ -f "$QT_BUILD_DIR/stamps/sysroot" ] || die "FreeBSD's libraries are not there; build the target sysroot"
for tool in bash make awk; do command -v "$tool" >/dev/null || die "$tool is missing"; done

commit=$(git -C "$contrib" rev-parse HEAD)
want=$({ echo "$commit $programs $LLVM_BIN"; cat "$0" "$QT_BUILD_DIR/stamps/sysroot"; } | sha256sum | cut -d' ' -f1)
if [ "$(cat "$BUILD_DIR/stamp" 2>/dev/null || :)" = "$want" ]; then say "$programs are up to date"; exit 0; fi

say "Copying nextbsd-contrib $commit"
rm -rf "${src:?}" "${root:?}" "$BUILD_DIR/stamp"
mkdir -p "$src" "$root"
git -C "$contrib" archive --format=tar "$commit" | tar -xf - -C "$src"

for program in $programs; do
	say "Building $program; the log is $BUILD_DIR/$program.log"
	env -u MAKEFLAGS -u MFLAGS -u MAKELEVEL \
		T="$TARGET" TA="$TARGET_ARCH" SYSROOT="$sysroot" CROSS_BINDIR="$LLVM_BIN" DESTDIR="$root" \
		bash "$src/build-contrib.sh" "$program" >"$BUILD_DIR/$program.log" 2>&1 ||
		{ tail -n 30 "$BUILD_DIR/$program.log" >&2; die "$program does not build; see $BUILD_DIR/$program.log"; }
done
# It is installed without the right to read it, which copying it needs.
chmod 0555 "$root/usr/sbin/visudo"
[ -u "$root/usr/bin/sudo" ] || die "sudo lost its setuid bit"
echo "$want" >"$BUILD_DIR/stamp"
say "Done: $root"
