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

Machine check and NMI handlers (given to SetMachineCheckHandler,
AddNonMaskableInterruptHandler or SetFatalRecordKeeper, and the machine
check exception's HandleMachineCheck) interrupt anything, a spin lock's
holder or the deferred call queue among them: they may take no lock at
all (*AtCurrentLevel included), queue no deferred call, map no memory and
submit no record; only lock-free slots (Io.HardwareErrorPending) and
atomics. A routine that begins a kernel panic is the panic path, where
writing the panic is allowed: it is not followed.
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
NMI_FORBIDDEN = re.compile(
    r'\b(AcquireSpinLock\w*|ReleaseSpinLock\w*|QueueDeferredCall|MapDevice\w*|UnmapDevice\w*|'
    r'Allocate\w*KernelMemory|FreeKernelMemory|SubmitHardwareErrorRecord|WakeHardwareErrorService|'
    r'RunOnEveryProcessor|LockDeviceTree|LockAmlInterpreter)\s*\(')
NMI_REGISTRATION = re.compile(
    r'(?:SetMachineCheckHandler|AddNonMaskableInterruptHandler|SetFatalRecordKeeper)\(\s*@(\w+)')
NMI_ENTRY_POINTS = {'HandleMachineCheck'}
ROUTINE = re.compile(r'\n(?:procedure|function)\s+(?:\w+\.)?(\w+)\b[^;]*;(.*?)\nend;', re.S)
DEPTH = 4


def handlers_of(text):
    names = set(re.findall(r'Connect\w*Interrupt\w*\([^;]*?@(\w+)', text))
    names |= set(re.findall(r'(?:procedure|function)\s+(\w+)\s*\(\s*Frame\s*:\s*PTrapFrame\s*;\s*Context', text))
    return names


def nmi_handlers_of(text, bodies):
    names = set(NMI_REGISTRATION.findall(text))
    names |= {name for name in NMI_ENTRY_POINTS if name in bodies}
    return names


def check_nmi_handlers(path, text, bodies):
    problems = []
    for handler in sorted(nmi_handlers_of(text, bodies)):
        seen = set()
        pending = [(handler, [handler])]
        while pending:
            name, chain = pending.pop()
            if name in seen or name not in bodies or len(chain) > DEPTH + 2:
                continue
            seen.add(name)
            body = bodies[name]
            if 'BeginKernelPanic(' in body:
                continue
            calls = set(FORBIDDEN.findall(body)) | set(NMI_FORBIDDEN.findall(body))
            for call in sorted(calls):
                problems.append(f'{path}: machine check/NMI handler {handler} calls {call} '
                                f'(through {" -> ".join(chain)})')
            for callee in re.findall(r'\b(\w+)\s*\(', body):
                if callee in bodies and callee != name:
                    pending.append((callee, chain + [callee]))
    return problems


def check_unit(path):
    text = open(path, encoding='utf-8', errors='replace').read()
    bodies = {match.group(1): match.group(2) for match in ROUTINE.finditer(text)}
    problems = check_nmi_handlers(path, text, bodies)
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


def check_vector_stubs(root):
    """Every amd64 vector the kernel registers a handler for, or programs
    into the local APIC, needs an entry stub in
    Kernel.Arch.DeviceInterruptStubs: without one its gate is empty and the
    first interrupt is a general protection fault (vector 0xC0, corrected
    machine checks, had none and crashed an Apollo Lake laptop; QEMU never
    raises it)."""
    stubs_path = os.path.join(root, 'kernel/core/amd64/Kernel.Arch.DeviceInterruptStubs.pas')
    with open(stubs_path, encoding='utf-8', errors='replace') as stream:
        stubs = stream.read()
    stub_cases = set(re.findall(r'^\s*(\w+)(?:\s*\+\s*\d+)?\s*:\s*Result\s*:=\s*@InterruptStub', stubs, re.M))
    aliases = {}
    for path in ('hal/amd64/Hal.Platform.pas', 'hal/amd64/Hal.InterruptVectors.pas'):
        full = os.path.join(root, path)
        if os.path.exists(full):
            with open(full, encoding='utf-8', errors='replace') as stream:
                text = stream.read()
                for name, value in re.findall(r'^\s*(\w+)\s*=\s*(\w+)\s*;', text, re.M):
                    aliases[name] = value
                # The HAL's vector functions (HalClockInterruptVector and
                # the others): "Result := <constant>;" in their bodies.
                for name, value in re.findall(r'^function\s+(Hal\w*Vector)\s*:\s*Byte;\s*begin\s*Result\s*:=\s*(\w+)\s*;',
                                              text, re.M):
                    aliases[name] = value
    listing = subprocess.run(['git', '-C', root, 'ls-files', 'kernel', 'hal'], capture_output=True, text=True, check=True)
    problems = []
    for name in listing.stdout.split():
        if not name.endswith('.pas') or '/arm64/' in name:
            continue
        with open(os.path.join(root, name), encoding='utf-8', errors='replace') as stream:
            text = stream.read()
        for vector in re.findall(r'(?:RegisterInterruptHandler|LocalApicSet\w*Vector|ConnectApicVector)\s*\(\s*([A-Z]\w*Vector)\b', text):
            resolved = vector
            while resolved not in stub_cases and resolved in aliases and aliases[resolved] != resolved:
                resolved = aliases[resolved]
            if resolved not in stub_cases:
                problems.append(f'{os.path.join(root, name)}: vector {vector} gets a handler but has no entry stub '
                                f'in Kernel.Arch.DeviceInterruptStubs (its gate would be empty)')
    return problems


def main():
    root = os.path.join(os.path.dirname(os.path.abspath(__file__)), '..')
    listing = subprocess.run(['git', '-C', root, 'ls-files', 'kernel'], capture_output=True, text=True, check=True)
    units = [os.path.join(root, name) for name in listing.stdout.split() if name.endswith('.pas')]
    problems = []
    for unit in units:
        problems += check_unit(unit)
    problems += check_vector_stubs(root)
    for problem in problems:
        print(os.path.relpath(problem.split(':')[0], root) + ':' + problem.split(':', 1)[1])
    if problems:
        print(f'interrupt-handler-check: {len(problems)} problem(s)')
        return 1
    print(f'interrupt-handler-check: {len(units)} kernel units, no forbidden calls in interrupt handlers, every handled vector has an entry stub')
    return 0


if __name__ == '__main__':
    sys.exit(main())
