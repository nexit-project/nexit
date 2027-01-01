#!/usr/bin/env python3
"""Boots the image of nexit in QEMU. Usually run through CMake.

usage: vm.py run|smoke|test [<group of tests>...]

  run    with the screen in a window and the console in the terminal; Ctrl-A X
         quits. Changes are kept in BUILD_DIR/disk.raw until the image is
         made again. Without the package qemu-system-gui the screen is on
         VNC, at localhost:5901.
  smoke  until the desktop is on the screen, whose picture is BUILD_DIR/screen.png
  test   logs in, runs the tests and copies what they made to BUILD_DIR/results

smoke and test never change the image. Settings, as environment variables:
MEM, CPUS, DISPLAY_TYPE (gtk, sdl, none or vnc=:1, for run), TIMEOUT (seconds for booting; the tests get eight times that),
QEMU_ARGS.
"""
import os
import pathlib
import re
import selectors
import shlex
import shutil
import socket
import subprocess
import sys
import tarfile
import time

ENV = os.environ.get
HOME = pathlib.Path.home()
BUILD = pathlib.Path(ENV("BUILD_DIR", HOME / "nexit-os-build/vm"))
IMAGE = pathlib.Path(ENV("IMAGE", HOME / "nexit-os-build/image/nexit.raw"))
OVMF_CODE = ENV("OVMF_CODE", "/usr/share/OVMF/OVMF_CODE_4M.fd")
OVMF_VARS = ENV("OVMF_VARS", "/usr/share/OVMF/OVMF_VARS_4M.fd")
TIMEOUT = int(ENV("TIMEOUT", "1200"))
TROUBLE = re.compile(rb"panic: |Fatal trap|mountroot> |can't load 'kernel'|Enter full pathname of shell")


def die(text):
    sys.exit(f"error: {text}")


def command(*extra):
    if os.access("/dev/kvm", os.R_OK | os.W_OK):
        accel = ["-accel", "kvm", "-cpu", "host"]
    else:
        print("==> No access to /dev/kvm: emulating the processor, which is slow.\n"
              "    To get it: sudo usermod -aG kvm $USER, then log in again.", flush=True)
        accel = ["-accel", "tcg,thread=multi", "-cpu", "max"]
    shutil.copy(OVMF_VARS, BUILD / "efivars.fd")
    return ["qemu-system-x86_64", "-machine", "q35", *accel,
            "-smp", ENV("CPUS", "2"), "-m", ENV("MEM", "2G"),
            "-drive", f"if=pflash,format=raw,readonly=on,file={OVMF_CODE}",
            "-drive", f"if=pflash,format=raw,file={BUILD}/efivars.fd",
            "-netdev", "user,id=net0", "-device", "virtio-net-pci,netdev=net0",
            "-device", "virtio-rng-pci", "-vga", "std",
            # A tablet, so that the mouse does not have to be caught by the window.
            "-device", "qemu-xhci", "-device", "usb-kbd", "-device", "usb-tablet",
            *shlex.split(ENV("QEMU_ARGS", "")), *extra]


def display():
    """The window for the screen that this QEMU has, else VNC."""
    kind = ENV("DISPLAY_TYPE")
    if not kind:
        known = subprocess.run(["qemu-system-x86_64", "-display", "help"], capture_output=True, text=True).stdout.split()
        window = ENV("DISPLAY") or ENV("WAYLAND_DISPLAY")
        kind = next((k for k in ("gtk", "sdl") if window and k in known), "vnc=127.0.0.1:1")
    if kind.startswith("vnc"):
        print("==> The screen is on VNC, at localhost:5901. For a window: sudo apt install qemu-system-gui", flush=True)
    return ["-display", kind]


