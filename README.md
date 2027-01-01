# nexit: the whole system in one build

Compiles all of nexit on Linux with LLVM 21, puts it in a disk image, and tests
that in QEMU.

| Layer | From | Built by |
|---|---|---|
| Programs: Klara Files, Skal | `nexit-apps` | CMake |
| Desktop | `nexit-shell` | CMake |
| Compositor, wlroots, libwayland | `nexit-wayland` | CMake, Meson |
| Qt 6 | `nexit-qt` | CMake |
| Libraries that both use (libinput, Mesa, ...) | FreeBSD's packages | not compiled here |
| Apple's layer: libdispatch, libxpc, CoreFoundation, launchd, configd, ... | `nexit-core` | `build/apple.sh` |
| Our own services: `deviced`, which tells programs of devices that come and go, and `loginwindow` | `nexit-core` | CMake (`nexit-core/services`) |
| `sudo`, `zsh` | `nexit-core` | `build/contrib.sh` |
| Base system | `nexit-core` | `build/world.sh` |
| Kernel with Mach, kernel events and IOKit | `nexit-core` | `nexit-core/build/kernel.sh` |

Each layer stands on those below it: `nexit-core` → `nexit-wayland` and
`nexit-qt` → `nexit-shell` → `nexit-apps`.

## Starting up

nexit starts the desktop, not a text login. `launchd` runs three services:

| Service | What it is | From |
|---|---|---|
| `org.nexit.seatd` | Opens mouse and keyboard for the compositor | `nexit-wayland/session` |
| `org.nextbsd.WindowServer` | `nexit-compositor`: has the screen, mouse and keyboard | `nexit-wayland/session` |
| `org.nexit.shell` | `loginwindow`: the login window, then the desktop of who has logged in | `nexit-core/services`, `nexit-shell/session` |

The desktop is itself the compositor for the programs in its windows; the one of
`nexit-wayland` shows the result. Without a graphics driver the compositor draws on the picture that UEFI set up (`/dev/ttyv0`).

### Logging in

A new computer first asks for a name and a password and makes the account of its
owner, an administrator. After that it asks who it is. `adduser` makes more
accounts; those without a password that fits (`admin`, until `passwd admin`) are
not shown. Log Out leads back to the login window.

Only `loginwindow` is root. It checks passwords through PAM
(`/etc/pam.d/loginwindow`) and starts `klara` as `_windowserver` for the login
window and as the person for the desktop; the two talk to it over a socket that
nobody else has. If the desktop ends by accident it starts again, locked if it
was locked.

Root can have somebody logged in without a password when the computer starts, by
writing their name in
`/Local/Library/Preferences/org.nexit.loginwindow.autologin`.

Sleep is in the menu if the computer has S3. In QEMU it falls asleep but cannot
wake up: OVMF does not go back to real mode, as ACPI wants, before it calls the
kernel.

The name `org.nextbsd.WindowServer` is NextBSD's: while that service is loaded,
`launchd` starts no text login on the screen. The serial console keeps its login.
For a text login on the screen as well:
`launchctl unload /System/Library/LaunchDaemons/org.nextbsd.WindowServer.plist`.

Logs: `/var/log/windowserver.log`, `/var/log/nexit-shell.log`, `/var/log/seatd.log`.

## Apple's layer in place of FreeBSD's

`launchd` is process 1. Where Apple's layer has a part, FreeBSD's is not in the
image: no `init` and rc scripts, `devd`, `dhclient`, `cron`, or FreeBSD's
`syslogd` and account tools. In `nexit-core/system`:

| File | What it is |
|---|---|
| `replaced` | The parts of FreeBSD that are left out |
| `services.off` | The services of NextBSD that we do not have; all others are in the image |
| `LaunchDaemons` | Our own services |
| `DirectoryServices` | The group `admin` and its first user, `admin`, who cannot log in until root gives a password with `passwd admin`; `_windowserver`, whose the screen is |
| `etc` | Our settings, such as `nsswitch.conf` |
| `patches` | Our patches to Apple's layer; for now only for its build script |

Apple's code itself is not changed. `image/replaced` in the build directory lists
every file that was left out.

## Building

The four parts are repositories of their own, here as submodules, each with
submodules of its own (FreeBSD, Qt, Apple's sources), so this downloads a lot:

```sh
git clone --recurse-submodules https://github.com/nexit-project/nexit.git
```

Once, for the tools (they use sudo):

```sh
sh nexit-core/build/kernel.sh deps
sh nexit-core/build/qemu.sh deps
sh nexit-qt/build/qt.sh deps
sudo apt install meson rsync hwdata libexpat1-dev qemu-system-gui
sudo usermod -aG kvm $USER       # fast QEMU; log in again afterwards
```

Without `kvm` QEMU emulates the processor: the desktop then needs minutes to
appear and is too slow to use.

Then:

```sh
cmake --preset default
cmake --build --preset os        # compiles everything and makes the image
cmake --build --preset test      # the same, then boots it and runs the tests
```

The first build takes hours, most of them for Qt. Later ones only repeat what
changed. With little memory: `cmake --preset default -DNEXIT_JOBS=2`.

One part only: `kernel`, `world`, `apple`, `services`, `contrib`, `qt`, `wayland`,
`shell`, `apps`, `tests`, `image`.

## Running

| Preset | What it does |
|---|---|
| `qemu` | Brings the image up to date and boots it, with the screen in a window and the console in the terminal. Log in there as `root` without a password; Ctrl-A X quits |
| `smoke` | Boots until the desktop is on the screen, and keeps a picture of it in `~/nexit-os-build/vm/screen.png` |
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
| `shell` | The session that starts by itself: the desktop is on the real screen, not as root, shows the window of a program, and starts again when it dies |

A new test is a program or script in `tests/<group>` that exits 0, added to
`tests/CMakeLists.txt`.

## Limits for now

- There are no graphics drivers (`drm-kmod`): everything is drawn on the
  processor, and the screen keeps the size that UEFI gave it.
- No login window, and no lock screen.
# nexit
