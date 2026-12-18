# Kernel memory and priority levels

<!-- summary: x86-64 address space, kernel memory protection, interrupt priority levels -->

Part of the architecture notes; the index of every section is in
[docs/Architecture.md](../Architecture.md).

## Virtual address space (x86-64)

```
0000_0000_0000_0000 - 0000_7FFF_FFFF_FFFF   user space (one per process)
FFFF_8000_0000_0000 - FFFF_BFFF_FFFF_FFFF   physical memory window
FFFF_C000_0000_0000 - FFFF_C0FF_FFFF_FFFF   kernel dynamic region (heap, stacks)
FFFF_FFFF_8000_0000 - FFFF_FFFF_FFFF_FFFF   kernel image
```

The physical memory window maps all RAM (and at least the first 4 GiB, for
devices) at a fixed offset with 2 MiB pages. Page tables, page frames and
device registers are reached through it with `PhysicalToVirtual`.

## Kernel memory protection

**W^X.** No kernel page is both writable and executable, on both
architectures, from the first instruction of the kernel on:

- The linker scripts (`kernel/link/*.ld`) start `.text`, `.rodata` and
  `.data`/`.bss` on pages of their own, each in its own program header,
  and name the boundaries (`KernelTextStart`, `KernelReadOnlyDataStart`,
  ...). The loaders map the code read-only and executable, the read-only
  data read-only and no-execute, the data writable and no-execute. On
  x86-64 the loader turns EFER.NXE on first (`Loader.Arch.NoExecute`,
  when CPUID says the processor has the bit; without NXE the bit is
  reserved and faults); on AArch64 the code is UXN and everything else
  PXN and UXN (`Boot.TranslationTableBuilder`, shared with the native
  boot stub).
- The physical memory window is never executable: on x86-64 through the
  no-execute bit of its top level entries (the identity mapping the
  hand-off runs on shares the window's lower tables but not those
  entries, so it stays executable until the kernel removes it), on
  AArch64 in every block and page.
- The window's view of the kernel's code and read-only data is read-only
  too (those 2 MiB pages are split into 4 KiB pages; on AArch64 the
  window is mapped over again for them), so the code cannot be changed
  through its other address either.
- Everything the kernel maps later - the heap, stacks, device registers,
  DMA buffers - is no-execute unless asked for (`MappingExecutable`,
  which only user mappings use).
- User pages are never executable by the kernel: on AArch64 every user
  mapping is PXN, on x86-64 SMEP enforces it.

**The processor's protections** (`Kernel.Arch.ProcessorProtection`,
turned on in phase 0 before the other processors start, which copy the
boot processor's settings; logged as `[cpu]`):

| | x86-64 | AArch64 |
|---|---|---|
| The kernel never runs user code | SMEP (CPUID 7 EBX bit 7) | PXN on every user page |
| The kernel reaches user memory only through the copy routines | SMAP (CPUID 7 EBX bit 20; STAC/CLAC around the copy) | PAN (ARMv8.1, ID_AA64MMFR1_EL1.PAN; PSTATE.PAN cleared around the copy) |
| Programs cannot read the descriptor tables' addresses | UMIP (CPUID 7 ECX bit 2: SGDT, SIDT, SLDT, SMSW and STR fault in user mode) | - |

On AArch64, SCTLR_EL1.SPAN is cleared so every exception taken to EL1
sets PAN again whatever the interrupted code had, and the exception
return restores it; a copy that faults (memory another thread freed)
leaves through `ArchUserCopyFault` with PAN set again in the saved state.
MSR PAN does not exist on ARMv8.0, so the copy routines test
`ArchPanEnabled` first. Every processor also sets SCTLR_EL1.UCT, UCI and
DZE (as Linux does): user mode may read CTR_EL0, clean and invalidate
caches by address (DC CVAU, DC CIVAC, IC IVAU) and zero cache lines (DC
ZVA), which code generated at run time needs to make itself visible to
instruction fetch (GCC's `__clear_cache`, LLVM's JIT in Mesa's
llvmpipe); without them those instructions trap and the program dies of
SIGILL. The Cortex-A72 (QEMU's default here, the
Raspberry Pi 4) has no PAN; the Pi 5's Cortex-A76 and QEMU's "max"
processor have it (`CPU=max scripts/run-qemu-arm64.sh`; the AArch64 boot
test boots it once). Every system call reaches user memory through
`Processes.UserAccess` (`CopyFromUser`, `CopyToUser`,
`CopyStringFromUser`, the transfer buffers) or through the physical
memory window (`ReadFromAddressSpace`, the image loader), never through
a user pointer: the x86-64 test runs coretest under SMAP (QEMU's "max"),
and coretest passes under PAN with `CPU=max
scripts/test-qemu-arm64-user.sh` (the native boot test's Cortex-A76 has
PAN too).

**Tests.** `Kernel.ProtectionSelfTest` runs at every start: it walks the
kernel's page tables (`Memory.Arch.MappingAudit`, honouring the rights
every level takes away) and finds no page both writable and executable;
checks each page of the kernel's code (read-only, executable), read-only
data (read-only, not executable) and data (not executable), and the
window's view of each; builds a small user address space
(`Kernel.TestUserSpace`) whose pages must not be executable by the
kernel; copies to and from it with SMAP or PAN on (and from a missing
page, which must fail and leave the protection on). Deliberate
violations, one per boot, are chosen with `selftest=KIND`
(`Kernel.ProtectionFaultTest`) and must stop the system with the right
report; `scripts/test-protection-faults.sh amd64|arm64 ESP` boots each:

