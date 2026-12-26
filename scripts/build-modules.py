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
"""The kernel's modules: what the kernel build does around the compiler
(docs/architecture/module-loader.md, "The build").

    build-modules.py plan --arch ARCH --builtin LIST --generated DIR
        --kernel-objects DIR [--unit-directory DIR]...
      Before the kernel is compiled: which modules are built in
      (BUILTIN=, "all", or none), written as {$define BUILTIN_NAME} for
      Io.BuiltinDrivers (builtin-modules.inc), the KPI and library units
      the kernel must carry for its modules (interface-units.inc), and
      the plan (modules-plan.json). The objects of units that are in a
      module now, not in the kernel, are removed from the kernel's
      object folder (the link takes every object there).

    build-modules.py build --plan FILE --fpc FPC --flags FLAGS
        --kernel-objects DIR --rtl DIR --output DIR --version VERSION
        --key FILE --exports FILE [--nm NM --ld LD --objcopy OBJCOPY
        --as AS]
      After the kernel is compiled, before it is linked: the export
      table (the KPI's symbols, as kpi-check allows them, by the hash of
      their names) with the interface version and the signing key, as
      assembly for the link; then each module that is not built in:
      its units compiled against the kernel's, linked with ld -r, its
      debug information stripped, every symbol it leaves undefined
      checked against the export table (modpost's check), its
      .fpos.init, .fpos.manifest and .fpos.signature added; and the
      index, OUTPUT/lib/modules/VERSION/modules.index.

The signing key is made on the first build (as Linux's
certs/signing_key.pem): an Ed25519 seed in --key, its public key in
the same name with .public. MODULE_SIGNING_KEY= in the Makefile names
another.
"""
import argparse
import hashlib
import json
import os
import shlex
import struct
import subprocess
import sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import kernel_modules  # noqa: E402
import importlib.util  # noqa: E402
from portstool import ed25519  # noqa: E402

ROOT = kernel_modules.ROOT
INIT_MAGIC = b'FINI'
SIGNATURE_MAGIC = b'FSIG'
SIGNATURE_SIZE = 80
EXPORT_MAGIC = b'KEXP'
ROOT_UNIT = 'FposModuleRoots'
INIT_KIND_UNIT_INITIALIZATION = 1
INIT_KIND_UNIT_FINALIZATION = 2
INIT_KIND_ENTRY = 3


def fail(message):
    print('build-modules: ' + message, file=sys.stderr)
    sys.exit(1)


def write_if_changed(path, text):
    """Leaves an unchanged file alone, so the compiler sees no new
    include and recompiles nothing."""
    try:
        with open(path, encoding='utf-8') as stream:
            if stream.read() == text:
                return
    except FileNotFoundError:
        pass
    with open(path, 'w', encoding='utf-8') as stream:
        stream.write(text)


def name_hash(name):
    """FNV-1a, 64 bits, of a symbol's name (Modules.ExportTable)."""
    value = 0xCBF29CE484222325
    for byte in name.encode():
        value ^= byte
        value = (value * 0x100000001B3) & 0xFFFFFFFFFFFFFFFF
    return value


# --- plan --------------------------------------------------------------


def unit_is_for_arch(unit, directories):
    folder = os.path.relpath(os.path.dirname(unit.path), ROOT)
    return folder in directories


