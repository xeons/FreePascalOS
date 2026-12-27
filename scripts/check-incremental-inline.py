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
An incremental build recompiles the users of an inline routine whose body
changed (make incremental-inline-check; docs/Building.md, "Incremental
builds and inline routines").

    check-incremental-inline.py WORK-FOLDER COMPILER [OPTION...]

Unit InlineSource has an inline function, unit InlineUser calls it from
its implementation, a program prints what InlineUser returns. The program
is built with the given compiler command (the Makefile's HOST_FPC), the
inline body alone is changed and the program is built again into the
same unit folder: it must print the new value. FPC 3.2 by itself keeps
the old body in InlineUser (the inlined node tree is outside the .ppu's
checksums), so `make incremental-inline-check HOST_FPC=fpc` fails.
"""

import os
import shutil
import subprocess
import sys
import time

SOURCE = """unit InlineSource;
{{$mode objfpc}}{{$inline on}}
interface
function InlineValue: Integer; inline;
implementation
function InlineValue: Integer; inline;
begin
  Result := {value};
end;
end.
"""

USER = """unit InlineUser;
{$mode objfpc}{$inline on}
interface
function UserValue: Integer;
implementation
uses InlineSource;
function UserValue: Integer;
begin
  Result := InlineValue * 2;
end;
end.
"""

PROGRAM = """program InlineCheck;
uses InlineUser;
begin
  WriteLn(UserValue);
end.
"""


def write(path, text):
    with open(path, "w") as handle:
        handle.write(text)


def build_and_run(work, command):
    sources = os.path.join(work, "sources")
    units = os.path.join(work, "units")
    program = os.path.join(work, "InlineCheck")
    result = subprocess.run(command + ["-Fu" + sources, "-FU" + units, "-o" + program,
                                       os.path.join(sources, "InlineCheck.pas")],
                            capture_output=True, text=True)
    if result.returncode != 0:
        sys.stdout.write(result.stdout + result.stderr)
        sys.exit(f"incremental-inline-check: the compiler failed ({' '.join(command)})")
    return subprocess.run([program], capture_output=True, text=True, check=True).stdout.strip()


def main():
    work, command = sys.argv[1], sys.argv[2:]
    shutil.rmtree(work, ignore_errors=True)
    sources = os.path.join(work, "sources")
    os.makedirs(sources)
    os.makedirs(os.path.join(work, "units"))
    write(os.path.join(sources, "InlineSource.pas"), SOURCE.format(value=1))
    write(os.path.join(sources, "InlineUser.pas"), USER)
    write(os.path.join(sources, "InlineCheck.pas"), PROGRAM)
    first = build_and_run(work, command)
    if first != "2":
        sys.exit(f"incremental-inline-check: the first build printed {first!r}, not '2'")
    # The compiler compares file times in whole seconds.
    time.sleep(1.1)
    write(os.path.join(sources, "InlineSource.pas"), SOURCE.format(value=21))
    second = build_and_run(work, command)
    if second != "42":
        sys.exit(f"incremental-inline-check: FAILED: after the inline body changed the program printed"
                 f" {second!r}, not '42': InlineUser kept the old inlined body ({' '.join(command)})")
    print("incremental-inline-check: the users of a changed inline routine are recompiled")
    shutil.rmtree(work, ignore_errors=True)


if __name__ == "__main__":
    main()
