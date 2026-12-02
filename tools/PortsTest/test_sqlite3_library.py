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

"""The sqlite3 port's shared library, in the packages this build tree
made (skipped for an architecture whose package is not built): the
versioned libsqlite3.so.VERSION with the soname libsqlite3.so.0, the
links libsqlite3.so.0 and libsqlite3.so (the name FPC's sqlite3dyn asks
for) to it, sqlite3_libversion among its exported functions, and the
static library kept beside it."""

import glob
import os
import struct
import unittest

import support
from portstool.package import PackageReader
from portstool.tree import PortsTree

LIBRARY_FOLDER = "usr/local/lib"
ELF_PROCESSORS = {"x86_64": 62, "aarch64": 183}

SECTION_DYNAMIC_SYMBOLS = 11
SECTION_DYNAMIC = 6
DYNAMIC_SONAME = 14
SYMBOL_FUNCTION = 2
SYMBOL_GLOBAL = 1


def built_packages():
    """(processor, package path) of each package of the sqlite3 port as it
    is now (version and revision) built here."""
    port = PortsTree().find("sqlite3")
    found = []
    for processor in ELF_PROCESSORS:
        pattern = os.path.join(support.SOURCE_ROOT, "build", "*", "ports", "packages",
                               port.package_file_name(processor))
        found += [(processor, path) for path in sorted(glob.glob(pattern))]
    return found


class Elf64:
    """Just enough of a little-endian ELF64 shared object: its machine,
    the soname and the defined global functions of .dynsym."""

    def __init__(self, data):
        if data[:4] != b"\x7fELF" or data[4] != 2 or data[5] != 1:
            raise ValueError("not a little-endian ELF64 file")
        self.data = data
        self.kind, self.machine = struct.unpack_from("<HH", data, 16)
        section_offset, = struct.unpack_from("<Q", data, 40)
        entry_size, count = struct.unpack_from("<HH", data, 58)
        self.sections = [struct.unpack_from("<IIQQQQIIQQ", data, section_offset + index * entry_size)
                         for index in range(count)]

    def section_bytes(self, section):
        offset, size = section[4], section[5]
        return self.data[offset:offset + size]

    @staticmethod
    def string_at(table, offset):
        return table[offset:table.index(b"\0", offset)].decode("ascii")

    def sections_of(self, kind):
        return [section for section in self.sections if section[1] == kind]

    def soname(self):
        for dynamic in self.sections_of(SECTION_DYNAMIC):
            strings = self.section_bytes(self.sections[dynamic[6]])
            table = self.section_bytes(dynamic)
            for offset in range(0, len(table), 16):
                tag, value = struct.unpack_from("<qQ", table, offset)
                if tag == DYNAMIC_SONAME:
                    return self.string_at(strings, value)
        return None

    def exported_functions(self):
        names = set()
        for symbols in self.sections_of(SECTION_DYNAMIC_SYMBOLS):
            strings = self.section_bytes(self.sections[symbols[6]])
            table = self.section_bytes(symbols)
            for offset in range(0, len(table), 24):
                name, info, _other, section_index = struct.unpack_from("<IBBH", table, offset)
                if section_index != 0 and info >> 4 == SYMBOL_GLOBAL and info & 15 == SYMBOL_FUNCTION:
                    names.add(self.string_at(strings, name))
        return names


class SharedLibraryTests(unittest.TestCase):
    def setUp(self):
        self.packages = built_packages()
        if not self.packages:
            self.skipTest("no sqlite3 package built (make port-sqlite3 with the C toolchain)")

    def test_shared_library_and_links(self):
        for processor, path in self.packages:
            with self.subTest(package=os.path.basename(path)):
                reader = PackageReader(path)
                try:
                    version = reader.manifest.version
                    files = {entry.path for entry in reader.manifest.files}
                    links = {entry.path: entry.target for entry in reader.manifest.links}
                    library = f"{LIBRARY_FOLDER}/libsqlite3.so.{version}"
                    self.assertIn(library, files)
                    self.assertIn(f"{LIBRARY_FOLDER}/libsqlite3.a", files)
                    self.assertEqual(links.get(f"{LIBRARY_FOLDER}/libsqlite3.so.0"), f"libsqlite3.so.{version}")
                    self.assertEqual(links.get(f"{LIBRARY_FOLDER}/libsqlite3.so"), f"libsqlite3.so.{version}")
                    elf = Elf64(reader.read(library))
                    self.assertEqual(elf.kind, 3, "a shared object (ET_DYN)")
                    self.assertEqual(elf.machine, ELF_PROCESSORS[processor])
                    self.assertEqual(elf.soname(), "libsqlite3.so.0")
                    exported = elf.exported_functions()
                    for name in ("sqlite3_libversion", "sqlite3_open_v2", "sqlite3_prepare_v2", "sqlite3_close"):
                        self.assertIn(name, exported)
                finally:
                    reader.close()


if __name__ == "__main__":
    unittest.main()
