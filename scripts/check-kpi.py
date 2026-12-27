#!/usr/bin/env python3
"""Checks that drivers use only the kernel programming interface (KPI).

The KPI is the set of kernel units a driver may use, listed by subject in
kernel/programming-interface.list (docs/architecture/driver-framework.md,
"The kernel programming interface"). Every other kernel unit is internal.
A driver unit is a unit under kernel/drivers/; its group is its module
(kernel/modules.list, scripts/kernel_modules.py: "module usb-video"),
or, for a unit in no module yet, its directory there
(kernel/drivers/graphics/intel is the group graphics/intel), which
stands for the module it becomes. A driver unit may use:

  - the units of its own group;
  - library units: driver units listed in a [library NAME] section, which
    other groups depend on (the design's library modules, like Linux's
    modules that other modules import symbols from);
  - KPI units: kernel units listed in a [subject NAME] section. A unit
    listed as "Unit.Name: Symbol Symbol..." is a kernel unit of which only
    those routines and variables are in the KPI, like the symbols Linux
    exports with EXPORT_SYMBOL from a file that has others; its types and
    constants are free, as a header's are;
  - the runtime (rtl/).

The other direction is checked too: a kernel unit outside kernel/drivers/
may not use a driver unit at all, library units included, as Linux's
core calls no module; the core reaches drivers only through what they
register (drivers, start routines, providers, operations tables). The
one exception is the built-in table, Io.BuiltinDrivers: it stands for
the BUILTIN= list of modules linked into the kernel, whose registration
routines it calls.

Two passes, like Linux's modpost reading what a module leaves undefined:

  1. the sources: every unit a driver unit names in a uses clause, and in
     a unit listed with symbols, every routine or variable of it the
     driver's text names (a name the driver declares itself is its own);
  2. the objects, when the kernel was built (build/ARCH/kernel): every
     symbol a driver's object file leaves undefined names the unit and
     routine or variable it links against, which must be allowed by the
     same rules. Objects older than their source are skipped and counted.

    scripts/check-kpi.py                  check (both passes)
    scripts/check-kpi.py --objects DIR    take the objects from DIR
    scripts/check-kpi.py --no-objects     the source pass only
    scripts/check-kpi.py --summary        also list each group's KPI use

Exits 1 when a driver uses something outside the KPI, or when the list
names a unit that does not exist or is in the wrong place.
"""
import argparse
import collections
import glob
import os
import re
import subprocess
import sys

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
LIST = os.path.join(ROOT, 'kernel', 'programming-interface.list')
DRIVERS = os.path.join(ROOT, 'kernel', 'drivers') + os.sep
SOURCE_TREES = ['kernel', 'shared', 'hal', 'userland/lib/compression', 'rtl']
RUNTIME = os.path.join(ROOT, 'rtl') + os.sep
BUILTIN_TABLE = 'io.builtindrivers'

TOKEN = re.compile(r"""
    (?P<string>'(?:[^'\n]|'')*')
  | (?P<directive>\{\$[^}]*\})
  | (?P<comment>\{[^}]*\}|\(\*.*?\*\)|//[^\n]*)
  | (?P<word>[A-Za-z_][A-Za-z0-9_]*(?:\.[A-Za-z_][A-Za-z0-9_]*)*)
  | (?P<symbol>:=|<>|<=|>=|\.\.|[^\sA-Za-z0-9_])
  | (?P<number>[$%&]?[0-9A-Fa-f]+(?:\.[0-9]+)?)
""", re.S | re.X)
INCLUDE = re.compile(r'\{\$I(?:NCLUDE)?\s+([^}\s]+)\s*\}', re.I)


# Symbols the kernel's build never defines: their branches are not the
# kernel's (DRIVER_LIBRARY: kernel sources built into libdriver as well,
# such as the MMC core, docs/architecture/driver-framework-user-mode-u5.md).
UNDEFINED_SYMBOLS = {'driver_library'}
CONDITIONAL = re.compile(r'\{\$(ifdef|ifndef|else|endif)\b\s*([A-Za-z0-9_]*)[^}]*\}', re.I)