def plan(arguments):
    kpi = kernel_modules.load_kpi()
    modules, problems = kernel_modules.read_module_list()
    owner, unit_problems = kernel_modules.module_units(modules, kpi)
    problems += unit_problems
    if problems:
        fail('\n'.join(problems))
    directories = set(arguments.unit_directory)
    wanted = [word for word in arguments.builtin.replace(',', ' ').split() if word]
    names = {module.name for module in modules}
    for word in wanted:
        if word != 'all' and word not in names:
            fail(f'BUILTIN= names {word}, which is no module of kernel/modules.list')
    os.makedirs(arguments.generated, exist_ok=True)

    # Built in: what BUILTIN= names, and the library modules those
    # depend on (a built-in driver cannot call into a module: as
    # Kconfig's "select", the library comes in with it).
    by_name = {module.name: module for module in modules}
    present = [module for module in modules if arguments.arch in module.arches]
    builtin_names = {module.name for module in present
                     if module.test is None and ('all' in wanted or module.name in wanted)}
    pending = sorted(builtin_names)
    while pending:
        name = pending.pop()
        for other in by_name[name].depends:
            if other not in builtin_names:
                if arguments.arch not in by_name[other].arches:
                    fail(f'module {name} depends on {other}, which is no module on {arguments.arch}')
                print(f'build-modules: {other} is built in too: {name}, built in, depends on it')
                builtin_names.add(other)
                pending.append(other)
    lines = ['{ Written by scripts/build-modules.py: the modules built into the kernel (BUILTIN=). }']
    entries = []
    for module in ordered_by_dependencies(present):
        builtin = module.name in builtin_names
        if builtin:
            lines.append('{$define ' + module.define() + '}')
        for other in module.depends:
            if arguments.arch not in by_name[other].arches:
                fail(f'module {module.name} depends on {other}, which is no module on {arguments.arch}')
        entries.append({'name': module.name, 'builtin': builtin, 'description': module.description,
                        'roots': module.roots, 'units': [unit.name for unit in module.units],
                        'paths': [unit.path for unit in module.units], 'entries': module.entries,
                        'class': module.load_class, 'rules': module.rules, 'firmware': module.firmware,
                        'test': module.test, 'library': module.is_library, 'safe': module.safe,
                        'depends': [other for other in module.depends if other not in builtin_names]})
    write_if_changed(os.path.join(arguments.generated, 'builtin-modules.inc'), '\n'.join(lines) + '\n')
    # For Modules.BootSet: the boot set this kernel expects from the
    # loader (its boot class modules that are not built in, in the
    # boot-set file's order) and the modules built into it.
    expected = ' '.join(entry['name'] for entry in entries if entry['class'] == 'boot' and not entry['builtin'])
    built_in = ' '.join(entry['name'] for entry in entries if entry['builtin'])
    write_if_changed(os.path.join(arguments.generated, 'boot-set-modules.inc'),
                     '{ Written by scripts/build-modules.py: the boot set this kernel expects, the modules '
                     'built into it. }\n'
                     f"  ExpectedBootSetText: PChar = '{expected}';\n"
                     f"  BuiltinModulesText: PChar = '{built_in}';\n")

    # The KPI and library units, whether the kernel's own code uses them
    # or not: a module may.
    units = kpi.find_units()
    list_entries, _ = kpi.read_list(kpi.LIST)
    table = units[kpi.BUILTIN_TABLE][0]
    already = {used.lower() for used in kpi.uses_clauses(table.words)}
    # A library module's units are the module's, not the kernel's,
    # unless it is built in.
    in_modules = {key for key, name in owner.items() if name not in builtin_names}
    interface_units = []
    for key, entry in sorted(list_entries.items(), key=lambda item: item[1][3]):
        found = units.get(key)
        if not found or key in already or key in ('system', 'objpas') or key in in_modules:
            continue
        if not unit_is_for_arch(found[0], directories):
            continue
        if found[0].path.startswith(kpi.RUNTIME):
            continue
        interface_units.append(found[0].name)
    text = '{ Written by scripts/build-modules.py: the units the kernel carries for its modules. }\n'
    text += ''.join(f'  {name},\n' for name in interface_units)
    write_if_changed(os.path.join(arguments.generated, 'interface-units.inc'), text)

    for entry in entries:
        if entry['builtin']:
            continue
        for name in entry['units']:
            for extension in ('.o', '.ppu'):
                path = os.path.join(arguments.kernel_objects, name + extension)
                if os.path.exists(path):
                    os.remove(path)
    with open(os.path.join(arguments.generated, 'modules-plan.json'), 'w', encoding='utf-8') as stream:
        json.dump({'arch': arguments.arch, 'modules': entries, 'interface_units': interface_units}, stream, indent=1)


def ordered_by_dependencies(modules):
    """The modules in the list's order, each after the library modules
    it depends on."""
    by_name = {module.name: module for module in modules}
    order = []

    def visit(module):
        if module in order:
            return
        for other in module.depends:
            if other in by_name:
                visit(by_name[other])
        order.append(module)
    for module in modules:
        visit(module)
    return order


# --- the export table -------------------------------------------------------


def read_ppu_checksums(path):
    with open(path, 'rb') as stream:
        header = stream.read(40)
    if header[:3] != b'PPU':
        fail(f'{path}: not a compiled unit')
    return struct.unpack_from('<III', header, 20) + struct.unpack_from('<I', header, 36)


