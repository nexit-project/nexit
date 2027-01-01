#!/usr/bin/env python3
"""Checks that the libraries are in their places in the image, before booting it,
and that every library a program needs is there.

usage: libraries.py <llvm-readelf> <root> <places> <table> [<path in root that has to be complete>...]

places is the list build/places. table is written: every project of the list and
every library that was followed, with their paths.

Follows the libraries from the given files and directories. Libraries that
programs load themselves (dlopen) are not seen.
"""
import fnmatch
import os
import pathlib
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
    """What is where, and what is not where the list says."""
    wrong, table, project = [], [], ""
    with open(places, encoding="utf-8") as lines:
        rules = [line.split() for line in lines if line.strip() and not line.startswith("#")]
    for rule in rules:
        if rule[0].startswith("["):
            project = rule[0].strip("[]")
            continue
        if rule[0] == "in":
            path = inside(root, rule[1])
            if path is None or " ".join(rule[2:]).encode() not in pathlib.Path(root + path).read_bytes():
                wrong.append(f"{project}: not inside {rule[1]}")
            else:
                table.append(f"{project:20} inside {rule[1]}")
            continue
        if rule[0] != "only":
            found = find(root, rule[0])
            if not found:
                wrong.append(f"{project}: not in its place: {rule[0]}")
            table += [f"{project:20} {path}" for path in found]
            continue
        for directory, _, files in os.walk(root):
            where = directory[len(root):]
            if where != rule[1]:
                wrong += [f"a second copy: {where}/{f}" for f in files
                          if any(fnmatch.fnmatch(f, pattern) for pattern in rule[2:])]
    return wrong, table


def main():
    readelf, root, places, output, *starts = sys.argv[1:]
    wrong, table = check_places(root, places)
    starts += sorted({line.split()[1] for line in table if line.split()[1].startswith("/")})
    for line in wrong:
        print(line, file=sys.stderr)
    print(f"==> {len(table) + len(wrong)} places checked, {len(wrong)} wrong")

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

    seen, missing, used = set(), {}, {}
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
                used.setdefault(name, set()).add(real(found))
            else:
                missing.setdefault(name, []).append(path)

    lines = [f"{name:36} {path}" for name, paths in sorted(used.items()) for path in sorted(paths)]
    pathlib.Path(output).write_text("\n".join(["PROJECTS", *table, "", "DEPENDENCIES", *lines, ""]), encoding="utf-8")
    for name, users in sorted(missing.items()):
        print(f"missing: {name}, needed by {', '.join(users[:3])}", file=sys.stderr)
    print(f"==> {len(seen)} programs and libraries checked, {len(missing)} libraries missing")
    sys.exit(bool(missing or wrong))


main()
