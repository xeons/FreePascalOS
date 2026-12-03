#!/bin/sh
# Builds the Lazarus IDE (lazarus) and startlazarus for FreePascalOS with
# the build machine's lazbuild, the way the samples are built.
#
# Usage: build-ide.sh SOURCE LOG LAZBUILD [LAZBUILD OPTIONS...]
#
# Lazarus builds its IDE with make (lazbuild --build-ide runs the
# Makefile), whose fpcmake rules know no freepascalos, and ide/lazarus.lpi
# has its compile reasons switched off for that. A copy of it is built
# instead, with the compile reasons on and the unit folders of the two
# design time packages the IDE uses (LazControlDsgn, SynEditDsgn), which
# lazbuild compiles for a project only when they are installed in an IDE,
# and the docking package (see below).
set -e
source=$1
log=$2
shift 2

"$@" "$source/components/lazcontrols/design/lazcontroldsgn.lpk" > "$log" 2>&1
"$@" "$source/components/synedit/design/syneditdsgn.lpk" >> "$log" 2>&1

# The revision the Makefile would write: the release's version.
test -f "$source/ide/revision.inc" ||
  printf "// Written by build-ide.sh\nconst RevisionStr = %s;\n" \
    "$(cat "$source/ide/packages/ideconfig/version.inc")" > "$source/ide/revision.inc"

# The packages installed in the IDE beyond its own (as Lazarus's "Build
# IDE" links them in: their units in include/staticpackages.inc, with
# AddStaticPkgs): AnchorDockingDsgn, the docked IDE.
printf "// Written by build-ide.sh\nAnchorDockingDsgn,\n" > "$source/ide/include/staticpackages.inc"

sed -e 's|<CompileReasons Compile="False" Build="False" Run="False"/>|<Other><CustomOptions Value="-dAddStaticPkgs"/></Other>|' \
    -e 's|<RequiredPackages>|<RequiredPackages><Item><PackageName Value="AnchorDockingDsgn"/></Item>|' \
    -e 's|<OtherUnitFiles Value="frames;|<OtherUnitFiles Value="../components/lazcontrols/design/lib/$(TargetCPU)-$(TargetOS)/$(LCLWidgetType);../components/synedit/design/units/$(TargetCPU)-$(TargetOS)/$(LCLWidgetType);frames;|' \
    "$source/ide/lazarus.lpi" > "$source/ide/lazarus-freepascalos.lpi"
# lazbuild writes each project's resources again from its .lpi; the
# released ones are kept, so the tree still matches the patches.
cp "$source/ide/lazarus.res" "$source/ide/lazarus.res.released"
cp "$source/ide/startlazarus.res" "$source/ide/startlazarus.res.released"
status=0
"$@" "$source/ide/lazarus-freepascalos.lpi" >> "$log" 2>&1 &&
"$@" "$source/ide/startlazarus.lpi" >> "$log" 2>&1 || status=$?
mv "$source/ide/lazarus.res.released" "$source/ide/lazarus.res"
mv "$source/ide/startlazarus.res.released" "$source/ide/startlazarus.res"
exit $status
