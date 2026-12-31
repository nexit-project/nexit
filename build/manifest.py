#!/usr/bin/env python3
"""Lists a file tree for makefs(8), with the owners and modes the files get.

usage: manifest.py <root> <metalog>...

The files were installed without root, so their owners are only in the METALOGs
that FreeBSD's install(1) wrote; the last entry for a path counts. What is in
none of them belongs to root:wheel and keeps the mode it has on disk.
"""
import os
import stat
import sys

KEEP = ("uname", "gname", "uid", "gid", "mode")


def unvis(name):
    """Undoes the \\040 of mtree(5)."""
    out, i = bytearray(), 0
    while i < len(name):
        if name[i] == "\\" and name[i + 1:i + 4].isdigit():
            out.append(int(name[i + 1:i + 4], 8))
            i += 4
        else:
            out += name[i].encode("utf-8", "surrogateescape")
            i += 1
    return out.decode("utf-8", "surrogateescape")


def vis(name):
    return "".join(chr(b) if 33 <= b <= 126 and b not in b"\\#*?[" else f"\\{b:03o}"
                   for b in name.encode("utf-8", "surrogateescape"))


def main():
    root, *metalogs = sys.argv[1:]
    known = {}
    for metalog in metalogs:
        with open(metalog, encoding="utf-8", errors="surrogateescape") as lines:
            for line in lines:
                fields = line.split()
                if not fields or not fields[0].startswith("."):
                    continue
                keys = dict(f.split("=", 1) for f in fields[1:] if "=" in f)
                path = os.path.normpath(unvis(fields[0]))
                # A path can be a file in one and a link in another.
                known[path, keys.get("type")] = {k: v for k, v in keys.items() if k in KEEP}

    print("#mtree 2.0")
    for directory, names, files in os.walk(root):
        names.sort()
        entries = files + [n for n in names if os.path.islink(os.path.join(directory, n))]
        for path in [directory, *(os.path.join(directory, n) for n in sorted(entries))]:
            info = os.lstat(path)
            relative = os.path.relpath(path, root)
            if stat.S_ISDIR(info.st_mode):
                kind = "dir"
            elif stat.S_ISLNK(info.st_mode):
                kind = "link"
            elif stat.S_ISREG(info.st_mode):
                kind = "file"
            else:
                continue
            keys = {"uname": "root", "gname": "wheel", "mode": f"{stat.S_IMODE(info.st_mode):04o}"}
            keys.update(known.get((relative, kind), {}))
            if kind == "link":
                keys["mode"] = "0755"
                keys["link"] = vis(os.readlink(path))
            name = "." if relative == "." else "./" + vis(relative)
            print(name, f"type={kind}", *(f"{k}={v}" for k, v in keys.items()))


main()
