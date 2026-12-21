#!/usr/bin/env python3
"""Fails a build log that has compiler warnings in our own sources.

The kernel, the userland, the loader and the host test tools build
without a single Free Pascal warning (docs/architecture/toolchain.md,
"Warnings"). This script reads build logs and reports every warning whose
file is one of ours: inside the source tree, not under build/ (where the
Free Pascal sources, the native compiler's and the ports' sources are
unpacked). Warnings in sources from elsewhere (Free Pascal's RTL and
packages, /usr/lib/fpc/src, the ports) are counted and listed with
--all, but do not fail the check.

The build passes -vb to the compiler (COMMON_FLAGS, HOST_TEST_FLAGS), so
each message carries the file's full path. A message with a bare file
name (a compile without -vb) cannot be placed and is listed as
"unplaced"; it fails the check too unless --allow-unplaced is given.

    scripts/check-build-warnings.py LOG...                 check these logs
    make ... 2>&1 | scripts/check-build-warnings.py -      check standard input
    scripts/check-build-warnings.py --all LOG...           also list the others

Exits 1 when a warning in our sources (or an unplaced one) was found.
"""
import argparse
import os
import re
import sys

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
BUILD = os.path.join(ROOT, 'build')

# path(line,column) Warning: text   (also path(line) Warning: text)
MESSAGE = re.compile(r'^(?P<file>[^\s(][^(]*?)\((?P<line>\d+)(?:,(?P<column>\d+))?\) Warning: (?P<text>.*)$')


def classify(path):
    """'ours', 'elsewhere' or 'unplaced' for a message's file name."""
    if os.sep not in path and '/' not in path:
        return 'unplaced'
    full = os.path.normpath(os.path.join(ROOT, path))
    if os.path.commonpath([full, ROOT]) != ROOT:
        return 'elsewhere'
    if os.path.commonpath([full, BUILD]) == BUILD:
        return 'elsewhere'
    return 'ours'


def read_messages(names):
    found = {}
    for name in names:
        stream = sys.stdin if name == '-' else open(name, encoding='utf-8', errors='replace')
        with stream:
            for raw in stream:
                match = MESSAGE.match(raw.rstrip('\n'))
                if not match:
                    continue
                path = match.group('file')
                full = os.path.normpath(os.path.join(ROOT, path)) if ('/' in path) else path
                shown = os.path.relpath(full, ROOT) if os.path.isabs(full) and \
                    os.path.commonpath([full, ROOT]) == ROOT else full
                key = (shown, int(match.group('line')), match.group('column') or '', match.group('text'))
                found[key] = classify(path)
    return found


def main():
    parser = argparse.ArgumentParser(description='Fail on compiler warnings in our sources.')
    parser.add_argument('logs', nargs='+', help="build logs ('-' for standard input)")
    parser.add_argument('--all', action='store_true', help='also list warnings in sources from elsewhere')
    parser.add_argument('--allow-unplaced', action='store_true',
                        help='do not fail on warnings without a directory')
    arguments = parser.parse_args()

    found = read_messages(arguments.logs)
    groups = {'ours': [], 'unplaced': [], 'elsewhere': []}
    for key, kind in sorted(found.items()):
        groups[kind].append(key)

    def show(title, keys):
        if keys:
            print(title)
            for path, line, column, text in keys:
                place = f'{line},{column}' if column else f'{line}'
                print(f'  {path}({place}) Warning: {text}')

    show('Warnings in our sources:', groups['ours'])
    show('Warnings without a directory (compiled without -vb):', groups['unplaced'])
    if arguments.all:
        show('Warnings in sources from elsewhere (not checked):', groups['elsewhere'])
    failed = len(groups['ours']) + (0 if arguments.allow_unplaced else len(groups['unplaced']))
    print(f"build warnings: {len(groups['ours'])} in our sources, {len(groups['unplaced'])} unplaced, "
          f"{len(groups['elsewhere'])} from elsewhere")
    return 1 if failed else 0


if __name__ == '__main__':
    sys.exit(main())