def defined_symbols(nm, path):
    output = subprocess.run([nm, '--defined-only', '-g', path], capture_output=True, text=True, check=True).stdout
    names = []
    for line in output.split('\n'):
        words = line.split()
        if len(words) >= 3 and not words[-1].startswith('DBG_'):
            names.append(words[-1])
    return names


def export_set(arguments, kpi):
    """({symbol: unit name}, interface version, [unit names])."""
    units = kpi.find_units()
    entries, _ = kpi.read_list(kpi.LIST)
    checker = kpi.Checker(units, entries)
    exports = {}
    version = hashlib.sha256()
    exported_units = []
    for key, (name, kind, listed, number, spelled) in sorted(entries.items(), key=lambda item: item[1][3]):
        found = units.get(key)
        if not found:
            continue
        unit = found[0]
        obj = os.path.join(arguments.kernel_objects, unit.name + '.o')
        ppu = os.path.join(arguments.kernel_objects, unit.name + '.ppu')
        if not os.path.exists(obj) or not os.path.exists(ppu):
            continue
        exported_units.append(unit.name)
        checksums = read_ppu_checksums(ppu)
        version.update(f'{unit.name}:{checksums[1]:08x}:{checksums[3]:08x}\n'.encode())
        routines, variables = checker.symbols_of(key) if listed is not None else (set(), set())
        for symbol in defined_symbols(arguments.nm, obj):
            if listed is not None:
                parsed = kpi.parse_symbol(symbol)
                if parsed and parsed[2] and parsed[1] in (routines | variables) and parsed[1] not in listed:
                    continue
            exports[symbol] = unit.name
    for runtime in ('system', 'objpas'):
        ppu = os.path.join(arguments.rtl, runtime + '.ppu')
        if os.path.exists(ppu):
            checksums = read_ppu_checksums(ppu)
            version.update(f'{runtime}:{checksums[1]:08x}:{checksums[3]:08x}\n'.encode())
    for symbol in defined_symbols(arguments.nm, os.path.join(arguments.rtl, 'system.o')):
        exports[symbol] = 'System'
    return exports, int.from_bytes(version.digest()[:8], 'little'), exported_units


def signing_key(path):
    public_path = path + '.public'
    if not os.path.exists(path):
        os.makedirs(os.path.dirname(os.path.abspath(path)), exist_ok=True)
        ed25519.write_key_pair(path, public_path)
        print(f'build-modules: made a new module signing key, {os.path.relpath(path, ROOT)}')
    seed = ed25519.read_secret_seed(path)
    public = ed25519.public_key(seed)
    return seed, public, hashlib.sha256(public).digest()[:8]


def write_exports(arguments, exports, interface, public, key_id, arch):
    hashes = {}
    for symbol in exports:
        value = name_hash(symbol)
        if value in hashes:
            fail(f'the export table\'s hashes of {symbol} and {hashes[value]} are equal')
        hashes[value] = symbol
    section_type = '%progbits' if arch == 'arm64' else '@progbits'
    lines = ['# Written by scripts/build-modules.py: the kernel\'s export table (Modules.ExportTable).',
             f'\t.section .rodata.kernel_exports,"a",{section_type}',
             '\t.balign 8',
             '\t.globl KERNEL_EXPORT_TABLE',
             'KERNEL_EXPORT_TABLE:',
             '\t.ascii "KEXP"',
             '\t.long 1',
             f'\t.quad 0x{interface:016x}',
             f'\t.quad {len(hashes)}',
             '\t.byte ' + ', '.join(str(byte) for byte in public),
             '\t.byte ' + ', '.join(str(byte) for byte in key_id),
             '\t.balign 8']
    for value in sorted(hashes):
        lines.append(f'\t.quad 0x{value:016x}, "{hashes[value]}"')
    with open(arguments.exports, 'w', encoding='utf-8') as stream:
        stream.write('\n'.join(lines) + '\n')


# --- modules ----------------------------------------------------------------


def run(command, what):
    completed = subprocess.run(command, capture_output=True, text=True)
    if completed.returncode != 0:
        fail(f'{what} failed:\n{" ".join(shlex.quote(word) for word in command)}\n{completed.stdout}{completed.stderr}')
    return completed.stdout


def entry_symbol(unit, routine):
    return f'{unit.upper()}_$$_{routine.upper()}'


