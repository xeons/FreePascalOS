# Toolchain and native Free Pascal

<!-- summary: Cross toolchain, the FreePascalOS FPC target, linking, line info, packages, Lazarus groundwork -->

Part of the architecture notes; the index of every section is in
[docs/Architecture.md](../Architecture.md).

## Toolchain approach

Free Pascal has no target for "UEFI application" or "freestanding kernel" in
release 3.2.2, so two ordinary targets are borrowed:

- The **loader** is compiled for `win64`. That target produces PE32+ images
  and uses the Microsoft x64 calling convention, which is exactly what UEFI
  requires. `objcopy --subsystem efi-app` then marks the image as an EFI
  application.
- The **kernel** is compiled for `linux` (System V calling convention, ELF
  objects) and linked by GNU `ld` with `kernel/link/amd64.ld`.

Both are built against `rtl/freestanding/system.pas`, a minimal System unit
with only what the compiler insists on. Nothing in the kernel uses the stock
runtime library. User programs are compiled for FreePascalOS itself
(`-Tfreepascalos`, a target the project adds to the compiler: see "Native
Free Pascal") and get the full Free Pascal runtime library, ported to this
kernel (see "The runtime library"). The compiler that does all this is
built from the Free Pascal 3.2.2 sources with the project's patches
(`build/toolchain/ppcx64`, `ppcrossa64` for AArch64; `make toolchain`).
Unit initialization sections are never used; every subsystem has an explicit
`Initialize...` routine called in a defined order from `Kernel.Startup`.

The kernel does not save floating point or SIMD registers, so `make` fails if
the compiler ever emits SSE instructions in kernel code (`check-kernel`;
on AArch64, any V/Q/D/S register outside the routines that save and
restore a thread's registers).

For AArch64 the same two targets are borrowed from the AArch64 cross
compiler, which `scripts/build-cross-compiler.sh` builds from the Free
Pascal 3.2.2 compiler sources into `build/toolchain/ppcrossa64` (`make
toolchain ARCH=arm64`; it takes seconds and installs nothing). Release
3.2.2 has no win64 target for AArch64 and no internal AArch64 assembler,
so GNU binutils for AArch64 (`aarch64-linux-gnu-as`, `-ld`, `-objcopy`)
do the assembling and linking:

- The **loader** is compiled for `linux` (AAPCS64 is also the UEFI calling
  convention on AArch64), linked by `ld -pie` into a position independent
  ELF (`boot/uefi/arm64/loader.ld`) and converted by `objcopy -O
  pei-aarch64-little --subsystem efi-app` into `BOOTAA64.EFI`. The
  conversion makes no PE base relocations, so the image relocates itself
  first thing (`LoaderEntry.s` applies the ELF's `R_AARCH64_RELATIVE`
  relocations found through `_DYNAMIC`) and carries one empty `.reloc`
  block so the firmware loads it anywhere.
- The **kernel** is compiled for `linux` and linked by `ld` with
  `kernel/link/arm64.ld`, as on x86-64.

AArch64 division does not trap, so the compiler checks divisors itself
and calls `fpc_divbyzero`, which the freestanding System unit provides
(the kernel panics); it also calls `Move` for large copies, which the
System unit provides too.

## Unsigned loop counters

Free Pascal converts a for-loop's bounds to the counter's type. With an
unsigned counter (Byte, Word, LongWord, QWord, SizeUInt, PtrUInt, an
alias of one or a subrange from 0) a bound of `Count - 1` becomes the
type's largest value when `Count` is 0, and `for Index := 0 to Count - 1`
runs four billion (or 2^64) times instead of not at all; so does
`for Index := Count - 1 downto 0`, and `High()` of an empty dynamic or
open array is -1 too. An empty codec list hung the Bluetooth thread this
way on real hardware.

So 32-bit and smaller loop counters are signed (Integer, LongInt): a
LongInt compares and computes exactly with LongWord and QWord values. A
64-bit counter is different: Free Pascal compares an Int64 with a QWord
as two Int64s, so `Index < High(QWord)` is false; a counter that meets
QWord values (addresses, sizes, `High(QWord)` markers) stays unsigned and
its loop gets a guard (`if Count > 0 then`) unless the count cannot be 0.

`make unsigned-loop-check` (`scripts/check-unsigned-loops.py`, also run
by `make test`) flags every for-loop in the kernel, the libraries, the
programs and the tools whose counter is unsigned (a local, parameter or
unit variable, resolved through nested routines and type aliases) and
whose `to` bound subtracts from a variable (or is `Pred()` of one, or
`High()` of a dynamic or open array), or whose `downto` start or lower
bound does; constant expressions are fine. It accepts a loop guarded
right where it starts: the then-branch of `if Count > 0` (or `<> 0`,
`>= N`, and-ed with others), or just after `if Count = 0 then Exit;` (or
Break, Continue, or-ed with others). A loop whose count cannot be 0 for a
reason further away carries a reviewed exemption on its header line that
says why: `{ unsigned-loop: Count >= 1 (checked above) }`.

## Inline routines and incremental builds

Free Pascal 3.2 keeps an inline routine's node tree out of every `.ppu`
checksum (`tprocdef.ppuwrite`, `compiler/symdef.pas`: the tree is
written with `do_crc` off), so changing only the body leaves the units
that inlined it compiled with the old body; FPC's `-vu` output shows the
unit's checksums unchanged and the users loaded from their `.ppu`. The
`.ppu` bytes themselves do change (FPC writes identical bytes for an
unchanged interface and inline bodies, even after a touch or a changed
ordinary body), but nothing in FPC compares them.

The build works around it before each compile with
`scripts/invalidate-stale-units.py`: the kernel with its unit folders,
the loaders and the host tools and tests through
`INCREMENTAL_FPC`/`HOST_FPC` (`--compile`, folders from the run's
options). A unit with inline routines is hashed whole, so even a comment
in it recompiles its users (about 1100 kernel units for
Kernel.ProcessorTopology, 11 s instead of 6); a `.ppu`-byte comparison
after the compile would be exact but needs a second compiler run, and was
left for later. The userland groups rebuild their unit folders whole. See
docs/Building.md, "Incremental builds and inline routines", and
`make incremental-inline-check`.

## Checked builds

The compiler warns about neither a wrapped loop bound nor any other
value out of its range; range (`-Cr`) and overflow (`-Co`) checks stop
each at its line when it runs. Two places turn them on:

- Every host test tool (`build/tools`, the `*-test` targets) is built
  with `HOST_TEST_FLAGS` (`-Cr -Co -gl`, in the Makefile): a failed
  check is runtime error 201 or 215 (ERangeError, EIntOverflow) with the
  file and line of each frame, and the test fails.
- `make CHECKED=1 ...` builds the kernel and the userland with the same
  checks into `build/amd64-checked` (`build/arm64-checked`): units,
  images and disks of their own, never mixed with the normal build's;
  `make CHECKED=1 esp test-disk system-disk` then
  `scripts/test-qemu.sh amd64 build/amd64-checked/esp
  build/amd64-checked/test-disk.img build/amd64-checked/system-disk.img`
  boots it with the core tests, and the other QEMU tests take its
  directories the same way. The CI's `checked` job
  (`scripts/ci/build-in-container.sh checked`) does that and the panic
  trace test on every push. Release images stay unchecked.

In the checked kernel a failed check calls the freestanding System
unit's `fpc_rangeerror` or `fpc_overflow`, which hand the address the
check would have returned to and its frame to `RuntimeCheckHandler`;
`Kernel.RuntimeChecks` installs a panic there as the first thing the
kernel does (code 0x0C, `PanicRuntimeCheckFailed`). The build writes
the file and line of every such call (`make-kernel-symbols.py
--check-sites`, from the image's debug information) beside the symbol
table, and the panic names them (`Debug.CheckSites`):

```
Reason: range check error (runtime error 201) in the kernel

  At kernel/Kernel.PanicTest.pas:85, in Kernel.PanicTest.PanicTestInnermost+0x3E

Back trace:
  #0 0x... Kernel.PanicTest.PanicTestInnermost+0x3F
  ...
```

The panic takes no lock, uses no heap and waits for nothing, so a check
that fails in an interrupt handler stops the system the same way
(`testpanic=range`, `scripts/test-panic-trace.sh`, checks the panic in
either build; the line only in the checked one). The checked programs
add `-gl`, so a program's runtime error names the lines of its own
frames (see Line information); the libraries do not, because their
debug information would refer to type entries of units in other
libraries (`DBG_$...` symbols, which no library exports), and no
program built with debug information against them would link then.

Arithmetic that wraps on purpose - hashes, checksums, CRCs, random
generators, ciphers and big number limbs, sequence numbers and
identifiers that count modulo 2^n - says so where it happens, around
the routine and with the reason:

```pascal
{$push}{$Q-}{$R-} { FNV multiplies modulo 2^64 }
function KeyHash(const Key: string): QWord;
...
{$pop}
```

or through a typed helper that does (`SequenceAdd`, `SequenceSubtract`
and `SequenceDistance` in `Network.TcpSequences` for TCP's sequence
numbers), or with an explicit typecast where a counter of a small type
wraps (`FIdentifier := Byte(FIdentifier + 1)`). `{$Q-}` alone where
only an overflow is meant keeps the index checks. Never for a whole
unit or tool to make a test pass. A dynamic array that may be empty is
passed as `PByte(Bytes)` (nil when empty), not `@Bytes[0]`, which the
range check refuses. (Units of the JavaScript engine and the content
blocker still turn both checks off for the whole unit, from before.)

Two traps the checked kernel found: `SizeOf` (and `Length`) are signed,
so `Address + SizeOf(T)` with a QWord above 2^63 - every kernel
address - is computed as an Int64 and fails the range check; write
`Address + QWord(SizeOf(T))`. And a folded constant like
`QWord(Kind) shl 40` is an Int64 too, which turns a whole `or` of QWord
parts signed; cast the folded value (`QWord(QWord(Kind) shl 40)`).
On AArch64 the cross compiler itself needed a fix
(`toolchain/fpc/patches/0009-aarch64-unsigned-overflow-check-of-large-constants.patch`):
it turned `X + $FFFF800000000000` into `X - $800000000000` and then
tested the wrong carry, so the checked kernel's first `PhysicalToVirtual`
reported an overflow; an unsigned 64-bit sum with its carry checked now
keeps the constant.
Sources from elsewhere stay unchecked in the checked build: Free
Pascal's RTL, its packages and the native compiler
(`FPC_PACKAGE_FLAGS` and `NATIVE_COMPILER_FLAGS` filter the checks out)
and the ports (`ports-fpc.settings` likewise); the
system's libraries they link with are checked. The checked build builds
no port at all: its system disk carries the normal build's
`build/<arch>/ports/image-root` as it is (the checks change no class
layout and no exported symbol, so Lazarus and its LCL samples run
against the checked libraries unchanged). If the normal build has no
ports yet, the checked build makes them once, in the normal build's
folder (`make ports-image` without `CHECKED`); `make system-disk`
without `CHECKED` keeps them up to date, the checked build never
touches them.

## Warnings

The loader, the kernel, the userland (normal and checked, amd64 and
arm64) and the host tools build without a single Free Pascal warning in
our own sources. A new warning is fixed where it starts, never silenced:
no `{$warn ... off}` for a unit, no `-vm`, and `{$push}{$warn N off}`
only around a known compiler false positive, with a comment saying so.
What the warnings found and how each kind is fixed:

- "function result variable of a managed type does not seem to be
  initialized" at `SetLength(Result, ...)`: a managed result (dynamic
  array, string) is not necessarily empty when the function starts - the
  caller may pass its own variable or a reused temporary - and
  `SetLength` keeps what is there. `Result := nil;` (or `''`) first.
  A record result with a managed field is cleared with
  `Result := Default(T)`, never `FillChar`, which overwrites a live
  reference.
- "Comment level 2 found": a `{ ... }` comment that holds braces (CSS
  and JavaScript examples, ASN.1) becomes `(* ... *)`, in which braces
  do not nest.
- "Converting pointers to signed integers": a number kept in a pointer
  (a list item's `Data`) comes back through `PtrUInt`.
- "unreachable code" behind a per-architecture constant
  (`ArchPriorityRegisterMayBeStale`): `{$if Constant}` compiles the code
  in or out instead of testing it.
- "An inherited method is hidden": an event handler named like a
  virtual method of the class (`KeyUp`, `TextChanged`, `Apply`,
  `Dispatch`) is renamed.
- "does not seem to be initialized" for a buffer only passed with a
  length of 0, or an `out` array read behind a count: the command is
  sent without data (`SendWithoutData`), the array cleared first.

The all-messages pass (`-vewnhi`, hints and notes on, once, not in the
normal build) found what no warning showed: a set test (`X in [...]`)
of a 64-bit value looks at its low 32 bits only (Free Pascal 3.2), so
`Flags in [A, B]` accepted flags with high bits set - use `case` or
compare; and a local named like a field of a `with` record is that
field inside the `with` (a chip-version mask compared with itself).
Its hints "Parameter not used", "Conversion between ordinals and
pointers is not portable", "marked as inline is not inlined" and most
"does not seem to be initialized" (a variable filled by `FillChar`,
`Move` or a `var` parameter) are noise; "The left operand of the IN
operator should be byte sized", "is assigned but never used" and
"Value parameter ... is assigned but never used" are worth a look.

`COMMON_FLAGS` (and `HOST_TOOL_FLAGS`, part of `HOST_TEST_FLAGS`) pass
`-vb`, so each message names its file with the full path, and
`scripts/check-build-warnings.py LOG...` (or `-` for standard input)
reads build logs and fails on any warning in a file of the source tree
outside `build/`; warnings in sources from elsewhere - Free Pascal's
RTL and packages (`variant.inc`, `classes.inc`, `sqlite3.inc` from
`/usr/lib/fpc/src`), the native compiler's sources (`target.pas`), the
ports - are counted (`--all` lists them) but do not fail it. The CI's
`check` and `checked` jobs run it on their build's output (the
"Compiler warnings" section of `scripts/ci/build-in-container.sh`).
To check a local build: `make esp test-disk system-disk 2>&1 | tee
build.log`, then `scripts/check-build-warnings.py build.log` (a unit
already compiled prints nothing again, so check a clean build). The
build does not use `-Sew` (warnings as errors): the same flags compile
the native compiler and upstream units, whose warnings are not ours to
fix, and another Free Pascal release (the CI's) may warn about more.

## Native Free Pascal

The system compiles Pascal programs for itself: `/bin/fpc` (the driver)
and `/bin/ppcx64` (`/bin/ppca64` on AArch64) are Free Pascal 3.2.2 built
as FreePascalOS programs, with the runtime library and the system's own
libraries as their units. `fpc hello.pas` in a shell makes a program that
runs; a program of several units, a `library`, and the system's own tools
(`userland/commands/coreutils/wc.pas`, `sha256sum.pas` against libcoreutils and
libcryptography) build the same way, and the compiler compiles itself
(about 5.5 s under KVM; the result compiles itself again to the same
size).

### A target of its own

Release 3.2.2 has no FreePascalOS, so the userland used to borrow the
`linux` target with `UNIX` and `LINUX` undefined. That works for cross
compiling, but not for a compiler that runs here: the compiler's idea of
its own system (`source_info`, its default target, where it looks for
`fpc.cfg` and the units), the target's name in unit folders
(`x86_64-linux`), and every build tool keyed on the target's name -
fpmake's and fpcmake's OS lists, Lazarus's `$(TargetOS)`, its package
conditions and widget set defaults - would all say Linux, and Linux code
paths (`BaseUnix`, `/proc`, glibc) would be taken. So the compiler gets
real targets, `x86_64-freepascalos` and `aarch64-freepascalos`
(`system_x86_64_freepascalos` = 104, `system_aarch64_freepascalos` =
105 in the ppu's target field), as a patch set against the 3.2.2 sources
in `toolchain/fpc`:

- `compiler/systems/i_fpos.pas` (the target records) and `t_fpos.pas`
  (imports, exports and both linkers), new files laid over the sources;
- `patches/0001-freepascalos-target.patch`: the targets in `systems.inc`
  and the system sets of `systems.pas` (each wherever Linux on the same
  processor is: weak linking, exports from programs, the x87 extended
  size, AArch64's caller-copied value parameters, the "no executable
  stack" note), the linkers `ld_freepascalos` and
  `ld_int_freepascalos`, and the assemblers that may write for it;
- `0002-elf-position-independent-executables.patch`: the internal ELF
  linker writes position independent executables (below);
- `0003-freepascalos-host.patch`: the compiler and the driver running
  here (`fpc.cfg` in `../etc` beside the executable, `~/.fpc.cfg`, the
  units in `/usr/lib/fpc/<version>`, programs found through `PATH`, an
  internally linked program made executable with the umask applied, as
  GNU ld does);
- `0004-ppudump-target-names.patch`: ppudump names the new targets;
- `0005-units-in-shared-libraries.patch`: a unit that lives in a shared
  library (see below) brings its library into the link;
- `0006-smart-linking-with-units-in-libraries.patch`: smart linking
  (`-XX`, which Lazarus's release build modes ask for) keeps a
  FreePascalOS program linked against the libraries its units live in
  (for other targets `-XX` drops `-XD`, and the runtime library's
  objects are not on the system to link statically) and smart links
  the other units; a unit marked as living in a shared library is not
  looked for as an object;
- `0007-environment-variables-of-other-systems.patch`: `GetEnvPChar`
  of a system that is neither Unix nor Windows copied from the first
  character of an empty variable's value, which has none; the native
  compiler crashed expanding `$...$` in a message (compiling LazUtils);
- `0008-debug-information-with-smart-linking.patch`: with DWARF debug
  information `-XX` no longer forces static linking on FreePascalOS:
  smart linking is dropped and the program stays linked against the
  libraries (see "Line information").

`toolchain/fpc/prepare-source.sh` copies the compiler sources from
`FPC_SOURCE` (the fpc-src package, Debian's and Ubuntu's fpc-source in
`/usr/share/fpcsrc/3.2.2`, or the official `fpc-3.2.2.source.tar.gz`
unpacked), lays the new files over them and applies the patches. The
patches apply to Debian's patched tree too (the `systems.pas` hunks keep
clear of the `systems_ppc_toc` block its ppc64el-toc-fixes adds), and
the message tables Debian's cleaned sources lack (`msgtxt.inc`,
`msgidx.inc`) are made with the compiler's `msg2inc` from `errore.msg`;
`scripts/build-cross-compiler.sh` builds the host's
compiler from the result (`build/toolchain/ppcx64`, which also compiles
the loader for win64 and the kernel for linux, and `ppcrossa64`). The
whole userland is compiled for the new target. The target defines
`FREEPASCALOS` and neither `UNIX` nor `LINUX`, makes position
independent code by default (`tf_pic_default`), starts programs in
`si_prc` and libraries in `si_dll` (`systems_internal_sysinit`, so the
compiler adds them itself), defines `FPC_HAS_INDIRECT_ENTRY_INFORMATION`
on both processors, and takes extra unit folders from `FPOSUNITS`.
Code generation is Linux's: the runtime library's objects compiled for
`linux` and for `freepascalos` are byte for byte the same on x86-64; on
AArch64 only `fpintres` differs, which now finds the resources through
the entry information as on x86-64.

### Linking

x86-64 programs need no other tool: the compiler's internal assembler
writes the objects and its internal ELF linker links them. Release 3.2.2
could link only fixed address executables and shared libraries, so patch
0002 adds position independent executables (`TElfExeOutput.
PositionIndependentExecutable`, set by `t_fpos` for programs): ET_DYN,
linked at address zero, every absolute address and every GOT entry of a
symbol of its own getting a RELATIVE relocation (as in a shared
library), functions of libraries called through the PLT without a
canonical address in the program and no copy relocations (the code is
position independent, so neither is needed), no interpreter, and an
entry point. Segments are aligned to 4 KiB (`-z max-page-size=4096`).
The loader's other needs hold already: a System V hash table, `DT_NEEDED`
for each library, DT_INIT `FPC_SHARED_LIB_START` and DT_FINI
`FPC_LIB_EXIT` for libraries, and only the relocation types it applies.

The other linker is GNU ld (`-Xe`; and on AArch64, which has neither an
internal assembler nor an internal ELF linker in 3.2.2, the compiler
runs `as` and `ld`): programs `-pie --no-dynamic-linker -e _start`,
libraries `-shared -Bsymbolic -soname lib<name>.so` with the init and
fini functions, both `--hash-style=sysv -z max-page-size=4096 -z
noexecstack` - the same switches the userland's own build uses - with
the objects and `-l<library>` in an implicit linker script (`link.res`),
and a version script keeping everything but the `exports` local in a
library that names them. On the host both are checked on every build
of the test (`native-fpc-test` links with the internal linker; GNU ld
was checked by hand on both processors).

In the guest, `as` and `ld` are the `binutils` port (`ports/devel/
binutils`, on the system disk through `ports/image.list`): binutils 2.47
built by the C toolchain with host = target = the system's own triplet,
from the same release and the same patch as the cross binutils (the
port's patch is a symbolic link to `toolchain/patches/binutils`),
linked against mlibc's `libc.so`, without plugins, NLS, gprof(ng) or
the debugger. It installs `as`, `ld`, `ar`, `ranlib`, `nm`, `objcopy`,
`objdump`, `readelf`, `size`, `strings` and `strip` in `/usr/local/bin`,
which `fpc.cfg` names with `-FD` (and which is on every `PATH`). On
AArch64 native Free Pascal assembles and links with them; on x86-64 the
internal assembler and linker stay the default and these serve C work.
A checkout without the C toolchain makes a system disk without them,
and the coretest line that compiles in the guest is then skipped on
AArch64 (it checks for `/usr/local/bin/as`).

### Line information

`-gl` (and Lazarus's debug build modes, which new projects get) makes
the compiler add Free Pascal's `lnfodwrf` to a program: back traces
then name the routine, line and file of each address in a module built
with debug information. `lnfodwrf` is the generic unit, in libsystem
with the rest of the runtime library; under it `rtl/fpc/exeinfo.pp`
replaces the generic `exeinfo`: `GetModuleByAddr` asks the kernel's
loader which module an address lies in and where it was loaded
(`CallGetModuleDetails`) and the file it came from as the process names
it (`CallGetModulePath`, 279), so the program and libraries are found
wherever the loader put them; the ELF sections are read from that file.
A back trace written that way still ends with the module list (exeinfo
calls the runtime's `NoteModuleBackTrace`):

```
An unhandled exception occurred at $00000182832DBC24:
Exception: line info
  $00000182832DBC24  INNER,  line 5 of gltrace.pas
  $00000182832DBC69  OUTER,  line 10 of gltrace.pas
  $00000182832DBC7E  main,  line 13 of gltrace.pas
```

With DWARF, Free Pascal turns smart linking (`-XX`) into static linking
on most targets; on FreePascalOS, whose runtime library is only in
libsystem.so, it drops smart linking and keeps the program linked
against the libraries (patch 0008). Stripped programs (the ports'
packages) have no line information.

### Units in libraries

The runtime library and the Sys.* units are in `libsystem.so`, not
copied into each program, and the other libraries likewise. A program
the native compiler links must therefore link against the library rather
than the units' objects. Free Pascal has the mechanism (ppumove, from
the days of Linux shared RTLs): a unit's ppu marked "in library" and
"shared linked" names its library, and a program compiled with `-XD`
(link shared) links `-l<library>` instead of the unit's object. 3.2.2
skipped such units altogether (it took them for units of dynamic
packages), which patch 0005 undoes for units without a package. The
build runs ppumove (`-b`: the library itself is already made) over
copies of the userland's ppus, library by library; `si_prc` and
`si_dll` stay ordinary units with their objects, since they are linked
into every program and library.

### On the system disk

`toolchain/fpc/fpc.mk` (included by `userland.mk`) stages, in
`build/<arch>/user/fpc-root`, and `make-system-disk.sh` copies:

| Path | What |
|---|---|
| `/bin/fpc` | the driver: runs `ppcx64` / `ppca64` from beside itself or `PATH` |
| `/bin/ppcx64`, `/bin/ppca64` | the compiler (stripped; about 4.4 MB) |
| `/etc/fpc.cfg` | `-Fu/usr/lib/fpc/$fpcversion/units/$fpctarget/*`, `-XD`, `-Fl/lib`, `-OoNOSTACKFRAME` (frames for back traces), `-CE` on AArch64, `-l -viwn` |
| `/usr/lib/fpc/3.2.2/units/<cpu>-freepascalos/rtl` | the runtime library's units (libsystem) and `si_prc`, `si_dll` with their objects |
| `.../system`, `cryptography`, `coreutils` | the units of those libraries (`NATIVE_FPC_LIBRARIES`, `all` for every library's) |
| `.../fcl-base`, `fcl-xml`, `fcl-process`, `rtl-extra` ... | Free Pascal's packages (below), ordinary units; `NATIVE_FPC_PACKAGES` names those on the disk |

About 100 MB in all on x86-64 with every package (a third of it
rtl-generics' `generics.collections.ppu`, as in any Free Pascal 3.2.2
installation), 11 MB without them; on AArch64, whose system image is
the Raspberry Pi's RAM disk, `NATIVE_FPC_PACKAGES` defaults to the
packages command line programs use most (rtl-objpas, rtl-extra, hash,
paszlib, fcl-base, fcl-process, fcl-xml, fcl-json, fcl-net). The system
disk grows to fit; `NATIVE_FPC=no` leaves it all out. The compiler and the driver are linked
by GNU ld from the host's cross compilation like the other programs.
Programs a user compiles are linked by the internal linker on x86-64.

`fcl-process` for FreePascalOS (`toolchain/fpc/packages/fcl-process`)
starts programs with `Sys.Processes.StartProgram`, giving them the pipes
of `poUsePipes` (or `/dev/null` for `poNoConsole`) as standard handles,
an environment and a working folder; it waits on the process handle
(`WaitForProgramWithTimeout`, so `Running` and `WaitOnExit(Timeout)`
work), stops, continues and ends programs through the job control and
end request calls, and a pipe reports something to read when
`CallWaitForHandles` says so (`NumBytesAvailable` then says 4096: a read
returns what is there). `RunCommand('fpc', ['-iV'], S)` works, as the
Lazarus IDE will need.

On AArch64 `ppca64` runs here and writes the assembly and the link
script, then needs GNU `as` and `ld` in `PATH` (the binutils port for
`*-freepascalos`); without them `fpc -s` stops after writing
`ppas.sh`.

### Free Pascal's packages

The packages the Lazarus IDE, its default packages and lazbuild use
(found from what LazUtils, CodeTools, the LCL, the IDE and its packages
`use`) are compiled for FreePascalOS from the 3.2.2 sources into the
native compiler's unit tree, one folder each, as ordinary units linked
into the programs that use them (`toolchain/fpc/packages/packages.mk`,
included by `fpc.mk`; `make fpc-packages`):

| Package | What, and what is the system's own |
|---|---|
| rtl-objpas | the units the runtime library lacks: FmtBCD, StdConvs, WideStrUtils, Nullable, Rtti |
| rtl-extra | `sockets` on the kernel's network sockets (Sys.Sockets) and local sockets (Sys.LocalSockets: `AF_UNIX`, paths and abstract names), translating `sockaddr_in`, `sockaddr_in6` and `sockaddr_un`; `serial` on the serial ports' controls; ucomplex, objects, matrix, real48utils |
| rtl-console | crt, keyboard, video and mouse on the system's terminals (`TerminalIO`: raw mode through termio, ANSI escape sequences out, VT100 and xterm key sequences in); no mouse (the terminals report none) |
| rtl-generics, rtl-unicode | Generics.Collections and friends; the bidi units |
| hash, paszlib, pasjpeg, libtar, tplylib, regexpr | as they are |
| fcl-base | in full; `TEventLog`'s system log is a file in `/var/log` (the system has no log daemon) |
| fcl-xml, fcl-json, fcl-image, fcl-res, fcl-passrc, fcl-js | as they are (fcl-image without FreeType) |
| fcl-registry | TRegistry in an XML file (xmlreg), as everywhere but Windows |
| fcl-extra | daemons as the service manager's services: `--background` starts the program again detached, end requests (Sys.Termination) stop the daemons |
| fcl-process | TProcess and pipes (above); simpleipc on local sockets: the server listens on `fpc-simpleipc/ID` in the abstract namespace (with `-PID` unless Global), a client connects and writes each message, whole messages are read as they come |
| fcl-net | ssockets with FreePascalOS branches (patch: Unix sockets on local sockets, non-blocking connects and the accept loop on `SocketWaits`, the kernel's socket waits, timeouts in milliseconds); the resolver's host lookups on Sys.HostNames, a table of well-known services |
| fcl-db | the base: datasets (the LCL's data controls use them), in-memory, CSV, SDF and JSON datasets, the SQL parser, sqldb's framework without the client libraries' connections; not TDbf (its file locking is Unix's or Windows') |
| fcl-web | the base: HTTP definitions, the HTTP client and server, routes, sessions, JSON-RPC (no server module glue) |
| fcl-fpcunit, chm | the test framework; CHM files (the IDE's help) |
| fpmkunit, fppkg | fpmake's unit knowing `freepascalos` as a target, and fppkg's (the IDE's package configuration uses them), with FreePascalOS paths laid out as Unix's (patches) |

`toolchain/fpc/prepare-packages.sh` copies the packages from
`FPC_SOURCE/packages` into `build/<arch>/fpc/package-source`, lays
`toolchain/fpc/packages/<package>/` over them (the platform layers,
mostly `src/freepascalos/`: the FreePascalOS variant of a package's
per-system include files and units, on the system's own calls) and
applies `toolchain/fpc/packages/patches/*.patch` (fpmkunit's target
list, ssockets' and fppkg's FreePascalOS branches). Each package's
units are compiled with `USER_FLAGS` against the runtime library and
the system's units, a unit list and the packages it needs each, so the
units are checked against the same RTL as the userland. Left out:
other systems' interfaces (winunits, x11, gtk ...), C library bindings
(fcl-db's connections, openssl, iconvenc), fcl-async (epoll and kqueue;
nothing here uses it), the web servers' module glue, rtl-extra's ipc
(System V IPC) and printer, fpindexer.

For tools on the host that run the compiler themselves (lazbuild),
`fpc.mk` writes the cross compiler's configuration for FreePascalOS
programs, `build/<arch>/user/fpc-cross/fpc.cfg` (`-Tfreepascalos`, the
staged unit tree with its packages, `-XD -Fl` the build's libraries):
`PPC_CONFIG_PATH` pointing at its folder makes `build/toolchain/ppcx64`
build programs as `/bin/fpc` builds them on the system. The ports reach
the packages through `fpc_packages` and this configuration through
`${FPC_CROSS_CONFIGURATION}` (ports/README.md).

### Ports

The compiler itself is not a port but part of the build: inputs
`FPC_SOURCE` and the userland's build, `toolchain/fpc/` holding the
patches and new files, `prepare-source.sh`, `prepare-packages.sh`,
`fpc.mk`, `packages/packages.mk` and the configuration, output the
staged tree `build/<arch>/user/fpc-root` (laid out as installed), which
the system disk copies. Ports build on it: an fpc port names Free
Pascal's packages with `fpc_packages`, and devel/lazarus (lazbuild)
runs the cross compiler with the cross configuration (above).

### Tests

A coretest line compiles a program and a unit of its own with `/bin/fpc`
in the guest and runs the program (it prints the expected line and a
note on standard error when the system disk has no compiler). On the
host, `make native-fpc-test` (part of `make test`) checks that the
staged compiler and driver are programs the loader takes (64-bit ELF
for the processor, ET_DYN with an entry, no interpreter, needing
`libsystem.so`, DT_HASH, no text relocations, only RELATIVE, 64,
GLOB_DAT, JUMP_SLOT and COPY relocations), that `fpc.cfg` links shared
and finds the units, that System, SysUtils and Sys.Files are
FreePascalOS units marked as living in their library while `si_prc` is
not, and links a sample program with the internal linker and checks it
the same way.

`make fpc-packages-test` (part of `make test`) compiles a program per
group of packages against the system's units with the cross
configuration (`tools/FpcPackagesTest`: fcl-base; fcl-xml's DOM,
XMLRead, XMLWrite and XPath; fcl-json; fcl-image writing and reading
PNG, JPEG and BMP; fcl-res; fcl-registry; fcl-process with simpleipc;
fcl-net with a TCP echo over the loopback and a local socket pair;
fcl-db; fcl-web; fcl-passrc and fcl-js; fpmkunit and fppkg; rtl-console
decoding keys; the smaller packages) and checks them as programs the
loader takes, and that the packages' units are ordinary FreePascalOS
units. Run on the system, each prints `PACKAGE: N checks passed`; all
of them did on x86-64. A coretest line has lazbuild (the lazarus port,
on the system disk) build a LazUtils project with `/bin/fpc` and runs
it.

### Towards Lazarus

Done: Free Pascal's packages the IDE uses (above), and Lazarus 4.8
taught the `freepascalos` target with its non-graphical parts running
here: the devel/lazarus port builds lazbuild, LazUtils, CodeTools,
BuildIntf, the IDE's configuration packages and the LCL with its
`nogui` widget set for FreePascalOS, and on the system lazbuild builds
projects with `/bin/fpc`, compiling the packages they require first
(docs/Lazarus.md, "Building"). The port's patches (67, with the widget set's and the IDE's) give Lazarus
branches of its own for the system where it asks for Unix or Windows:

- LazUtils: `freepascaloslazfileutils.inc` (file names and sizes,
  symbolic links followed with Sys.Files, executable, readable and
  writable by `CheckPathAccess`, file descriptions from the node's
  kind and mode), FileUtil and lazsysutils without Unix units (`Now` is
  UTC here), the processor count from Sys.SystemUsage, the file cache
  following links as on Unix;
- CodeTools: `freepascalos` (and `FreePascalOS`) in the lists of
  systems, `x86_64-` and `aarch64-freepascalos-nogui` among the
  combinations; the target's defines come from the compiler, as for
  every target;
- the IDE's packages: `include/freepascalos/lazconf.inc` (Lazarus in
  `/usr/local/share/lazarus`, the configuration in `~/.lazarus` and
  `/usr/local/etc/lazarus`, the system's browser), `.so` libraries with
  `lib`, IDEProcs' backups with the file's mode (Sys.Files) and the host
  name (Sys.Information), absolute paths and links in the search path
  code, `FreePascalOS` in the build dialog's systems;
- the LCL: OpenURL and OpenDocument on the system's desktop programs
  (the Browser, Files, Notepad, the Image Viewer), `freepascalos` as
  the default widget set, `/` as the file dialogs' root, the property
  storages in the home folder.

Where a Unix branch was right (paths written as on Unix, symbolic
links, the home folder), the patch says why. lazbuild for the system is
built by a lazbuild for the build machine, made from the same patched
sources, with `--os=freepascalos` and the cross configuration: the way
the IDE will be built, `lazbuild --os=freepascalos --ws=freepascalos
--compiler=build/toolchain/ppcx64 ide/lazarus.lpi` with
`PPC_CONFIG_PATH` set.

Done too: **the LCL's widget set over libwindowing and libcontrols**
(`lcl/interfaces/freepascalos`, `LCLPlatform` `lpFreePascalOS`, the
target's default and in CodeTools' combinations), in the port's
patches. docs/Lazarus.md was its brief, and now also says what it
implements:

- a `TWidgetSet` descendant whose loop is libwindowing's (with the
  idle hook, timers on `Controls.Timers`, handles to watch, messages
  posted from any thread);
- handles that are native controls, whose events become `LM_*`
  messages, with keys going to the LCL first so its shortcuts, actions
  and dialog keys win;
- device contexts and GDI objects over libdrawing (smoothed strokes
  with widths, caps, joins and dashes, coverage fills, hatches,
  regions, raw images in BGRA, masks, inverting raster operations) and
  text over libfont;
- the clipboard and primary selection, monitors, metrics, cursors and
  pointer pictures, the caret, and theme services that paint the
  LCL-drawn buttons, check marks and arrows with libcontrols' own
  painting;
- a `TWS*` class for forms (border styles, title buttons, stay on top,
  taskbar, icons, owners, opacity, shapes, size limits, modal loops,
  MDI on `TMdiArea`), the standard controls, check lists, spin edits,
  bit buttons, page controls, list views, status bars, progress and
  track bars, the calendar, the tray icon, menus and popup menus, and
  the common dialogs. Every other LCL class gets the LCL's own `TWS*`
  class, because the LCL needs one per class.

The classes the LCL draws on every widget set (tree views, tool bars,
grids, panels, speed buttons, up-downs, header controls) run on
libcontrols' canvas control. The port builds the LCL with it and five
samples (`lclcontrols`, `lclpaint`, `lclpages`, `lclmenus`, `lclmdi`),
which it installs. lazbuild on the system builds LCL programs with
`/bin/fpc`. `make lcl-test` (`scripts/test-lcl.py`) drives the samples
with keys and the pointer in the graphical session, each under
`HEAP_CHECKS=all`, and a coretest line
starts one under a display server. The libraries gained list view
columns inserted and deleted anywhere, and their units are now staged
for the native compiler on x86-64.

Done too: **the IDE** (`lazarus` and `startlazarus`), built by the
port with the build machine's lazbuild from a copy of `ide/lazarus.lpi`
with its compile reasons on (`files/build-ide.sh`; Lazarus builds its
IDE with make) and installed in `/usr/local/share/lazarus`. On the
system it starts with the main bar, the component palette, the object
inspector, SynEdit's source editor and the messages window; the form
designer takes components from the palette; projects are made, saved,
built with `/bin/fpc` and run without debugging; files are opened and
saved; code completion reads the sources of the system's units, which
the native compiler's tree now carries in `/usr/share/fpcsrc/3.2.2`
(`toolchain/fpc/stage-sources.sh`, x86-64). AnchorDocking is installed
and off by default (docked, the IDE comes up, its headers still need
work). `test_ide` in `scripts/test-lcl.py` drives it under
`HEAP_CHECKS=all` (docs/Lazarus.md, "The IDE on the system").

Done too: **debugging in the IDE**. FpDebug has FreePascalOS classes
(`fpdbgfreepascalosclasses.pas`, in the port's patches, modelled on
FpDbgWinClasses) over the kernel's process control ("Process control
(debuggers)" below: debug ports, debug events, another process's memory
and registers), and LazDebuggerFp is the IDE's default debugger through
the port's settings: Run (F9) builds and starts a project under it,
with breakpoints, stepping, the call stack, the locals, watches,
Evaluate/Modify, Pause, Stop and stopping on exceptions; `test_debugger`
in `scripts/test-lcl.py` drives it (docs/Lazarus.md, "Debugging").
FpDebug needed one fix of its own for the system's position independent
programs: a DWARF 2 `DW_FORM_ref_addr` (a type in another unit's
compile unit, as every LCL class is to a project) was relocated like an
address by the program's load bias.

What is left:

- **Docking polish and the docked form editor**, input methods,
  `TOpenGLControl` (an `LCLOpenGL` backend on Mesa) and drag and drop
  between programs (docs/Lazarus.md, "What the IDE needs from the
  widget set still").
- **Debugging on AArch64**: FpDebug has no AArch64 classes, and the
  kernel gives no single steps or hardware watchpoints there yet.
- **Memory and disk**: the IDE is an executable of 34 MB and the units
  it compiles take hundreds; it is better a package (or another volume) than
  part of every system disk, and the RAM disk the Pi boots from.
