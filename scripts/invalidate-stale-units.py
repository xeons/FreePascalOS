#!/usr/bin/env python3
# FreePascalOS
# Copyright (C) 2026 Brandon Scott
#
# This program is free software: you can redistribute it and/or modify
# it under the terms of the GNU General Public License as published by
# the Free Software Foundation, either version 3 of the License, or
# (at your option) any later version.
#
# This program is distributed in the hope that it will be useful,
# but WITHOUT ANY WARRANTY; without even the implied warranty of
# MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE.  See the
# GNU General Public License for more details.
#
# You should have received a copy of the GNU General Public License
# along with this program.  If not, see <https://www.gnu.org/licenses/>.

"""
Removes the compiled units (.ppu, .o) that an incremental build would
otherwise leave stale, before the compiler runs.

FPC 3.2 recompiles a unit only when a unit it uses *directly* changed
its interface checksum. A unit that reaches a type through another unit
- Kernel.ProtectionSelfTest dereferencing CurrentThread (Kernel.Scheduler)
without naming Kernel.Threads - keeps the old record layout when only
Kernel.Threads changes, since Kernel.Scheduler's own interface checksum
does not change. Inline routines (-Si) have the same problem with
implementation changes. The kernel then reads fields at old offsets.

So: each unit's interface (with the include files it pulls in), or its
whole text when it declares inline routines, is hashed; when a hash
changes, every unit that uses that unit, directly or through others, is
removed from the output folder and recompiled. Changes to an
implementation alone are left to the compiler, which handles them.

    invalidate-stale-units.py OUTPUT-FOLDER UNIT-FOLDER...
    invalidate-stale-units.py --compile COMPILER [OPTION...] SOURCE

The second form does the same for one compiler run and then runs it:
the output folder is the run's -FU (else -FE) folder, the unit folders
its -Fu and -Fi folders and the source's own. The host tools and tests
are built this way (HOST_FPC in the Makefile). Runs that share an
output folder take turns (a lock on OUTPUT-FOLDER/.interface-hashes.lock).

Why the compiler misses inline routines: FPC 3.2 writes the node tree
it inlines into the .ppu with every checksum turned off
(tprocdef.ppuwrite in compiler/symdef.pas), so a body change leaves the
unit's checksums as they were and its users keep the old body.

The hashes are kept in OUTPUT-FOLDER/interface-hashes.json. Without
that file (a first build) every compiled unit is removed. Units the
file names that this run does not see (another tool built into the
same folder) keep their hashes.
"""

import fcntl
import subprocess

import hashlib
import json
import os
import re
import sys

COMMENT = re.compile(r"\{[^}]*\}|\(\*.*?\*\)|//[^\n]*", re.S)
INCLUDE = re.compile(r"\{\$(?:i|include)\s+([^}\s]+)\s*\}", re.I)
USES = re.compile(r"\buses\b(.*?);", re.I | re.S)
INLINE = re.compile(r"\binline\s*;", re.I)


def read(path):
    with open(path, encoding="latin-1") as handle:
        return handle.read()


def find_include(name, folders):
    for folder in folders:
        candidate = os.path.join(folder, name)
        if os.path.isfile(candidate):
            return candidate
    return None


def with_includes(text, folders, depth=0):
    """The text with the include files it names pulled in."""
    if depth > 8:
        return text
    def expand(match):
        path = find_include(match.group(1), folders)
        if path is None:
            return match.group(0)
        return with_includes(read(path), folders, depth + 1)
    return INCLUDE.sub(expand, text)


def describe(path, folders):
    """(hash of what dependents see, the units it uses)."""
    raw = with_includes(read(path), [os.path.dirname(path)] + folders)
    code = COMMENT.sub(" ", raw)
    lower = code.lower()
    start = re.search(r"\binterface\b", lower)
    end = re.search(r"\bimplementation\b", lower)
    if INLINE.search(code) or start is None or end is None:
        seen = raw
    else:
        seen = raw[start.start():end.start()]
    used = set()
    for clause in USES.findall(code):
        for item in clause.split(","):
            name = item.strip().split()[0] if item.strip() else ""
            if name:
                used.add(name.lower())
    return hashlib.sha256(seen.encode("latin-1")).hexdigest(), used


def invalidate(output, folders):
    units = {}
    for folder in folders:
        if not os.path.isdir(folder):
            continue
        for name in os.listdir(folder):
            if name.endswith((".pas", ".pp")):
                unit = os.path.splitext(name)[0].lower()
                units.setdefault(unit, os.path.join(folder, name))
    hashes = {}
    users = {}
    for unit, path in units.items():
        hashes[unit], used = describe(path, folders)
        for other in used:
            users.setdefault(other, set()).add(unit)

    store = os.path.join(output, "interface-hashes.json")
    try:
        with open(store) as handle:
            previous = json.load(handle)
    except (OSError, ValueError):
        previous = None

    stale = set()
    if previous is None:
        stale = set(units)
    else:
        changed = [unit for unit in units if previous.get(unit) != hashes[unit]]
        pending = list(changed)
        while pending:
            unit = pending.pop()
            for user in users.get(unit, ()):
                if user not in stale:
                    stale.add(user)
                    pending.append(user)

    removed = 0
    if stale and os.path.isdir(output):
        for name in os.listdir(output):
            stem, extension = os.path.splitext(name)
            if extension in (".ppu", ".o") and stem.lower() in stale:
                os.remove(os.path.join(output, name))
                removed += 1
    if removed and previous is not None:
        print(f"invalidate-stale-units: {removed // 2 or removed} units depend on a changed interface;"
              " recompiling them")
    os.makedirs(output, exist_ok=True)
    if previous is not None:
        hashes = {**previous, **hashes}
    with open(store, "w") as handle:
        json.dump(hashes, handle, indent=0, sort_keys=True)


def compile_run(command):
    """Invalidates for one compiler run (its -FU/-FE, -Fu, -Fi and the
    source's folder), then runs it; the compiler's exit status."""
    output = None
    executable_output = None
    folders = []
    for argument in command[1:]:
        if argument.startswith("-FU"):
            output = argument[3:]
        elif argument.startswith("-FE"):
            executable_output = argument[3:]
        elif argument.startswith(("-Fu", "-Fi")):
            folders.extend(part for part in argument[3:].split(";") if part)
        elif not argument.startswith(("-", "@")) and argument.endswith((".pas", ".pp", ".lpr")):
            folders.append(os.path.dirname(argument) or ".")
    output = output or executable_output
    if output is None:
        return subprocess.call(command)
    os.makedirs(output, exist_ok=True)
    with open(os.path.join(output, ".interface-hashes.lock"), "w") as lock:
        fcntl.flock(lock, fcntl.LOCK_EX)
        invalidate(output, list(dict.fromkeys(folders)))
        sys.stdout.flush()
        return subprocess.call(command)


def main():
    if len(sys.argv) > 2 and sys.argv[1] == "--compile":
        return compile_run(sys.argv[2:])
    invalidate(sys.argv[1], sys.argv[2:])
    return 0


if __name__ == "__main__":
    sys.exit(main())