def initialization_order(module, kpi):
    """The module's units, each after the module's units it uses."""
    units = {unit.lower(): unit for unit in module['units']}
    found = kpi.find_units()
    order = []
    visiting = set()

    def visit(key):
        if key in order or key in visiting:
            return
        visiting.add(key)
        for used in kpi.uses_clauses(found[key][0].words):
            if used.lower() in units:
                visit(used.lower())
        order.append(key)

    for key in units:
        visit(key)
    return [units[key] for key in order]


def write_init(module, path, defined, arch, kpi):
    section_type = '%progbits' if arch == 'arm64' else '@progbits'
    records = []
    for unit in initialization_order(module, kpi):
        symbol = 'INIT$_$' + unit.upper()
        if symbol in defined:
            records.append((INIT_KIND_UNIT_INITIALIZATION, 0, symbol))
    for stage, unit, routine in module['entries']:
        symbol = entry_symbol(unit, routine)
        if symbol not in defined:
            fail(f'module {module["name"]}: its entry {unit}.{routine} is no routine of it ({symbol})')
        records.append((INIT_KIND_ENTRY, kernel_modules.STAGES.index(stage), symbol))
    for unit in reversed(initialization_order(module, kpi)):
        symbol = 'FINALIZE$_$' + unit.upper()
        if symbol in defined:
            records.append((INIT_KIND_UNIT_FINALIZATION, 0, symbol))
    lines = [f'\t.section .fpos.init,"a",{section_type}', '\t.balign 8', '\t.ascii "FINI"', '\t.long 1',
             f'\t.long {len(records)}', '\t.long 0']
    for kind, stage, symbol in records:
        lines.append(f'\t.long {kind}, {stage}')
        lines.append(f'\t.quad "{symbol}"')
    with open(path, 'w', encoding='utf-8') as stream:
        stream.write('\n'.join(lines) + '\n')


def loader_limit(name):
    """A manifest limit from the kernel's module loader, so the build
    refuses what the loader would refuse at boot."""
    import re
    path = os.path.join(os.path.dirname(os.path.dirname(os.path.abspath(__file__))),
                        'kernel', 'modules', 'Modules.Loader.pas')
    with open(path, encoding='utf-8') as stream:
        found = re.search(r'^\s*' + name + r'\s*=\s*(\d+)\s*;', stream.read(), re.M)
    if not found:
        fail(f'{name} not found in {path}')
    return int(found.group(1))


def check_manifest(module, text):
    rules = len(module['rules'])
    if rules > loader_limit('MaximumManifestRules'):
        fail(f'module {module["name"]}: {rules} rules, more than the loader\'s MaximumManifestRules '
             f'({loader_limit("MaximumManifestRules")}); it would be refused at boot')
    size = len(text.encode('utf-8'))
    if size > loader_limit('MaximumManifestBytes'):
        fail(f'module {module["name"]}: a manifest of {size} bytes, more than the loader\'s '
             f'MaximumManifestBytes ({loader_limit("MaximumManifestBytes")}); it would be refused at boot')
    for key, limit in (('depends', 8), ('firmware', 8)):
        if len(module.get(key, [])) > limit:
            fail(f'module {module["name"]}: more than {limit} {key} lines; it would be refused at boot')


def manifest_text(module, interface, version):
    lines = [f'module {module["name"]}', f'file {module["name"]}.fmod', f'class {module["class"]}']
    if module['description']:
        lines.append('description ' + module['description'])
    lines.append(f'version {version}')
    if module.get('library'):
        lines.append('library')
    if module.get('safe'):
        lines.append('safe')
    for other in module.get('depends', []):
        lines.append('depends ' + other)
    for path in module['firmware']:
        lines.append('firmware ' + path)
    for rule in module['rules']:
        lines.append('rule ' + ' '.join(rule))
    return f'interface {interface:016X}\n' + '\n'.join(lines) + '\n'


def elf_sections(data):
    section_offset, = struct.unpack_from('<Q', data, 40)
    entry_size, count, names = struct.unpack_from('<HHH', data, 58)
    sections = []
    for index in range(count):
        fields = struct.unpack_from('<IIQQQQIIQQ', data, section_offset + index * entry_size)
        sections.append(fields)
    name_table = sections[names]
    result = {}
    for fields in sections:
        start = name_table[4] + fields[0]
        name = data[start:data.index(b'\0', start)].decode()
        result[name] = (fields[4], fields[5])
    return result


