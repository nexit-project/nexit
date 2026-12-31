#!/usr/bin/env python3
"""Checks that the libraries are in their places in the image, before booting it,
and that every library a program needs is there.

usage: libraries.py <llvm-readelf> <root> <places> [<path in root that has to be complete>...]

places is the list build/places.

Follows the libraries from the given files and directories. Libraries that
programs load themselves (dlopen) are not seen.
"""
import fnmatch
import os
import re
import subprocess
import sys

DEFAULT = ["/lib", "/usr/lib", "/usr/lib/system", "/usr/local/lib"]


def inside(root, path):
    """The path without links, each followed as it would be in the image."""
    done, todo, links = "", [p for p in path.split("/") if p], 0
    while todo:
        part = todo.pop(0)
        if part == ".":
            continue
        if part == "..":
            done = os.path.dirname(done).rstrip("/")
            continue
        if os.path.islink(f"{root}{done}/{part}"):
            links += 1
            if links > 40:
                return None
            target = os.readlink(f"{root}{done}/{part}")
            if target.startswith("/"):
                done = ""
            todo = [p for p in target.split("/") if p] + todo
        else:
            done += "/" + part
    return done if os.path.exists(root + done) else None


def find(root, pattern):
    """The paths that match, where only the last part has a *."""
    directory, name = os.path.split(pattern)
    directory = inside(root, directory)
    if directory is None:
        return []
    return [p for f in fnmatch.filter(os.listdir(root + directory), name)
            if (p := inside(root, f"{directory}/{f}"))]


def check_places(root, places):
    """What is not where the list says."""
    wrong = []
    with open(places, encoding="utf-8") as lines:
        rules = [line.split() for line in lines if line.strip() and not line.startswith("#")]
    for rule in rules:
        if rule[0] != "only":
            if not find(root, rule[0]):
                wrong.append(f"not in its place: {rule[0]}")
            continue
        for directory, _, files in os.walk(root):
            where = directory[len(root):]
            if where != rule[1]:
                wrong += [f"a second copy: {where}/{f}" for f in files
                          if any(fnmatch.fnmatch(f, pattern) for pattern in rule[2:])]
    return wrong, len(rules)


def main():
    readelf, root, places, *starts = sys.argv[1:]
    wrong, count = check_places(root, places)
    for line in wrong:
        print(line, file=sys.stderr)
    print(f"==> {count} places checked, {len(wrong)} wrong")

    def elf(path):
        try:
            with open(root + path, "rb") as f:
                return f.read(4) == b"\x7fELF"
        except OSError:
            return False

    def real(path):
        path = inside(root, path)
        return path if path and os.path.isfile(root + path) else None

    todo = []
    for start in starts:
        if os.path.isdir(root + start):
            for directory, _, files in os.walk(root + start):
                todo += [os.path.join(directory, f)[len(root):] for f in files]
        elif os.path.exists(root + start):
            todo.append(start)
        else:
            sys.exit(f"error: {start} is not in the image")

    seen, missing = set(), {}
    while todo:
        path = real(todo.pop())
        if path is None or path in seen or not elf(path):
            continue
        seen.add(path)
        text = subprocess.run([readelf, "-d", root + path], capture_output=True, text=True, check=True).stdout
        search = []
        for value in re.findall(r"\((?:RPATH|RUNPATH)\).*\[(.*)\]", text):
            search += value.replace("$ORIGIN", os.path.dirname(path)).split(":")
        for name in re.findall(r"\(NEEDED\).*\[(.*)\]", text):
            found = next((c for d in [*filter(None, search), *DEFAULT]
                          if real(c := os.path.normpath(f"{d}/{name}"))), None)
            if found:
                todo.append(found)
            else:
                missing.setdefault(name, []).append(path)

    for name, users in sorted(missing.items()):
        print(f"missing: {name}, needed by {', '.join(users[:3])}", file=sys.stderr)
    print(f"==> {len(seen)} programs and libraries checked, {len(missing)} libraries missing")
    sys.exit(bool(missing or wrong))


main()