class Machine:
    """A running machine whose serial console is read and typed to."""

    def __init__(self, results):
        self.log_path = BUILD / "serial.log"
        self.log = open(self.log_path, "wb")
        self.text = b""
        self.process = subprocess.Popen(
            command("-drive", f"if=none,id=disk,format=raw,snapshot=on,file={IMAGE}",
                    "-device", "virtio-blk-pci,drive=disk,bootindex=0",
                    "-drive", f"if=none,id=results,format=raw,file={results}",
                    "-device", "virtio-blk-pci,drive=results",
                    "-display", "none", "-serial", "stdio",
                    "-monitor", f"unix:{BUILD}/monitor,server=on,wait=off"),
            stdin=subprocess.PIPE, stdout=subprocess.PIPE)
        self.selector = selectors.DefaultSelector()
        self.selector.register(self.process.stdout, selectors.EVENT_READ)

    def type(self, line):
        self.process.stdin.write(line.encode() + b"\r")
        self.process.stdin.flush()

    def wait(self, pattern, seconds, echo=None):
        """Reads until the pattern comes, which is taken off the text."""
        deadline = time.monotonic() + seconds
        shown = 0
        while True:
            if echo:
                lines = self.text[shown:].split(b"\n")
                for line in lines[:-1]:
                    shown += len(line) + 1
                    if re.match(echo, line):
                        print("   ", line.decode(errors="replace").rstrip(), flush=True)
            if found := re.search(pattern, self.text):
                self.text = self.text[found.end():]
                return found
            if TROUBLE.search(self.text):
                time.sleep(2)
                self.fail("the system stopped with an error")
            left = deadline - time.monotonic()
            if left <= 0:
                self.fail(f"the console did not show {pattern.decode()!r} within {seconds} seconds")
            if self.selector.select(min(left, 1)):
                data = os.read(self.process.stdout.fileno(), 65536)
                if not data:
                    self.fail("QEMU stopped")
                self.log.write(data)
                self.log.flush()
                self.text += data

    def picture(self, file):
        """Saves what is on the screen, as QEMU sees it."""
        with socket.socket(socket.AF_UNIX) as monitor:
            monitor.connect(str(BUILD / "monitor"))
            file.unlink(missing_ok=True)
            monitor.sendall(f"screendump {file} -f png\n".encode())
            deadline = time.monotonic() + 30
            while not (file.exists() and file.stat().st_size) and time.monotonic() < deadline:
                time.sleep(0.5)
            time.sleep(1)

    def stop(self):
        if self.process.poll() is None:
            self.process.kill()
        self.process.wait()
        self.log.close()

    def fail(self, why):
        self.stop()
        tail = self.log_path.read_bytes()[-3000:].decode(errors="replace")
        die(f"{why}; the end of {self.log_path}:\n{tail}")


def run():
    disk = BUILD / "disk.raw"
    if not disk.exists() or disk.stat().st_mtime < IMAGE.stat().st_mtime:
        # With a new name at first, so that a copy that was stopped is not used.
        part = BUILD / "disk.part"
        subprocess.run(["cp", "--sparse=always", "--reflink=auto", IMAGE, part], check=True)
        part.replace(disk)
    print("==> Booting nexit; log in as root without a password; Ctrl-A X quits", flush=True)
    argv = command("-drive", f"if=none,id=disk,format=raw,file={disk}",
                   "-device", "virtio-blk-pci,drive=disk,bootindex=0", "-serial", "mon:stdio", *display())
    os.execvp(argv[0], argv)


def test(groups, smoke=False):
    results = BUILD / "results.tar"
    with open(results, "wb") as f:
        f.truncate(64 << 20)
    start = time.monotonic()
    print("==> Booting nexit", flush=True)
    vm = Machine(results)
    try:
        vm.wait(rb"login: ", TIMEOUT)
        print(f"==> The login prompt came after {time.monotonic() - start:.0f} seconds", flush=True)
        vm.type("root")
        vm.wait(rb"root@\S*:\S* [#%] ?|\n# ", 120)
        if smoke:
            # Up is when it is shown and has nothing left to draw, or after two
            # minutes: a blinking cursor is always drawn.
            vm.type("until grep -q 'mapped: Klara' /var/log/windowserver.log; do sleep 2; done; old=; n=24; "
                    "until [ $n = 0 ] || t=$(ps -axo time,comm | grep klara) && [ \"$t\" = \"$old\" ]; do old=$t; n=$((n-1)); sleep 5; done; "
                    "echo DESKTOP-''UP")
            try:
                vm.wait(rb"DESKTOP-UP", TIMEOUT)
            finally:
                if vm.process.poll() is None:
                    vm.picture(BUILD / "screen.png")
            print(f"==> The desktop is up after {time.monotonic() - start:.0f} seconds; its picture is {BUILD}/screen.png")
            return
        # Split, so that the typed commands do not match what is waited for.
        vm.type("sh /usr/tests/nexit/run.sh " + " ".join(groups) +
                "; tar -cf /dev/vtbd1 -C /tmp/nexit-results .; sync; echo NEXIT-TESTS-''END")
        summary = vm.wait(rb"nexit-tests: (\d+) passed, (\d+) failed", TIMEOUT * 8,
                          echo=rb"(--- |ok - |not ok - |PASS |FAIL |failed:|# )")
        vm.wait(rb"NEXIT-TESTS-END", 120)
        vm.type("shutdown -p now")
        try:
            vm.process.wait(90)
        except subprocess.TimeoutExpired:
            print("==> nexit did not turn itself off within 90 seconds", flush=True)
    finally:
        vm.stop()

    target = BUILD / "results"
    shutil.rmtree(target, ignore_errors=True)
    target.mkdir()
    with tarfile.open(results) as archive:
        archive.extractall(target, filter="data")
    passed, failed = map(int, summary.groups())
    print(f"==> {passed} passed, {failed} failed; the console is in {vm.log_path}, what the tests made in {target}")
    if failed or not passed:
        sys.exit(1)


def main():
    action, *groups = sys.argv[1:] or ["run"]
    if action not in ("run", "smoke", "test"):
        die("usage: vm.py run|smoke|test [<group>...]")
    if not IMAGE.is_file():
        die(f"there is no image {IMAGE}; build the target image")
    BUILD.mkdir(parents=True, exist_ok=True)
    if action == "run":
        run()
    test(groups, smoke=action == "smoke")


main()