def sign(path, seed, key_id, damage):
    with open(path, 'rb') as stream:
        data = bytearray(stream.read())
    offset, size = elf_sections(bytes(data))['.fpos.signature']
    if size != SIGNATURE_SIZE:
        fail(f'{path}: the signature section is {size} bytes')
    data[offset:offset + size] = bytes(size)
    signature = ed25519.sign(seed, bytes(data))
    data[offset:offset + size] = SIGNATURE_MAGIC + bytes([1, 1, 0, 0]) + key_id + signature
    if damage:
        data[offset + 20] ^= 0x40
    with open(path, 'wb') as stream:
        stream.write(data)


def undefined_symbols(nm, path):
    output = subprocess.run([nm, '-u', path], capture_output=True, text=True, check=True).stdout
    return [line.split()[-1] for line in output.split('\n') if line.split()]


def build_module(arguments, module, exports, interface, seed, key_id, kpi, install, library_symbols):
    """Builds one module; returns its manifest's text and the symbols
    it defines (which a library offers its dependents)."""
    name = module['name']
    work = os.path.join(arguments.output, 'units', name)
    os.makedirs(work, exist_ok=True)
    for stale in os.listdir(work):
        if stale.endswith(('.o', '.ppu', '.s')):
            os.remove(os.path.join(work, stale))
    flags = [word for word in shlex.split(arguments.flags) if not word.startswith('-FU')]
    # The compiler looks for a unit's source in the main file's folder
    # before it looks for compiled units: a root compiled where it lies
    # would have the kernel's units beside it compiled again. So the
    # roots are compiled through a unit of their own here (not linked).
    source = os.path.join(work, 'source')
    os.makedirs(source, exist_ok=True)
    root_unit = os.path.join(source, ROOT_UNIT + '.pas')
    with open(root_unit, 'w', encoding='utf-8') as stream:
        # Every unit of the module (a library module's library units
        # are not all reached from its roots).
        stream.write(f'unit {ROOT_UNIT};\n\ninterface\n\nuses\n  ' + ',\n  '.join(module['units']) +
                     ';\n\nimplementation\n\nend.\n')
    directories = sorted({'-Fu' + os.path.dirname(path) for path in module['paths']})
    # The library modules it uses: their compiled units, from their own
    # folders (they are not in the kernel's).
    libraries = ['-Fu' + os.path.join(arguments.output, 'units', other) for other in module.get('depends', [])]
    run(shlex.split(arguments.fpc) + ['-Fu' + arguments.kernel_objects] + libraries + flags + directories +
        ['-FU' + work, root_unit], f'compiling module {name}')
    made = sorted(entry[:-2] for entry in os.listdir(work) if entry.endswith('.o') and entry != ROOT_UNIT + '.o')
    expected = sorted(module['units'])
    if made != expected:
        extra = sorted(set(made) - set(expected))
        missing = sorted(set(expected) - set(made))
        fail(f'module {name}: compiling it made {", ".join(extra) or "nothing more"} '
             f'(kernel units compiled again: is the kernel build stale?) '
             f'and not {", ".join(missing) or "nothing less"}')
    objects = [os.path.join(work, unit + '.o') for unit in made]
    linked = os.path.join(work, name + '.linked.o')
    run([arguments.ld, '-r', '-o', linked] + objects, f'linking module {name}')
    defined = set(defined_symbols(arguments.nm, linked))
    init_source = os.path.join(work, name + '.init.s')
    write_init(module, init_source, defined, kpi_arch(arguments), kpi)
    init_object = os.path.join(work, name + '.init.o')
    run(shlex.split(arguments.assembler) + ['-o', init_object, init_source], f'assembling module {name}\'s entries')
    combined = os.path.join(work, name + '.combined.o')
    run([arguments.ld, '-r', '-o', combined, linked, init_object], f'linking module {name}')

    # The routines' names for back traces (.fpos.symbols), read before
    # --strip-unneeded takes the symbols relocations do not need away;
    # their sections' indices are filled in once the file is final.
    staged = os.path.join(work, name + '.staged.o')
    run([arguments.objcopy, '--strip-debug', '-R', '.comment', '-R', '.note.GNU-stack', '-R', '.eh_frame',
         combined, staged], f'stripping module {name}')
    symbols = function_symbols(staged)
    names_module = kernel_symbol_names()
    spellings = names_module.collect_spellings(sorted({os.path.dirname(path) for path in module['paths']}))
    placeholder = os.path.join(work, name + '.symbols')
    with open(placeholder, 'wb') as stream:
        stream.write(symbols_blob(symbols, {section: 0 for section, offset, symbol in symbols}, spellings,
                                  names_module))

    test = module['test']
    manifest = os.path.join(work, name + '.manifest')
    with open(manifest, 'w', encoding='utf-8') as stream:
        text = manifest_text(module, interface, arguments.version)
        check_manifest(module, text)
        stream.write(text)
    output = os.path.join(work, name + '.fmod')
    command = [arguments.objcopy, '--strip-debug', '--strip-unneeded', '-R', '.comment', '-R', '.note.GNU-stack',
               '-R', '.eh_frame', '--add-section', '.fpos.manifest=' + manifest,
               '--set-section-flags', '.fpos.manifest=contents,readonly',
               '--add-section', '.fpos.symbols=' + placeholder,
               '--set-section-flags', '.fpos.symbols=contents,readonly']
    if test != 'unsigned':
        signature = os.path.join(work, name + '.signature')
        with open(signature, 'wb') as stream:
            stream.write(bytes(SIGNATURE_SIZE))
        command += ['--add-section', '.fpos.signature=' + signature,
                    '--set-section-flags', '.fpos.signature=contents,readonly']
    run(command + [staged, output], f'finishing module {name}')
    place_symbols(output, symbols, spellings, names_module, name)
    problems = []
    offered = set()
    for other in module.get('depends', []):
        offered |= library_symbols.get(other, set())
    for symbol in undefined_symbols(arguments.nm, output):
        if symbol in exports or symbol in offered:
            continue
        parsed = kpi.parse_symbol(symbol)
        if parsed:
            unit = parsed[0]
            problems.append(f'{symbol}: unit {unit} is not in the KPI, or this symbol of it is not exported')
        else:
            problems.append(f'{symbol}: no kernel unit exports it')
    if problems and test not in ('unknown-symbol', 'outside-kpi'):
        fail(f'module {name} uses what the kernel does not export:\n  ' + '\n  '.join(problems))

    if test != 'unsigned':
        sign(output, seed, key_id, damage=test == 'bad-signature')
    with open(output, 'rb') as stream:
        install_if_changed(os.path.join(install, name + '.fmod'), stream.read())
    defined_here = set(defined_symbols(arguments.nm, output)) if module.get('library') else set()
    return manifest_text(module, interface, arguments.version).split('\n', 1)[1], defined_here


