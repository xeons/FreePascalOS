#!/usr/bin/env python3
"""Checks that interrupt handlers do nothing an interrupt's level forbids.

An interrupt handler (one given to Connect*Interrupt*, or declared as
(Frame: PTrapFrame; Context: ...)) runs above dispatch level: signaling
an event or taking a spin lock the usual way raises the level to
dispatch, which is below it, and RaisePriorityLevel panics; log messages,
waits and heap calls are not allowed there either. Handlers queue a
deferred call (QueueDeferredCall) for that work instead. This follows each
handler into the routines of the same unit it calls (a few levels deep)
and fails on any such call. The *AtCurrentLevel lock routines are allowed.
"""
import os
import re
import subprocess
import sys

FORBIDDEN = re.compile(
    r'\b(SignalEvent\w*|ResetEvent|AcquireSpinLock|AcquireDispatcherLock|AcquireMutex\w*|'
    r'AcquireQueuedLock\w*|WaitFor\w*|Log[A-Z]\w*|DebugBeginMessage|DebugWrite\w*|Say|'
    r'KernelPrint\w*|AllocatePool\w*|FreePool|GetMem|FreeMem|KernelAllocate\w*|KernelFree\w*|'
    r'Sleep\w*|RaisePriorityLevel)\s*\(')
ROUTINE = re.compile(r'\n(?:procedure|function)\s+(?:\w+\.)?(\w+)\b[^;]*;(.*?)\nend;', re.S)
DEPTH = 4


def handlers_of(text):
    names = set(re.findall(r'Connect\w*Interrupt\w*\([^;]*?@(\w+)', text))
    names |= set(re.findall(r'(?:procedure|function)\s+(\w+)\s*\(\s*Frame\s*:\s*PTrapFrame\s*;\s*Context', text))
    return names


def check_unit(path):
    text = open(path, encoding='utf-8', errors='replace').read()
    bodies = {match.group(1): match.group(2) for match in ROUTINE.finditer(text)}
    problems = []
    for handler in sorted(handlers_of(text)):
        seen = set()
        pending = [(handler, [handler])]
        while pending:
            name, chain = pending.pop()
            if name in seen or name not in bodies or len(chain) > DEPTH:
                continue
            seen.add(name)
            body = bodies[name]
            for call in sorted(set(FORBIDDEN.findall(body))):
                problems.append(f'{path}: interrupt handler {handler} calls {call} '
                                f'(through {" -> ".join(chain)})')
            for callee in re.findall(r'\b(\w+)\s*\(', body):
                if callee in bodies and callee != name:
                    pending.append((callee, chain + [callee]))
    return problems


def main():
    root = os.path.join(os.path.dirname(os.path.abspath(__file__)), '..')
    listing = subprocess.run(['git', '-C', root, 'ls-files', 'kernel'], capture_output=True, text=True, check=True)
    units = [os.path.join(root, name) for name in listing.stdout.split() if name.endswith('.pas')]
    problems = []
    for unit in units:
        problems += check_unit(unit)
    for problem in problems:
        print(os.path.relpath(problem.split(':')[0], root) + ':' + problem.split(':', 1)[1])
    if problems:
        print(f'interrupt-handler-check: {len(problems)} problem(s); queue a deferred call instead')
        return 1
    print(f'interrupt-handler-check: {len(units)} kernel units, no forbidden calls in interrupt handlers')
    return 0


if __name__ == '__main__':
    sys.exit(main())