def kernel_branches(text):
    """Text with the branches the kernel's build leaves out removed: those
    of {$ifdef X} (and the {$else} of {$ifndef X}) for X in
    UNDEFINED_SYMBOLS. Other conditionals keep both branches."""
    result = []
    stack = []  # per open conditional: (known, keeping)
    position = 0

    def keeping():
        return all(keep for known, keep in stack if known)

    for match in CONDITIONAL.finditer(text):
        if keeping():
            result.append(text[position:match.start()])
        position = match.end()
        kind = match.group(1).lower()
        symbol = match.group(2).lower()
        if kind in ('ifdef', 'ifndef'):
            known = symbol in UNDEFINED_SYMBOLS
            stack.append((known, kind == 'ifndef'))
        elif kind == 'else' and stack:
            known, keep = stack[-1]
            stack[-1] = (known, not keep)
        elif kind == 'endif' and stack:
            stack.pop()
    if keeping():
        result.append(text[position:])
    return ''.join(result)


def read_source(path, seen=None):
    """The text of a unit with its include files put in place."""
    seen = seen or set()
    text = open(path, encoding='utf-8', errors='replace').read()

    def expand(match):
        name = match.group(1).strip("'")
        if name.startswith('%'):
            return ''
        for folder in (os.path.dirname(path), os.path.join(ROOT, 'shared')):
            candidate = os.path.join(folder, name)
            if os.path.isfile(candidate) and candidate not in seen:
                seen.add(candidate)
                return read_source(candidate, seen)
        return ''
    return INCLUDE.sub(expand, kernel_branches(text))


def tokens(text):
    """Words and symbols, without comments, strings or directives."""
    result = []
    for match in TOKEN.finditer(text):
        kind = match.lastgroup
        if kind == 'word':
            result.append(match.group())
        elif kind == 'symbol':
            result.append(match.group())
        elif kind == 'string':
            result.append("''")
    return result


def lower(words):
    return [word.lower() for word in words]


def uses_clauses(words):
    """The unit names of every uses clause."""
    names = []
    low = lower(words)
    index = 0
    while index < len(words):
        if low[index] == 'uses':
            index += 1
            while index < len(words) and words[index] != ';':
                if words[index] not in (',',) and low[index] != 'in' and words[index] != "''":
                    names.append(words[index])
                index += 1
        index += 1
    return names


def section(words, start_word, end_words):
    low = lower(words)
    try:
        start = low.index(start_word) + 1
    except ValueError:
        return []
    end = len(words)
    for index in range(start, len(words)):
        if low[index] in end_words:
            end = index
            break
    return words[start:end]


SECTION_WORDS = {'const', 'type', 'var', 'threadvar', 'resourcestring'}


def interface_symbols(words):
    """Routines and variables an interface declares at its top level."""
    interface = section(words, 'interface', {'implementation'})
    low = lower(interface)
    routines, variables = set(), set()
    depth = parens = 0
    current = None
    starting = True
    names = []
    for index, word in enumerate(interface):
        key = low[index]
        if word == '(':
            parens += 1
        elif word == ')':
            parens -= 1
        elif parens:
            continue
        elif key in ('record', 'object') and not (index and low[index - 1] == 'of'):
            depth += 1
        elif key == 'class' and index + 1 < len(low) and low[index + 1] not in ('of', ';', 'function', 'procedure'):
            depth += 1
        elif key == 'end' and depth:
            depth -= 1
        elif depth:
            continue
        elif key in SECTION_WORDS:
            current, starting, names = key, True, []
        elif key in ('procedure', 'function') and starting:
            if index + 1 < len(interface):
                routines.add(low[index + 1].split('.')[-1])
            current, starting = 'routine', False
        elif word == ';':
            starting, names = True, []
        elif starting and current in ('var', 'threadvar') and re.match(r'\w', word):
            names.append(key)
            following = interface[index + 1] if index + 1 < len(interface) else ''
            if following == ':':
                variables.update(names)
                starting, names = False, []
            elif following != ',':
                starting, names = False, []
        elif word != ',':
            starting = False
    return routines, variables