# --- the module's symbols (.fpos.symbols) --------------------------------

SYMBOLS_MAGIC = b'MSYM'
SYMBOLS_HEADER = '<4s5I'
SYMBOLS_ENTRY = '<4I'
NO_UNIT = 0xFFFFFFFF
SHF_EXECINSTR = 0x4
SHT_SYMTAB = 2
STT_FUNC = 2


def kernel_symbol_names():
    """scripts/make-kernel-symbols.py, whose demangling the kernel's own
    table uses: a module's routines are named the same way."""
    spec = importlib.util.spec_from_file_location(
        'make_kernel_symbols', os.path.join(os.path.dirname(os.path.abspath(__file__)), 'make-kernel-symbols.py'))
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


def elf_section_list(data):
    """[(name, type, flags, offset, size, link)] of an ELF64 little endian file."""
    section_offset = struct.unpack_from('<Q', data, 0x28)[0]
    entry_size, count, names_index = struct.unpack_from('<HHH', data, 0x3A)
    raw = []
    for index in range(count):
        fields = struct.unpack_from('<IIQQQQIIQQ', data, section_offset + index * entry_size)
        raw.append(fields)
    names_offset = raw[names_index][4]

    def name_at(offset):
        end = data.index(b'\0', names_offset + offset)
        return data[names_offset + offset:end].decode('ascii', 'replace')
    return [(name_at(fields[0]), fields[1], fields[2], fields[4], fields[5], fields[6]) for fields in raw]


