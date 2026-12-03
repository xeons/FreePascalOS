# Lazarus

## Building

Lazarus 4.8 is a port, `ports/devel/lazarus`: the GitLab release
archive, 21 patches teaching it the `freepascalos` target (LazUtils,
CodeTools, the IDE's packages, the LCL; see "Towards Lazarus" in
docs/Architecture.md), and a few files of the port's own. Nothing is
built from a tree outside the ports framework, and neither Lazarus's
nor Free Pascal's sources are kept in the repository.

### What it needs

- Free Pascal's packages built for the system, which `make native-fpc`
  stages with the native compiler (`toolchain/fpc/packages/packages.mk`:
  fcl-base, fcl-xml, fcl-json, fcl-image, fcl-res, fcl-registry,
  fcl-db's base, fpmkunit, fppkg, ...); `make port-lazarus` and the
  system disk build it first;
- the cross compiler (`build/toolchain/ppcx64`, or `ppcrossa64` with
  GNU binutils for AArch64) and its configuration for FreePascalOS
  programs, `build/<arch>/user/fpc-cross/fpc.cfg` (`fpc.mk`): the
  staged units, linked shared against the build's libraries;
- the build machine's own Free Pascal 3.2.2 and make, for a lazbuild
  that runs on the build machine.

### How it is built

`make port-lazarus` (`scripts/ports.py package lazarus`) unpacks and
patches the sources in `build/<arch>/ports/lazarus/work`, then:

1. `make lazbuild` in the patched tree with the build machine's fpc:
   a lazbuild for the build machine (Lazarus's own Makefiles, which
   know Linux), kept as `build/<arch>/ports/lazarus/host-lazbuild`;
2. that lazbuild builds `ide/lazbuild.lpi` for FreePascalOS:

   ```
   env LC_ALL=C.UTF-8 PPC_CONFIG_PATH=build/amd64/user/fpc-cross \
       host-lazbuild --max-process-count=1 --pcp=WORK/lazarus-configuration \
       --lazarusdir=SOURCE --os=freepascalos --cpu=x86_64 --ws=nogui \
       --compiler=build/toolchain/ppcx64 --bm=Release SOURCE/ide/lazbuild.lpi
   ```

   which compiles LazUtils, FreeType, CodeTools, BuildIntf, LazEdit,
   the LCL (LCLBase and its `nogui` interface), IDEIntf, the debugger
   interfaces and the IDE's configuration, packager and project
   packages into their `lib/x86_64-freepascalos` (and
   `units/x86_64-freepascalos/nogui`) folders, and links lazbuild
   against libsystem.so with the compiler's internal linker (smart
   linked: `-XX` keeps `-XD` on this target, patch 0006);
3. the same lazbuild builds `lazhello`, a console project requiring
   LazUtils (`files/lazhello.lpi`), for FreePascalOS.

One compiler runs at a time, in a UTF-8 locale: the build machine's
lazbuild starts compilers from several threads, and in the C locale a
child could hang between fork and exec. The package installs:

| Path | What |
|---|---|
| `/usr/local/bin/lazbuild` | lazbuild (stripped, about 9 MB) |
| `/usr/local/share/lazarus` | the package links and registrations lazbuild loads at start, and the sources of the IDE's static base packages: LazUtils, FreeType, CodeTools, BuildIntf, LazEdit, the LCL with its `nogui` interface, IDEIntf, SynEdit, the debugger interfaces and FpDebug, LazControls, the virtual tree view, LCL extensions, the IDE's packages (about 60 MB) |
| `/usr/local/share/lazarus/examples/lazhello` | the sample, built and as sources |
| `/usr/local/etc/lazarus/environmentoptions.xml` | Lazarus's settings for every user (its secondary configuration): the Lazarus folder and `/bin/fpc`, copied into `~/.lazarus` on first use |
| `/usr/local/share/licenses/lazarus` | COPYING.txt, the GPL, the LGPL and the modified LGPL |

The port is in `ports/image.list`, so the system disk carries it.

### Building on the system

```
cp -r /usr/local/share/lazarus/examples/lazhello ~/lazhello
cd ~/lazhello
lazbuild lazhello.lpi
./lazhello Lazarus          # lazhello: LAZARUS on freepascalos
```

lazbuild runs `/bin/fpc -va` to learn the compiler's configuration
(`/etc/fpc.cfg`: the units in `/usr/lib/fpc/3.2.2`, linking against the
libraries in `/lib`), compiles the packages a project requires and the
project with the native compiler, and links with its internal linker on
x86-64 (GNU `as` and `ld` from the binutils port on AArch64). A user
cannot write into `/usr/local/share/lazarus`, so Lazarus puts the
packages' units under the configuration folder instead
(`~/.lazarus/lib/...`, or the folder `--pcp` names); root compiles them
into the packages' folders. Under KVM LazUtils and lazhello take about
two seconds, under QEMU's emulation about thirty.

A project's default build mode (debug information and `-gl`, as new
Lazarus projects have, and as lazhello is built) gives back traces with
source lines: `./lazhello --raise` ends with an exception whose trace
names `RAISEWITHBACKTRACE, line 38 of lazhello.lpr` ("Line information"
in docs/Architecture.md). The copy the package installs is stripped.

### Building the IDE (the next stage)

The IDE will be built the way lazbuild is: by the build machine's
lazbuild, made from the patched sources, with the cross configuration:

```
env PPC_CONFIG_PATH=build/amd64/user/fpc-cross host-lazbuild \
    --lazarusdir=SOURCE --os=freepascalos --cpu=x86_64 --ws=freepascalos \
    --compiler=build/toolchain/ppcx64 --build-ide= ...
```

once the LCL has its FreePascalOS widget set (`lcl/interfaces/
freepascalos`, `lpFreePascalOS`, added to `lclplatformdef.pas`, which
names `nogui` as the system's default until then, and to CodeTools'
widget set combinations). The widget set's units cross-build the same
way: any LCL package or project for `--ws=freepascalos`, with the LCL
sources of the patched tree and the units of Free Pascal's packages
(`build/<arch>/user/fpc-root/usr/lib/fpc/3.2.2/units/<cpu>-freepascalos/*`).

### Tests

- `make fpc-packages-test` (part of `make test`) compiles a program
  per group of Free Pascal's packages against the system's units;
- the port's `[test]` commands (`pkg test lazarus`): lazbuild's
  version, the sample built on the host running, and lazbuild building
  the sample again on the system and its running;
- a coretest line does the last on every test run.