def declared_names(words):
    """Names a unit declares itself: routines, and variables, parameters
    and fields (a name before ':' or in a list ending in ':')."""
    names = set()
    low = lower(words)
    for index, key in enumerate(low):
        if key in ('procedure', 'function') and index + 1 < len(words):
            names.add(words[index + 1].split('.')[-1].lower())
        if words[index] == ':' and index:
            back = index - 1
            while back >= 0 and re.match(r'\w', words[back]):
                names.add(low[back])
                if back >= 1 and words[back - 1] == ',':
                    back -= 2
                else:
                    break
    return names


class Unit:
    def __init__(self, path):
        self.path = path
        self.name = os.path.basename(path)[:-4]
        self.key = self.name.lower()
        self._words = None
        self.module = None

    @property
    def words(self):
        if self._words is None:
            self._words = tokens(read_source(self.path))
        return self._words

    @property
    def is_driver(self):
        return self.path.startswith(DRIVERS)

    @property
    def group(self):
        if not self.is_driver:
            return None
        if self.module is not None:
            return 'module ' + self.module
        return os.path.dirname(os.path.relpath(self.path, DRIVERS))

    @property
    def relative(self):
        return os.path.relpath(self.path, ROOT)


def find_units():
    units = {}
    for tree in SOURCE_TREES:
        for folder, _, files in os.walk(os.path.join(ROOT, tree)):
            for name in sorted(files):
                if name.endswith('.pas'):
                    unit = Unit(os.path.join(folder, name))
                    units.setdefault(unit.key, []).append(unit)
    return units


def read_list(path):
    """{unit key: (subject or library, kind, symbols or None, line)}."""
    entries = {}
    problems = []
    kind = name = None
    for number, line in enumerate(open(path, encoding='utf-8'), 1):
        line = line.split('#', 1)[0].strip()
        if not line:
            continue
        header = re.fullmatch(r'\[(subject|library)\s+([^\]]+)\]', line)
        if header:
            kind, name = header.groups()
            continue
        if kind is None:
            problems.append(f'{os.path.relpath(path, ROOT)}:{number}: an entry before any [subject] or [library]')
            continue
        unit, _, symbols = line.partition(':')
        unit = unit.strip()
        listed = None
        if _:
            listed = {symbol.lower() for symbol in symbols.split()}
        if unit.lower() in entries:
            problems.append(f'{os.path.relpath(path, ROOT)}:{number}: {unit} is listed twice')
        entries[unit.lower()] = (name, kind, listed, number, unit)
    return entries, problems