def function_symbols(path):
    """[(section name, offset, symbol)] of the code symbols in path."""
    with open(path, 'rb') as stream:
        data = stream.read()
    sections = elf_section_list(data)
    found = []
    for name, kind, flags, offset, size, link in sections:
        if kind != SHT_SYMTAB:
            continue
        strings_offset = sections[link][3]
        for position in range(offset + 24, offset + size, 24):
            name_offset, info, other, section, value, length = struct.unpack_from('<IBBHQQ', data, position)
            if (info & 0xF) != STT_FUNC or section == 0 or section >= len(sections):
                continue
            if not (sections[section][2] & SHF_EXECINSTR):
                continue
            end = data.index(b'\0', strings_offset + name_offset)
            symbol = data[strings_offset + name_offset:end].decode('ascii', 'replace')
            found.append((sections[section][0], value, symbol))
    return found


def symbols_blob(symbols, section_index, spellings, names_module):
    """The .fpos.symbols contents: one entry a routine (the decorated
    Pascal name preferred where several name one address)."""
    chosen = {}
    for section, offset, symbol in symbols:
        key = (section, offset)
        current = chosen.get(key)
        if current is None or (('_$$_' in symbol) and ('_$$_' not in current)) or \
                ((('_$$_' in symbol) == ('_$$_' in current)) and symbol < current):
            chosen[key] = symbol
    names = bytearray()
    interned = {}

    def intern(text):
        if text not in interned:
            interned[text] = len(names)
            names.extend(text.encode('ascii', 'replace') + b'\0')
        return interned[text]

    entries = bytearray()
    for (section, offset), symbol in sorted(chosen.items()):
        unit, routine = names_module.demangle(symbol)
        unit = names_module.spell(unit, spellings)
        routine = names_module.spell(routine, spellings)
        entries.extend(struct.pack(SYMBOLS_ENTRY, section_index[section], offset,
                                   NO_UNIT if unit is None else intern(unit), intern(routine)))
    if not names:
        names.extend(b'\0')
    header_size = struct.calcsize(SYMBOLS_HEADER)
    header = struct.pack(SYMBOLS_HEADER, SYMBOLS_MAGIC, 1, len(chosen), header_size,
                         header_size + len(entries), len(names))
    return header + bytes(entries) + bytes(names)


def unique_section_index(path):
    """Section name -> index in path; a name used twice maps to None."""
    with open(path, 'rb') as stream:
        sections = elf_section_list(stream.read())
    index = {}
    for position, (name, kind, flags, offset, size, link) in enumerate(sections):
        index[name] = None if name in index else position
    return index


def place_symbols(path, symbols, spellings, names_module, module_name):
    """Fills the .fpos.symbols placeholder of path with the entries'
    final section indices (the same size: only the indices change)."""
    index = unique_section_index(path)
    missing = sorted({section for section, offset, symbol in symbols if index.get(section) is None})
    if missing:
        fail(f'module {module_name}: code sections not found once in the module: {", ".join(missing[:5])}')
    blob = symbols_blob(symbols, index, spellings, names_module)
    with open(path, 'r+b') as stream:
        data = stream.read()
        sections = elf_section_list(data)
        for name, kind, flags, offset, size, link in sections:
            if name == '.fpos.symbols':
                if size != len(blob):
                    fail(f'module {module_name}: .fpos.symbols changed size')
                stream.seek(offset)
                stream.write(blob)
                return
    fail(f'module {module_name}: no .fpos.symbols section')


changed_files = []


def install_if_changed(path, data):
    """Writes data unless the file holds it already, so the system
    disk is made again only when a module changed."""
    try:
        with open(path, 'rb') as stream:
            if stream.read() == data:
                return
    except FileNotFoundError:
        pass
    with open(path, 'wb') as stream:
        stream.write(data)
    changed_files.append(path)


def kpi_arch(arguments):
    return arguments.arch


