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
"""The module loader's host test (docs/architecture/module-loader.md, "Tests").

  run-module-loader-test.py TEST_PROGRAM WORK_DIRECTORY [OBJECT...]

For each sample (the assembly files beside this script, and any OBJECT
given: a real module's object), ModuleLoaderTest lays the object out in
the module area, resolves its kernel symbols from made-up addresses and
applies its relocations. Then:

  amd64: GNU ld links the same object with every section at the place
  the loader gave it and the same symbol addresses; the two blocks must
  be equal byte for byte.
  arm64: every relocated field is decoded here and must lead to its
  symbol (through the module's address table or veneer where the
  loader made one); ld would build its own GOT and stubs.

And the refusals: a value that does not fit its field, an unknown
symbol, and malformed files (each must be refused, none may crash).
"""
import os
import struct
import subprocess
import sys

HERE = os.path.dirname(os.path.abspath(__file__))
BASE = 0xFFFFFFFFC0010000
KERNEL_START = 0xFFFFFFFF80100000

failures = []
checks = 0


def check(condition, text):
    global checks
    checks += 1
    if not condition:
        failures.append(text)
        print('FAILED: ' + text)


class Elf:
    def __init__(self, path):
        with open(path, 'rb') as stream:
            self.data = stream.read()
        data = self.data
        (self.machine,) = struct.unpack_from('<H', data, 18)
        section_offset, = struct.unpack_from('<Q', data, 40)
        entry_size, count, names = struct.unpack_from('<HHH', data, 58)
        self.sections = []
        for index in range(count):
            fields = struct.unpack_from('<IIQQQQIIQQ', data, section_offset + index * entry_size)
            self.sections.append({'name_offset': fields[0], 'type': fields[1], 'flags': fields[2],
                                  'offset': fields[4], 'size': fields[5], 'link': fields[6],
                                  'info': fields[7], 'entsize': fields[9]})
        name_table = self.sections[names]
        for section in self.sections:
            section['name'] = self.string(name_table, section['name_offset'])
        self.symbols = []
        for section in self.sections:
            if section['type'] == 2:
                strings = self.sections[section['link']]
                for index in range(section['size'] // 24):
                    name, info, other, shndx, value, size = struct.unpack_from(
                        '<IBBHQQ', data, section['offset'] + index * 24)
                    self.symbols.append({'name': self.string(strings, name), 'bind': info >> 4,
                                         'shndx': shndx, 'value': value})

    def string(self, table, offset):
        start = table['offset'] + offset
        end = self.data.index(b'\0', start)
        return self.data[start:end].decode()

    def relocations(self):
        for section in self.sections:
            if section['type'] != 4:
                continue
            for index in range(section['size'] // 24):
                offset, info, addend = struct.unpack_from('<QQq', self.data, section['offset'] + index * 24)
                yield section['info'], offset, info & 0xFFFFFFFF, info >> 32, addend

    def undefined(self):
        return sorted({symbol['name'] for symbol in self.symbols[1:]
                       if symbol['shndx'] == 0 and symbol['name']})


def run(arguments):
    completed = subprocess.run(arguments, capture_output=True, text=True)
    return completed.returncode, completed.stdout + completed.stderr


def write_symbols(path, names, skip=()):
    addresses = {}
    with open(path, 'w') as stream:
        for index, name in enumerate(names):
            if name in skip:
                continue
            if name == 'small_absolute':
                address = 0x1234
            else:
                address = KERNEL_START + index * 0x1230
            addresses[name] = address
            stream.write('%s %x\n' % (name, address))
    return addresses


def read_report(path):
    report = {'sections': {}, 'symbols': {}, 'veneers': {}, 'slots': {}}
    with open(path) as stream:
        for line in stream:
            words = line.split()
            if words[0] == 'section':
                report['sections'][int(words[1])] = (words[2], int(words[3], 16))
            elif words[0] == 'symbol':
                report['symbols'][int(words[1])] = int(words[2], 16)
            elif words[0] == 'veneer':
                report['veneers'][int(words[1])] = int(words[2], 16)
            elif words[0] == 'slot':
                report['slots'][int(words[1])] = int(words[2], 16)
            elif words[0] in ('base', 'size'):
                report[words[0]] = int(words[1], 16)
    return report


def link(program, work, name, object_path, machine, skip=()):
    elf = Elf(object_path)
    symbols_path = os.path.join(work, name + '.symbols')
    addresses = write_symbols(symbols_path, elf.undefined(), skip)
    output = os.path.join(work, name)
    status, text = run([program, 'link', object_path, machine, '%x' % BASE, symbols_path, output])
    return elf, addresses, output, status, text


def compare_with_ld(work, name, elf, addresses, output):
    report = read_report(output + '.txt')
    script = ['SECTIONS {']
    for index, (section_name, address) in sorted(report['sections'].items(), key=lambda item: item[1][1]):
        script.append('  %s 0x%x : { *(%s) }' % (section_name, address, section_name))
    script.append('  /DISCARD/ : { *(.note*) *(.comment) *(.eh_frame) }')
    script.append('}')
    script_path = os.path.join(work, name + '.ld')
    with open(script_path, 'w') as stream:
        stream.write('\n'.join(script) + '\n')
    linked = os.path.join(work, name + '.elf')
    arguments = ['ld', '-m', 'elf_x86_64', '-static', '-nostdlib', '--no-relax', '-z', 'max-page-size=4096',
                 '-T', script_path, '-o', linked, os.path.join(work, name + '.o')]
    for symbol, address in addresses.items():
        arguments.append('--defsym=%s=0x%x' % (symbol, address))
    status, text = run(arguments)
    check(status == 0, '%s: ld links the sample (%s)' % (name, text.strip()))
    if status != 0:
        return
    reference = Elf(linked)
    with open(output + '.bin', 'rb') as stream:
        block = stream.read()
    compared = 0
    for section in reference.sections:
        if section['type'] != 1 or not section['flags'] & 2:
            continue
        place = [address for (section_name, address) in report['sections'].values()
                 if section_name == section['name']]
        if not place:
            continue
        start = place[0] - BASE
        mine = block[start:start + section['size']]
        theirs = reference.data[section['offset']:section['offset'] + section['size']]
        check(mine == theirs, '%s: section %s as ld links it' % (name, section['name']))
        compared += 1
    check(compared > 0, '%s: sections compared with ld' % name)
    print('%s: %d sections equal to GNU ld\'s link' % (name, compared))


def sign_extend(value, bits):
    if value & (1 << (bits - 1)):
        value -= 1 << bits
    return value


def decode_arm64(name, elf, output):
    report = read_report(output + '.txt')
    with open(output + '.bin', 'rb') as stream:
        block = stream.read()
    places = {index: address for index, (_, address) in report['sections'].items()}

    def word(address, size=4):
        start = address - BASE
        return int.from_bytes(block[start:start + size], 'little')

    decoded = 0
    for section, offset, kind, symbol, addend in elf.relocations():
        if section not in places:
            continue
        place = places[section] + offset
        target = report['symbols'][symbol] + addend
        mask = (1 << 64) - 1
        instruction = word(place)
        if kind in (311, 312):
            target = report['slots'][symbol]
            check(word(target, 8) == report['symbols'][symbol], '%s: address table slot of %d' % (name, symbol))
        if kind in (282, 283) and symbol in report['veneers'] and abs(target - place) >= (1 << 27):
            veneer = report['veneers'][symbol]
            check(word(veneer) == 0x58000050 and word(veneer + 4) == 0xD61F0200 and
                  word(veneer + 8, 8) == report['symbols'][symbol], '%s: veneer of %d' % (name, symbol))
            target = veneer
        if kind == 257:
            found = word(place, 8)
        elif kind == 260:
            found = (word(place, 8) + place) & mask
        elif kind == 258:
            found = word(place)
        elif kind == 259:
            found = word(place, 2)
        elif kind == 262:
            found = (sign_extend(word(place, 2), 16) + place) & mask
        elif kind == 261:
            found = (sign_extend(word(place), 32) + place) & mask
        elif kind in (282, 283):
            found = (place + (sign_extend(instruction & 0x3FFFFFF, 26) << 2)) & mask
        elif kind in (280, 273):
            found = (place + (sign_extend((instruction >> 5) & 0x7FFFF, 19) << 2)) & mask
        elif kind == 279:
            found = (place + (sign_extend((instruction >> 5) & 0x3FFF, 14) << 2)) & mask
        elif kind == 274:
            immediate = ((instruction >> 5) & 0x7FFFF) << 2 | (instruction >> 29) & 3
            found = (place + sign_extend(immediate, 21)) & mask
        elif kind in (275, 276, 311):
            immediate = ((instruction >> 5) & 0x7FFFF) << 2 | (instruction >> 29) & 3
            found = ((place & ~0xFFF) + (sign_extend(immediate, 21) << 12)) & mask
            target &= ~0xFFF
        elif kind in (277, 278, 284, 285, 286, 299, 312):
            shift = {277: 0, 278: 0, 284: 1, 285: 2, 286: 3, 299: 4, 312: 3}[kind]
            found = ((instruction >> 10) & 0xFFF) << shift
            target &= 0xFFF
        else:
            check(False, '%s: relocation type %d not decoded by the test' % (name, kind))
            continue
        check(found == target & mask, '%s: relocation type %d at %x leads to %x (found %x)' %
              (name, kind, place, target & mask, found))
        decoded += 1
    check(decoded > 0, '%s: relocations decoded' % name)
    print('%s: %d relocated fields decoded' % (name, decoded))


def malformed_variants(data):
    """Files the loader must refuse: each a damaged copy of a good object."""
    section_offset, = struct.unpack_from('<Q', data, 40)
    entry_size, count, names = struct.unpack_from('<HHH', data, 58)

    def patched(offset, form, value):
        copy = bytearray(data)
        struct.pack_into(form, copy, offset, value)
        return bytes(copy)

    def section_field(index, field_offset):
        return section_offset + index * entry_size + field_offset

    yield 'truncated header', data[:40]
    yield 'bad magic', b'\x7fELG' + data[4:]
    yield 'executable type', patched(16, '<H', 2)
    yield '32-bit class', patched(4, '<B', 1)
    yield 'section table past the end', patched(40, '<Q', len(data) + 64)
    yield 'section count too large', patched(60, '<H', 0xFFF0)
    yield 'section names index out of range', patched(62, '<H', count + 3)
    symbol_table = None
    relocation = None
    for index in range(count):
        kind, = struct.unpack_from('<I', data, section_field(index, 4))
        if kind == 2 and symbol_table is None:
            symbol_table = index
        if kind == 4 and relocation is None:
            relocation = index
    yield 'symbol table past the end', patched(section_field(symbol_table, 24), '<Q', len(data) * 4)
    yield 'symbol table of a bad entry size', patched(section_field(symbol_table, 56), '<Q', 16)
    yield 'symbol strings index out of range', patched(section_field(symbol_table, 40), '<I', count + 5)
    yield 'relocations for a missing section', patched(section_field(relocation, 44), '<I', count + 9)
    yield 'relocations of a bad symbol table', patched(section_field(relocation, 40), '<I', 0)
    yield 'section larger than the file', patched(section_field(relocation, 32), '<Q', 1 << 40)
    symbol_offset, = struct.unpack_from('<Q', data, section_field(symbol_table, 24))
    yield 'symbol of a section out of range', patched(symbol_offset + 24 * 2 + 6, '<H', count + 7)
    yield 'symbol name past its strings', patched(symbol_offset + 24 * 2, '<I', 0x7FFFFFF0)
    yield 'section alignment over a page', patched(section_field(1, 48), '<Q', 1 << 20)
    yield 'null symbol name past its strings', patched(symbol_offset, '<I', 0x7FFFFFF0)
    # The null section's offset and size are never checked against the
    # file: a string table there must not be read.
    null_strings = bytearray(patched(section_field(symbol_table, 40), '<I', 0))
    struct.pack_into('<I', null_strings, section_field(0, 4), 3)
    struct.pack_into('<QQ', null_strings, section_field(0, 24), 1 << 40, 16)
    yield 'symbol strings in the null section', bytes(null_strings)
    yield 'section 0 not the null section', patched(section_field(0, 4), '<I', 1)
    executable_data = bytearray(data)
    for index in range(count):
        kind, flags = struct.unpack_from('<IQ', data, section_field(index, 4))
        if kind == 1 and flags & 2 and flags & 1:
            struct.pack_into('<Q', executable_data, section_field(index, 8), flags | 4)
            break
    yield 'a section both writable and executable', bytes(executable_data)


def main():
    if len(sys.argv) < 3:
        print(__doc__)
        return 1
    program = os.path.abspath(sys.argv[1])
    work = os.path.abspath(sys.argv[2])
    os.makedirs(work, exist_ok=True)

    samples = [('sample-amd64', 'as', 'amd64'), ('sample-arm64', 'aarch64-linux-gnu-as', 'arm64'),
               ('sample-amd64-far', 'as', 'amd64')]
    objects = {}
    for name, assembler, machine in samples:
        object_path = os.path.join(work, name + '.o')
        status, text = run([assembler, '-o', object_path, os.path.join(HERE, name + '.s')])
        if status != 0 and assembler != 'as':
            print('%s: %s not found, sample skipped' % (name, assembler))
            continue
        check(status == 0, '%s assembles (%s)' % (name, text.strip()))
        objects[name] = object_path

    elf, addresses, output, status, text = link(program, work, 'sample-amd64', objects['sample-amd64'], 'amd64')
    check(status == 0, 'sample-amd64 links: ' + text.strip())
    if status == 0:
        compare_with_ld(work, 'sample-amd64', elf, addresses, output)

    if 'sample-arm64' in objects:
        elf, addresses, output, status, text = link(program, work, 'sample-arm64', objects['sample-arm64'], 'arm64')
        check(status == 0, 'sample-arm64 links: ' + text.strip())
        if status == 0:
            decode_arm64('sample-arm64', elf, output)
            report = read_report(output + '.txt')
            check(len(report['veneers']) == 1, 'sample-arm64: one veneer (kernel_routine)')
            check(len(report['slots']) == 2, 'sample-arm64: two address table slots')

    for index, object_path in enumerate(sys.argv[3:]):
        name = 'object-%d' % index
        copy = os.path.join(work, name + '.o')
        with open(object_path, 'rb') as source, open(copy, 'wb') as target:
            target.write(source.read())
        machine = 'arm64' if Elf(copy).machine == 183 else 'amd64'
        elf, addresses, output, status, text = link(program, work, name, copy, machine)
        check(status == 0, '%s (%s) links: %s' % (name, object_path, text.strip()))
        if status == 0 and machine == 'arm64':
            decode_arm64(name, elf, output)
        elif status == 0:
            compare_with_ld(work, name, elf, addresses, output)

    elf, addresses, output, status, text = link(program, work, 'sample-amd64-far', objects['sample-amd64-far'],
                                                 'amd64')
    check(status == 2 and 'refused: relocation' in text and '32-bit' in text,
          'a kernel address in a 32-bit field is refused: ' + text.strip())

    elf, addresses, output, status, text = link(program, work, 'sample-amd64-unknown', objects['sample-amd64'],
                                                 'amd64', skip=('kernel_routine',))
    check(status == 2 and 'refused: unknown symbol kernel_routine' in text,
          'an unknown symbol is refused: ' + text.strip())

    status, text = run([program, 'open', objects['sample-amd64'], 'arm64'])
    check(status == 2 and 'refused' in text, 'an amd64 object is refused on arm64: ' + text.strip())

    with open(objects['sample-amd64'], 'rb') as stream:
        good = stream.read()
    for description, variant in malformed_variants(good):
        path = os.path.join(work, 'malformed.o')
        with open(path, 'wb') as stream:
            stream.write(variant)
        status, text = run([program, 'link', path, 'amd64', '%x' % BASE,
                            os.path.join(work, 'sample-amd64.symbols'), os.path.join(work, 'malformed')])
        check(status == 2 and 'refused' in text, 'malformed (%s) is refused: %s' % (description, text.strip()))

    status, text = run([program, 'rules'])
    check(status == 0, 'match rules read back: ' + text.strip().splitlines()[-1])

    status, text = run([program, 'index', os.path.join(HERE, 'sample.index')])
    check(status == 0, 'the sample index is read: ' + text.strip())
    expected = ['interface 3f09a1c2d4e5b6a7',
                'module usb-video class demand file usb-video.fmod depends usb-video-core rules 1',
                'module e1000 class demand file e1000.fmod rules 2',
                'module usb-gamepads class demand file usb-gamepads.fmod depends usb-core depends hid-core '
                'firmware none/never.bin rules 2',
                '  rule usb usb:v045Ep028E device',
                'module usb-video-core class boot file usb-video-core.fmod rules 0',
                'module intel-thermal class disabled rules 5',
                '  rule dt dt:brcm,bcm2712-pcie']
    for line in expected:
        check(line in text.splitlines(), 'the sample index has "%s"' % line)

    bad_indexes = [('unknown key', 'module a\nweight 3\n'),
                   ('line before a module', 'file a.fmod\n'),
                   ('bad class', 'module a\nclass sometimes\n'),
                   ('bad bus', 'module a\nrule isa isa:0060\n'),
                   ('bad rule', 'module a\nrule pci usb:v1234p5678\n'),
                   ('device on a pci rule', 'module a\nrule pci pci:v8086d1234 device\n'),
                   ('module twice', 'module a\nmodule a\n'),
                   ('bad interface', 'interface 12XY\nmodule a\n'),
                   ('too many words', 'module a b\n'),
                   ('too many dependencies', 'module a\n' + 'depends b\n' * 9)]
    for description, contents in bad_indexes:
        path = os.path.join(work, 'bad.index')
        with open(path, 'w') as stream:
            stream.write(contents)
        status, text = run([program, 'index', path])
        check(status == 2 and 'refused: line' in text, 'index with a %s is refused: %s' % (description, text.strip()))

    print('module loader host test: %d checks, %d failed' % (checks, len(failures)))
    return 1 if failures else 0


if __name__ == '__main__':
    sys.exit(main())