class Checker:
    def __init__(self, units, entries):
        self.units = units
        self.entries = entries
        self.symbol_cache = {}
        self.problems = []
        self.use = collections.defaultdict(collections.Counter)

    def unit(self, key):
        found = self.units.get(key)
        return found[0] if found else None

    def symbols_of(self, key):
        if key not in self.symbol_cache:
            routines, variables = set(), set()
            for unit in self.units.get(key, []):
                found = interface_symbols(unit.words)
                routines |= found[0]
                variables |= found[1]
            self.symbol_cache[key] = (routines, variables)
        return self.symbol_cache[key]

    def verdict(self, driver, key):
        """None when driver may use unit key, else the reason it may not."""
        target = self.unit(key)
        if target is None:
            return None if key in ('system', 'objpas', 'sysinit', 'fpintres') else 'an unknown unit'
        if target.path.startswith(RUNTIME):
            return None
        if target.is_driver:
            if target.group == driver.group:
                return None
            entry = self.entries.get(key)
            if entry and entry[1] == 'library':
                return None
            return f'a unit of the driver group {target.group} that is not a library unit'
        entry = self.entries.get(key)
        if entry and entry[1] == 'subject':
            return None
        return 'a kernel-internal unit'

    def check_sources(self, drivers):
        for driver in drivers:
            own = None
            for used in uses_clauses(driver.words):
                key = used.lower()
                reason = self.verdict(driver, key)
                if reason:
                    self.problems.append(f'{driver.relative}: uses {used}, {reason}')
                    continue
                entry = self.entries.get(key)
                if entry and entry[1] == 'subject':
                    self.use[driver.group][entry[4]] += 1
                if not (entry and entry[1] == 'subject' and entry[2] is not None):
                    continue
                if own is None:
                    own = declared_names(driver.words)
                routines, variables = self.symbols_of(key)
                internal = (routines | variables) - entry[2] - own
                if not internal:
                    continue
                named = set(lower(driver.words)) & internal
                for name in sorted(named):
                    self.problems.append(f'{driver.relative}: uses {entry[4]}.{self.spelling(key, name)}, '
                                         f'which is not in the KPI (only {", ".join(sorted(entry[2]))})')

    def spelling(self, key, name):
        for word in self.unit(key).words:
            if word.lower() == name:
                return word
        return name

    def check_core_sources(self, core):
        for unit in core:
            for used in uses_clauses(unit.words):
                target = self.unit(used.lower())
                if target is not None and target.is_driver:
                    self.problems.append(f'{unit.relative}: uses {used}, a unit of the driver group '
                                         f'{target.group} (the core reaches drivers only through what they register)')

    def check_core_objects(self, core, directory, nm):
        checked = 0
        for unit in core:
            obj = os.path.join(directory, unit.name + '.o')
            if not os.path.isfile(obj) or os.path.getmtime(obj) < os.path.getmtime(unit.path):
                continue
            checked += 1
            output = subprocess.run([nm, '-u', obj], capture_output=True, text=True, check=True).stdout
            seen = set()
            for line in output.split('\n'):
                parsed = parse_symbol(line.split()[-1] if line.split() else '')
                if not parsed:
                    continue
                target = self.unit(parsed[0].lower())
                if target is not None and target.is_driver and target.name not in seen:
                    seen.add(target.name)
                    self.problems.append(f'{os.path.relpath(obj, ROOT)}: links against {target.name}, '
                                         f'a unit of the driver group {target.group}')
        return checked

    def check_objects(self, drivers, directory, nm, module_objects=None, broken=()):
        units_by_symbol = {}
        for key, found in self.units.items():
            units_by_symbol[key.upper()] = key
        checked = skipped = 0
        for driver in drivers:
            obj = os.path.join(directory, driver.name + '.o')
            if driver.module is not None and module_objects:
                if driver.module in broken:
                    continue
                obj = os.path.join(module_objects, driver.module, driver.name + '.o')
            if not os.path.isfile(obj):
                continue
            if os.path.getmtime(obj) < os.path.getmtime(driver.path):
                skipped += 1
                continue
            checked += 1
            output = subprocess.run([nm, '-u', obj], capture_output=True, text=True, check=True).stdout
            seen = set()
            for line in output.split('\n'):
                symbol = line.split()[-1] if line.split() else ''
                parsed = parse_symbol(symbol)
                if not parsed:
                    continue
                unit_part, name, is_code = parsed
                key = units_by_symbol.get(unit_part)
                if key is None or key == driver.key:
                    continue
                reason = self.verdict(driver, key)
                entry = self.entries.get(key)
                if reason is None and entry and entry[1] == 'subject' and entry[2] is not None and is_code:
                    routines, variables = self.symbols_of(key)
                    if name in (routines | variables) and name not in entry[2]:
                        reason = f'not in the KPI (only {", ".join(sorted(entry[2]))})'
                    elif name not in (routines | variables):
                        reason = None
                    target = f'{self.unit(key).name}.{self.spelling(key, name)}'
                else:
                    target = self.unit(key).name
                if reason and (target, reason) not in seen:
                    seen.add((target, reason))
                    self.problems.append(f'{os.path.relpath(obj, ROOT)}: links against {target} ({symbol}), {reason}')
        return checked, skipped


SYMBOL = re.compile(r'^(?:(U|TC|DBG|RTTI|INIT|VMT|FINALIZE|THREADVARLIST)_\$)?([A-Z0-9_.]+?)(?:_\$\$_|\$_\$)([A-Z0-9_]+)?')


def parse_symbol(symbol):
    """(unit, name, is a routine or variable) of an FPC symbol, or None."""
    match = SYMBOL.match(symbol)
    if not match:
        return None
    prefix, unit, name = match.groups()
    if '$_$' in symbol[:len(match.group(0))] and '_$$_' not in symbol[:len(match.group(0))]:
        return unit, (name or '').lower(), False
    is_code = prefix in (None, 'U', 'TC')
    return unit, (name or '').lower(), is_code