def write_boot_set(arguments, planned, interface, install):
    """The boot set (docs/architecture/boot-set.md): OUTPUT/boot/boot-set,
    the names of the boot class modules that are not built in (each
    after the libraries it depends on), and their files beside it, for
    the ESP's \\FreePascalOS\\boot (the Makefile's esp target copies
    the folder)."""
    folder = os.path.join(arguments.output, 'boot')
    os.makedirs(folder, exist_ok=True)
    names = [module['name'] for module in planned['modules'] if module['class'] == 'boot' and not module['builtin']]
    lines = ['# The boot set (docs/architecture/boot-set.md): the modules the UEFI loader reads',
             '# from this folder with the kernel, in this order, and the kernel links before',
             '# the system volume is mounted. Written by scripts/build-modules.py from',
             '# kernel/modules.list\'s class boot; each is in /lib/modules/VERSION too.',
             f'interface {interface:016X}']
    lines += [f'module {name}' for name in names]
    install_if_changed(os.path.join(folder, 'boot-set'), ('\n'.join(lines) + '\n').encode())
    for name in names:
        with open(os.path.join(install, name + '.fmod'), 'rb') as stream:
            install_if_changed(os.path.join(folder, name + '.fmod'), stream.read())
    # The boot menu's "Disable a driver..." list (boot/uefi/
    # Loader.BootMenu.pas): every module a device can bring, with its
    # description; not the test modules or those loaded only by name.
    listed = [module for module in planned['modules']
              if not module['builtin'] and module['class'] in ('boot', 'demand', 'system') and not module.get('test')
              and not module['name'].endswith('-test')]
    drivers = ['# The driver modules the boot menu offers to disable for one boot',
               '# (driver.disable=); written by scripts/build-modules.py from kernel/modules.list.']
    drivers += [f'{module["name"]} {module["description"]}'.rstrip() for module in listed]
    install_if_changed(os.path.join(folder, 'drivers'), ('\n'.join(drivers) + '\n').encode())
    kept = {name + '.fmod' for name in names} | {'boot-set', 'drivers'}
    for stale in os.listdir(folder):
        if stale not in kept:
            os.remove(os.path.join(folder, stale))
            changed_files.append(stale)


def build(arguments):
    kpi = kernel_modules.load_kpi()
    with open(arguments.plan, encoding='utf-8') as stream:
        planned = json.load(stream)
    arguments.arch = planned['arch']
    exports, interface, _ = export_set(arguments, kpi)
    seed, public, key_id = signing_key(arguments.key)
    write_exports(arguments, exports, interface, public, key_id, planned['arch'])
    install = os.path.join(arguments.output, 'lib', 'modules', arguments.version)
    os.makedirs(install, exist_ok=True)
    index = [f'# Written by scripts/build-modules.py: the modules of this kernel (Modules.Manifest).',
             f'interface {interface:016X}']
    built = 0
    library_symbols = {}
    for module in planned['modules']:
        if module['builtin']:
            continue
        text, defined_here = build_module(arguments, module, exports, interface, seed, key_id, kpi, install,
                                          library_symbols)
        library_symbols[module['name']] = defined_here
        index.append(text.rstrip('\n'))
        built += 1
    install_if_changed(os.path.join(install, 'modules.index'), ('\n'.join(index) + '\n').encode())
    write_boot_set(arguments, planned, interface, install)
    kept = {module['name'] + '.fmod' for module in planned['modules'] if not module['builtin']} | {'modules.index'}
    for stale in os.listdir(install):
        if stale not in kept:
            os.remove(os.path.join(install, stale))
            changed_files.append(stale)
    stamp = os.path.join(arguments.output, 'modules.stamp')
    if changed_files or not os.path.exists(stamp):
        with open(stamp, 'w', encoding='utf-8') as stream:
            stream.write(f'interface {interface:016X}\n')
    builtin = sum(1 for module in planned['modules'] if module['builtin'])
    print(f'build-modules: {built} modules built, {builtin} built in, {len(exports)} symbols exported, '
          f'interface {interface:016X}')


def main():
    parser = argparse.ArgumentParser(description=__doc__.split('\n')[0])
    commands = parser.add_subparsers(dest='command', required=True)
    planning = commands.add_parser('plan')
    planning.add_argument('--arch', required=True)
    planning.add_argument('--builtin', default='')
    planning.add_argument('--generated', required=True)
    planning.add_argument('--kernel-objects', required=True)
    planning.add_argument('--unit-directory', action='append', default=[])
    building = commands.add_parser('build')
    building.add_argument('--plan', required=True)
    building.add_argument('--fpc', required=True)
    building.add_argument('--flags', required=True)
    building.add_argument('--kernel-objects', required=True)
    building.add_argument('--rtl', required=True)
    building.add_argument('--output', required=True)
    building.add_argument('--version', required=True)
    building.add_argument('--key', required=True)
    building.add_argument('--exports', required=True)
    building.add_argument('--nm', default='nm')
    building.add_argument('--ld', default='ld')
    building.add_argument('--objcopy', default='objcopy')
    building.add_argument('--as', dest='assembler', default='as')
    arguments = parser.parse_args()
    if arguments.command == 'plan':
        plan(arguments)
    else:
        build(arguments)


if __name__ == '__main__':
    main()
