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
"""The kernel's modules as kernel/modules.list defines them
(docs/architecture/module-loader.md, "Which units a module is").

A module is named, has root units, and is every driver unit its roots
reach through the uses clauses without crossing a library unit
([library] in kernel/programming-interface.list) or a KPI unit: so each
driver unit is in one module at most, and a unit two modules reach must
be a library. Shared by scripts/build-modules.py (the build) and
scripts/check-kpi.py (a module is a driver group).

The list's lines:

    module NAME
    description WORDS...
    roots UNIT...                    the units the module is made from
    entry STAGE UNIT ROUTINE         called at load, in the order given
    class demand|boot|disabled       (default demand)
    arch amd64|arm64...              (default both)
    rule BUS TEXT [device]           a match rule (Io.MatchRuleText)
    firmware PATH
    test unknown-symbol|outside-kpi|bad-signature|unsigned
                                     a module of the loader's test that
                                     the build makes broken on purpose
"""
import importlib.util
import os
import re

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
MODULE_LIST = os.path.join(ROOT, 'kernel', 'modules.list')

# Io.DriverStartup's stages (TDriverStartupStage), and "register": the
# drivers' registration (Io.BuiltinDrivers.RegisterBuiltinDrivers).
STAGES = ['input', 'buses', 'board-firmware', 'watchdog', 'serial-ports', 'usb-drivers', 'io-system-started',
          'threads', 'test-devices', 'modules-loaded', 'register']
TESTS = ['unknown-symbol', 'outside-kpi', 'bad-signature', 'unsigned']
NAME = re.compile(r'[a-z0-9][a-z0-9-]*$')


def load_kpi():
    spec = importlib.util.spec_from_file_location('check_kpi', os.path.join(ROOT, 'scripts', 'check-kpi.py'))
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


class Module:
    def __init__(self, name, line):
        self.name = name
        self.line = line
        self.description = ''
        self.roots = []
        self.entries = []
        self.load_class = 'demand'
        self.arches = ['amd64', 'arm64']
        self.rules = []
        self.firmware = []
        self.test = None
        self.units = []

    def define(self):
        return 'BUILTIN_' + self.name.upper().replace('-', '_')


def read_module_list(path=MODULE_LIST):
    """([Module], [problem])."""
    modules = []
    problems = []
    current = None
    for number, raw in enumerate(open(path, encoding='utf-8'), 1):
        line = raw.split('#', 1)[0].strip()
        if not line:
            continue
        words = line.split()
        key, rest = words[0], words[1:]
        place = f'{os.path.relpath(path, ROOT)}:{number}'
        if key == 'module':
            if len(rest) != 1 or not NAME.match(rest[0]):
                problems.append(f'{place}: a module needs one name of small letters, digits and dashes')
                continue
            if any(module.name == rest[0] for module in modules):
                problems.append(f'{place}: module {rest[0]} is defined twice')
            current = Module(rest[0], number)
            modules.append(current)
            continue
        if current is None:
            problems.append(f'{place}: a line before the first module')
            continue
        if key == 'description':
            current.description = ' '.join(rest)
        elif key == 'roots':
            current.roots.extend(rest)
        elif key == 'entry':
            if len(rest) != 3 or rest[0] not in STAGES:
                problems.append(f'{place}: an entry is a stage ({", ".join(STAGES)}), a unit and a routine')
                continue
            current.entries.append(tuple(rest))
        elif key == 'class':
            if rest not in (['demand'], ['boot'], ['disabled']):
                problems.append(f'{place}: the class is demand, boot or disabled')
                continue
            current.load_class = rest[0]
        elif key == 'arch':
            current.arches = rest
        elif key == 'rule':
            if len(rest) not in (2, 3) or (len(rest) == 3 and (rest[2] != 'device' or rest[0] != 'usb')):
                problems.append(f'{place}: a rule is a bus, a rule text and, for USB, "device"')
                continue
            current.rules.append(rest)
        elif key == 'firmware':
            current.firmware.extend(rest)
        elif key == 'test':
            if rest[0] not in TESTS:
                problems.append(f'{place}: a test module is one of {", ".join(TESTS)}')
                continue
            current.test = rest[0]
        else:
            problems.append(f'{place}: a line of an unknown kind ({key})')
    for module in modules:
        if not module.roots:
            problems.append(f'module {module.name}: no roots')
        if not module.entries and module.test is None:
            problems.append(f'module {module.name}: no entry routine')
    return modules, problems


def module_units(modules, kpi=None):
    """Fills each module's units (check-kpi's Unit records, roots first);
    returns ({unit key: module name}, [problem])."""
    kpi = kpi or load_kpi()
    units = kpi.find_units()
    entries, _ = kpi.read_list(kpi.LIST)
    libraries = {key for key, entry in entries.items() if entry[1] == 'library'}
    owner = {}
    problems = []
    for module in modules:
        seen = []
        stack = []
        for root in module.roots:
            found = units.get(root.lower())
            if not found or not found[0].is_driver:
                problems.append(f'module {module.name}: root {root} is not a driver unit')
                continue
            if root.lower() in libraries:
                problems.append(f'module {module.name}: root {root} is a library unit')
                continue
            stack.append(root.lower())
        while stack:
            key = stack.pop(0)
            if key in seen:
                continue
            seen.append(key)
            for used in kpi.uses_clauses(units[key][0].words):
                used_key = used.lower()
                found = units.get(used_key)
                if found and found[0].is_driver and used_key not in libraries and used_key not in seen:
                    stack.append(used_key)
        module.units = [units[key][0] for key in seen]
        if module.test in ('unsigned', 'bad-signature'):
            # The same units as another module, packaged wrong on purpose.
            continue
        for key in seen:
            if key in owner and owner[key] != module.name:
                problems.append(f'{units[key][0].name} is in modules {owner[key]} and {module.name}: '
                                f'make it a library unit (kernel/programming-interface.list)')
            owner[key] = module.name
    # Nothing outside a module may use its units (the built-in table
    # names its roots under {$ifdef BUILTIN_...}). Units the kernel does
    # not compile (a host test's) do not count.
    in_kernel = set()
    pending = ['kernel.startup']
    while pending:
        key = pending.pop()
        if key in in_kernel or key not in units:
            continue
        in_kernel.add(key)
        pending.extend(used.lower() for used in kpi.uses_clauses(units[key][0].words))
    for key, found in units.items():
        unit = found[0]
        if key in owner or key == kpi.BUILTIN_TABLE or key not in in_kernel:
            continue
        for used in kpi.uses_clauses(unit.words):
            if used.lower() in owner:
                problems.append(f'{unit.relative}: uses {used}, a unit of module {owner[used.lower()]}')
    return owner, problems