def main():
    parser = argparse.ArgumentParser(description=__doc__.split('\n')[0])
    parser.add_argument('--objects', help='the kernel build\'s object directory')
    parser.add_argument('--module-objects', help='the modules\' object directories\' folder (build/ARCH/modules/units)')
    parser.add_argument('--no-objects', action='store_true')
    parser.add_argument('--nm', default='nm')
    parser.add_argument('--summary', action='store_true')
    arguments = parser.parse_args()

    units = find_units()
    entries, problems = read_list(LIST)
    sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
    import kernel_modules
    modules, module_problems = kernel_modules.read_module_list()
    problems += module_problems
    owner, module_problems = kernel_modules.module_units(modules, sys.modules[__name__])
    problems += module_problems
    for key, name in owner.items():
        for unit in units.get(key, []):
            unit.module = name
    broken = {module.name for module in modules if module.test in ('unknown-symbol', 'outside-kpi')}
    for key, (name, kind, symbols, number, spelled) in sorted(entries.items(), key=lambda item: item[1][3]):
        place = f'kernel/programming-interface.list:{number}'
        found = units.get(key)
        if not found:
            problems.append(f'{place}: {spelled} is not a unit')
            continue
        unit = found[0]
        if kind == 'library' and not unit.is_driver:
            problems.append(f'{place}: library unit {spelled} is not a driver unit (kernel/drivers/)')
        if kind == 'subject' and unit.is_driver:
            problems.append(f'{place}: KPI unit {spelled} is a driver unit; a driver shares it as a [library]')
        if symbols:
            checker = Checker(units, entries)
            routines, variables = checker.symbols_of(key)
            for symbol in sorted(symbols - routines - variables):
                problems.append(f'{place}: {spelled} declares no routine or variable {symbol}')

    drivers = sorted((found[0] for found in units.values() if found[0].is_driver), key=lambda unit: unit.path)
    core = sorted((found[0] for key, found in units.items()
                   if not found[0].is_driver and not found[0].path.startswith(RUNTIME) and key != BUILTIN_TABLE),
                  key=lambda unit: unit.path)
    checker = Checker(units, entries)
    checker.check_sources(drivers)
    checker.check_core_sources(core)
    object_note = ''
    if not arguments.no_objects:
        directory = arguments.objects
        if directory is None:
            for candidate in ('amd64', 'arm64'):
                folder = os.path.join(ROOT, 'build', candidate, 'kernel')
                if glob.glob(os.path.join(folder, 'Drivers.*.o')):
                    directory = folder
                    break
        if directory and os.path.isdir(directory):
            module_objects = arguments.module_objects
            if module_objects is None:
                module_objects = os.path.join(os.path.dirname(directory), 'modules', 'units')
            checked, skipped = checker.check_objects(drivers, directory, arguments.nm, module_objects, broken)
            core_checked = checker.check_core_objects(core, directory, arguments.nm)
            object_note = (f', {checked} driver objects and {core_checked} core objects in '
                           f'{os.path.relpath(directory, ROOT)}')
            if skipped:
                object_note += f' ({skipped} older than their source skipped)'
        else:
            object_note = ', no kernel build to check objects'
    problems += checker.problems

    if arguments.summary:
        for group in sorted(checker.use):
            listed = ', '.join(f'{unit} {count}' for unit, count in sorted(checker.use[group].items()))
            print(f'{group}: {listed}')
    for problem in problems:
        print(problem)
    groups = len({driver.group for driver in drivers})
    subjects = len({entry[0] for entry in entries.values() if entry[1] == 'subject'})
    libraries = len({entry[0] for entry in entries.values() if entry[1] == 'library'})
    if problems:
        print(f'kpi-check: {len(problems)} violation(s) in {len(drivers)} driver units of {groups} groups{object_note}')
        return 1
    kpi = sum(1 for entry in entries.values() if entry[1] == 'subject')
    print(f'kpi-check: {len(drivers)} driver units of {groups} groups use only the KPI '
          f'({kpi} units in {subjects} subjects) and {libraries} libraries, {len(core)} core units no '
          f'driver unit{object_note}; 0 violations')
    return 0


if __name__ == '__main__':
    sys.exit(main())
