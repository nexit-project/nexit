# nexit: the whole system in one build

Compiles all of nexit on Linux with LLVM 21, puts it in a disk image, and tests
that in QEMU.

| Layer | From | Built by |
|---|---|---|
| Shell and programs | `nexit-shell`, to come | |
| Compositor, wlroots, libwayland | `nexit-wayland` | CMake, Meson |
| Qt 6 | `nexit-qt` | CMake |
| Libraries that both use (libinput, Mesa, ...) | FreeBSD's packages | not compiled here |
| Apple's layer: libdispatch, libxpc, CoreFoundation, launchd, configd, ... | `nexit-core` | `build/apple.sh` |
| Our own services: `deviced`, which tells programs of devices that come and go | `nexit-core` | CMake (`nexit-core/services`) |
| `sudo`, `zsh` | `nexit-core` | `build/contrib.sh` |
| Base system | `nexit-core` | `build/world.sh` |
| Kernel with Mach, kernel events and IOKit | `nexit-core` | `nexit-core/build/kernel.sh` |

## Apple's layer in place of FreeBSD's

`launchd` is process 1. Where Apple's layer has a part, FreeBSD's is not in the
image: no `init` and rc scripts, `devd`, `dhclient`, `cron`, or FreeBSD's
`syslogd` and account tools. In `nexit-core/system`:

| File | What it is |
|---|---|
| `replaced` | The parts of FreeBSD that are left out |
| `services.off` | The services of NextBSD that we do not have; all others are in the image |
| `LaunchDaemons` | Our own services |
| `DirectoryServices` | The group `admin` and its first user, `admin`, who cannot log in until root gives a password with `passwd admin` |
| `etc` | Our settings, such as `nsswitch.conf` |
| `patches` | Our patches to Apple's layer; for now only for its build script |

Apple's code itself is not changed. `image/replaced` in the build directory lists
every file that was left out.

## Building

The three parts are repositories of their own, here as submodules, each with
submodules of its own (FreeBSD, Qt, Apple's sources), so this downloads a lot:

```sh
git clone --recurse-submodules https://github.com/nexit-project/nexit.git
```

Once, for the tools (they use sudo):

```sh
sh nexit-core/build/kernel.sh deps
sh nexit-core/build/qemu.sh deps
sh nexit-qt/build/qt.sh deps
sudo apt install meson rsync hwdata libexpat1-dev
sudo usermod -aG kvm $USER       # fast QEMU; log in again afterwards
```

Then:

```sh
cmake --preset default
cmake --build --preset os        # compiles everything and makes the image
cmake --build --preset test      # the same, then boots it and runs the tests
```

The first build takes hours, most of them for Qt. Later ones only repeat what
changed. With little memory: `cmake --preset default -DNEXIT_JOBS=2`.

One part only: `kernel`, `world`, `apple`, `services`, `contrib`, `qt`, `wayland`,
`tests`, `image`.

## Running

| Preset | What it does |
|---|---|
| `qemu` | Brings the image up to date and boots it with the console in the terminal. Log in as `root` without a password; Ctrl-A X quits |
| `smoke` | Boots until the login prompt |
| `test` | Boots, runs all tests, and copies what they made |
| `vm-run`, `vm-smoke`, `vm-test` | The same with the image as it is, without building |

One group of tests only: `python3 build/vm.py test wayland`.

The image is `~/nexit-os-build/image/nexit.raw`. After `test`, the console is in
`~/nexit-os-build/vm/serial.log` and pictures of the compositor's screen are in
`~/nexit-os-build/vm/results`.

## Tests

Before the image is made, `build/libraries.py` checks that Qt and Wayland are
where `build/places` says, that there is only one copy of them, and that no
library is missing. Inside nexit, in this order:

| Group | What it checks |
|---|---|
| `system` | Kernel, base system, owners of files, and where Qt's, Wayland's and Apple's libraries are loaded from |
| `kernel` | What Apple's services need of the kernel: network events, no zombies, events of device files |
| `mach` | Mach messages, without libraries |
| `apple` | libmach, libdispatch, libxpc, CoreFoundation |
| `launchd` | `launchd` is process 1, its services answer, FreeBSD's old parts are gone; the computer's name; and all of NextBSD's own tests of a running system, which take the longest |
| `qt` | Event loop, threads, processes, files, sockets; QML drawn without a screen; Qt together with libdispatch and Mach |
| `wayland` | The compositor starts, shows a Qt window with the right colors, and stops; what libwayland needs of the kernel; input devices from the kernel to libinput, also plugged in later; the compositor as a service of `launchd`, with `seatd` and `notifyd` |

A new test is a program or script in `tests/<group>` that exits 0, added to
`tests/CMakeLists.txt`.

## Limits for now

- There are no graphics drivers (`drm-kmod`), so the compositor is tested
  without a screen, drawing on the processor.
- The compositor shows windows but has no input, and no protocol for panels
  (`layer-shell`) yet. A shell needs both.
# nexit