| Kind | Does | Report |
|---|---|---|
| `nx` | runs a return instruction placed in the kernel's `.bss` | `Instruction fetch from ... (protection violation` |
| `textwrite` | writes into the kernel's code | `Write to ... (protection violation` |
| `userexec` | calls code on a user page | `Instruction fetch from ... (protection violation` |
| `useraccess` | reads a user page without a copy routine | `Read from ... (protection violation` |
| `pagepoison` | writes into a freed, held back physical page (with `heapchecks`) | `physical page written after it was freed` |
| `copyfault` | marks a user copy under way and reads an unmapped low address outside the copy routines | `Read from ... (page not present` (not taken for a failed copy) |

Where the processor lacks a protection, the test stops with an assertion
that says so instead.

## Interrupt priority levels

| Level | Name                  | Meaning                                      |
|-------|-----------------------|----------------------------------------------|
| 0     | `PassiveLevel`        | normal thread execution; may block           |
| 2     | `DispatchLevel`       | scheduler; no thread switches; may not block |
| 3-12  | `DeviceLevel*`        | device interrupts                            |
| 13    | `ClockLevel`          | clock (one-shot, per processor)              |
| 14    | `InterProcessorLevel` | inter-processor interrupts                   |
| 15    | `HighLevel`           | everything masked (panic, debug output)      |

On x86-64 the level is the value of CR8, and each interrupt's vector is
chosen so its APIC priority class (vector div 16) equals its level (see
`Hal.InterruptVectors`). Interrupt handlers run with interrupts enabled at
their own level, so higher-priority interrupts nest naturally.

The level itself is kept in memory, in the processor's block
(`TProcessor.PriorityLevel`, read through GS), and CR8 is only written,
never read back: setting a level writes both with interrupts held off
for the moment, so an interrupt cannot come in between and leave them
apart. The reason is KVM on AMD processors inside another hypervisor
(Hyper-V, as on GitHub's runners): when it traps a CR8 write (it does
while an interrupt waits that the old level holds off) it updates the
APIC but can enter the guest again with the old CR8, so a CR8 read
said 15 at level 0 and the idle loop's raise to `DispatchLevel`
panicked. With the level in memory such a stale CR8 can only let an
interrupt in that the level holds off: `Kernel.Interrupts` then holds
it (acknowledged, one bit per vector in the processor's block, CR8 set
to the level again) and raises it again on the same processor, as a
self-interrupt, just before the level drops below it. The log says once
if that happened (`[interrupts] N came in below the priority level`);
the self test "held interrupts" forces it (CR8 written below the
level). On AArch64 the GIC's mask is the level and nothing is held.
`scripts/test-qemu.sh` takes `QEMU_CPU` (a processor model) and
`TEST_KERNEL_OPTIONS`.

Rules that follow from this:

- Mutexes, shared locks and semaphore waits may only be used at
  `PassiveLevel`; they put the thread to sleep instead of spinning.
- Spin locks are acquired at `DispatchLevel` or above. A lock that an
  interrupt handler takes must be acquired at that handler's level.
- Raising to a lower level, or acquiring a dispatch-level lock while at a
  higher level, is a fatal error (`RaisePriorityLevel` checks).
- Code holding the debug output lock (`DebugBeginMessage`) runs at
  `HighLevel` and must not take other locks.
