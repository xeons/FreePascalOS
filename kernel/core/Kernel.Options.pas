{
  FreePascalOS
  Copyright (C) 2026 Brandon Scott

  This program is free software: you can redistribute it and/or modify
  it under the terms of the GNU General Public License as published by
  the Free Software Foundation, either version 3 of the License, or
  (at your option) any later version.

  This program is distributed in the hope that it will be useful,
  but WITHOUT ANY WARRANTY; without even the implied warranty of
  MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE.  See the
  GNU General Public License for more details.

  You should have received a copy of the GNU General Public License
  along with this program.  If not, see <https://www.gnu.org/licenses/>.
}

{
  Kernel command line options.

  The loader passes a line of space separated words (from the file
  \FreePascalOS\options.txt on the boot volume, or FreePascalOS/options.txt
  on the network boot server). Options are either flags
  ("test-exit") or name=value pairs ("root=disk0p2").

  Known options:
    test-exit   Exit the emulator when startup finishes or the kernel
                panics, reporting success or failure (used by make test).
    kshell      Run the kernel debug shell (Kernel.DebugShell) on the
                console before the first program starts.
    init=PATH   The first program (default: the service manager).
    heapchecks[=fill|all|off]
                Heap checking (Memory.HeapChecks): fill patterns, guards,
                double free detection and, unless "fill", a quarantine
                of freed blocks. It is also the default for user programs
                that have no HEAP_CHECKS in their environment.
    fstest, hangdump=SECONDS, live, root=VOLUME: see their units (live:
                Io.LiveMedium).
    rootwait=SECONDS
                How long the first program waits for a system volume that
                is not there yet (30 by default, 0 under test-exit;
                Processes.SystemVolumeWait).
    netlog=HOST[:PORT] | broadcast[:PORT]
                The kernel log as UDP datagrams (Network.LogStreaming).
    netshell=PORT
                The debug shell over TCP, unauthenticated (Kernel.NetworkShell).
    netaddr=A.B.C.D/PREFIX[,GATEWAY], netdhcp=SECONDS
                An address for those without user mode
                (Network.FallbackAddress).
    watchdog=SECONDS, panicreset=SECONDS
                The hardware watchdog and the reset after a panic
                (Io.Watchdog).
    mce=off|no_cmci|no_lmce|bootlog|nobootlog, mce.interval=SECONDS,
    einj=on, pcie_ports=native|compat
                Hardware errors as Linux's options (machine checks: the
                longest corrected error poll, 300 by default; error
                injection through the firmware; who drives PCIe AER and
                DPC): docs/architecture/hardware-errors.md.
    netboot=URL The loader's: boot from this server (Loader.NetworkBoot);
                a network boot puts it first, with the base URL the files
                came from, and its system image is the RAM disk
                (Drivers.RamDisk).
    ramdisksize=MIB
                The decompressed size of a compressed RAM disk image, for a
                gzip image whose trailer cannot say it (over 4 GiB);
                otherwise the image states it (Drivers.RamDiskDecompression).
    aslr=off    Every process gets the fixed address space layout instead
                of a random one (Processes.AddressLayout), for debugging.
    aslr=process
                Libraries too get random places of their own in each
                process, instead of the place their image section was
                given first (shared by every process, so their relocated
                copies serve every load: Processes.ImageLoader).
    serialloop=PORT
                Not the kernel's: tells serialtest (userland/tests) that
                PORT's transmit is wired to its own receive.
    tickless=off
                Idle processors keep their 100 Hz tick (Kernel.Clock).
    idle=halt|mwait|wfi, maxcstate=N
                Idle states: only HLT or WFI, MWAIT even under a
                hypervisor, no deeper than C(N) (Kernel.Arch.IdleStates).
    clock=tsc|kvmclock
                The kernel's clock on x86-64 (Hal.Platform).
    thermal=off The thermal zones are only read, never acted on
                (Power.ThermalZones).
    cpufreq=off|max|min, thermallimit=C, thermalcritical=C,
    fan=on|off, fanon=C
                The Raspberry Pi's ARM clock scaling, thermal limit and
                fan (Power.BoardClocks).
    blockcache=MIB, blockcachemin=MIB, blockcacheshare=PERCENT
                The block cache's largest and smallest size, or its share
                of the free memory (Io.BlockCacheSizing).
    discard=off File systems do not discard what they free
                (FileSystem.Discards); fstrim still works.
    fswrite=NAME[,NAME] | all
                Formats read-only by default (ntfs, hfsplus, apfs) may
                be written, as the setting FileSystems/NAME/AllowWrite
                allows (FileSystem.WritePolicy).
    read-only-volumes
                Every volume is mounted read-only (FileSystem.Volumes).
    commitlimit=PERCENT|off
                What all processes together may commit, as a share of
                the RAM they may use (100 by default, 10 to 10000), or
                no limit (Memory.CommitCharge, Memory.Reserves).

    bootlog=off|N
                The kernel log in /var/log/boot-N.log on the system volume,
                the last N boots kept (Io.BootLogFile); off by default only
                under test-exit.
    gpu=safe, gpu.disable=NAME[,NAME], gpu.only=NAME[,NAME]
                Which native graphics drivers may start: none (the
                firmware's framebuffer only), not these, only these
                (Drivers.GraphicsOptions).

  The loader's boot menu (\FreePascalOS\menu.txt, Loader.BootMenu) adds
  the options of the choice taken to those of options.txt.

  User mode reads the line too (CallGetKernelOptions): the service
  manager takes mode=text, mode=graphical or mode=report (the boot mode,
  graphical by default; report writes the hardware report and powers
  off), login and the session manager autologin=USER, and the keyboard
  settings keymap=LAYOUT (Configuration.KeyboardSettings: the layout
  until one is kept), and firstboot asks the first-boot questions
  (Sys.FirstBoot) as if the system were not set up yet.
}
unit Kernel.Options;

{$mode objfpc}

interface

uses
  Boot.Information;

const
  OptionTestExit = 'test-exit';
  { Self tests' timing checks fail (panic) instead of warning; on with
    test-exit too. Real machines warn: a firmware's management interrupt
    or a busy driver at start can delay a wake-up there. }
  OptionStrictSelfTests = 'selftest.strict';
  OptionKernelShell = 'kshell';
  { Run the file system write tests on the test volumes (they change
    them, and leave journaled ones read-only after a simulated crash). }
  OptionFileSystemWriteTests = 'fstest';

procedure InitializeKernelOptions(const BootInformation: TBootInformation);

function KernelOptionIsSet(Name: PChar): Boolean;

{ Copies the value of a name=value option into Value. Returns False if
  the option is absent. }
function GetKernelOptionValue(Name: PChar; Value: PChar; ValueCapacity: PtrUInt): Boolean;
{ The value of the Occurrence'th (from 0) name=value option called Name,
  for options given more than once (Linux's virtio_mmio.device=). }
function GetKernelOptionValueAt(Name: PChar; Occurrence: LongWord; Value: PChar; ValueCapacity: PtrUInt): Boolean;
{ The value of option Name as a decimal number; False if the option is
  missing or its value is not a number. }
function GetKernelOptionNumber(Name: PChar; out Number: QWord): Boolean;

function KernelCommandLine: PChar;

implementation

uses
  Runtime.Text;

var
  CommandLine: array[0..CommandLineCapacity - 1] of Char;

procedure InitializeKernelOptions(const BootInformation: TBootInformation);
begin
  CopyText(@CommandLine[0], @BootInformation.CommandLine[0], CommandLineCapacity);
end;

function KernelCommandLine: PChar;
begin
  Result := @CommandLine[0];
end;

{ Finds the word that starts with Name, followed by Terminator or by the
  end of the word, the Skip'th such word (from 0). Returns a pointer
  just past the name, or nil. }
function FindOptionAt(Name: PChar; AllowValue: Boolean; Skip: LongWord): PChar;
var
  WordStart: PChar;
  NameLength: PtrUInt;
  Index: PtrUInt;
  Matches: Boolean;
  AfterName: Char;
begin
  NameLength := TextLength(Name);
  WordStart := @CommandLine[0];

  while WordStart^ <> #0 do
  begin
    while WordStart^ = ' ' do
      Inc(WordStart);
    if WordStart^ = #0 then
      Break;

    Matches := True;
    Index := 0;
    while (Index < NameLength) and Matches do
    begin
      if WordStart[Index] <> Name[Index] then
        Matches := False;
      Inc(Index);
    end;

    if Matches then
    begin
      AfterName := WordStart[NameLength];
      if ((AfterName = #0) or (AfterName = ' ')) or (AllowValue and (AfterName = '=')) then
      begin
        if Skip = 0 then
          Exit(@WordStart[NameLength]);
        Dec(Skip);
      end;
    end;

    while (WordStart^ <> ' ') and (WordStart^ <> #0) do
      Inc(WordStart);
  end;

  Result := nil;
end;

function FindOption(Name: PChar; AllowValue: Boolean): PChar;
begin
  Result := FindOptionAt(Name, AllowValue, 0);
end;

function GetKernelOptionNumber(Name: PChar; out Number: QWord): Boolean;
const
  NumberCapacity = 21;
var
  Value: array[0..NumberCapacity - 1] of Char;
  Index: Integer;
begin
  Number := 0;
  Result := False;
  if not GetKernelOptionValue(Name, @Value[0], NumberCapacity) then
    Exit;
  Index := 0;
  while Value[Index] in ['0'..'9'] do
  begin
    Number := Number * 10 + QWord(Ord(Value[Index]) - Ord('0'));
    Inc(Index);
  end;
  Result := (Index > 0) and (Value[Index] = #0);
  if not Result then
    Number := 0;
end;

function KernelOptionIsSet(Name: PChar): Boolean;
begin
  Result := FindOption(Name, False) <> nil;
end;

function GetKernelOptionValue(Name: PChar; Value: PChar; ValueCapacity: PtrUInt): Boolean;
begin
  Result := GetKernelOptionValueAt(Name, 0, Value, ValueCapacity);
end;

function GetKernelOptionValueAt(Name: PChar; Occurrence: LongWord; Value: PChar; ValueCapacity: PtrUInt): Boolean;
var
  AfterName: PChar;
  Length: PtrUInt;
begin
  Result := False;
  if ValueCapacity = 0 then
    Exit;

  AfterName := FindOptionAt(Name, True, Occurrence);
  if (AfterName = nil) or (AfterName^ <> '=') then
    Exit;
  Inc(AfterName);

  Length := 0;
  while (AfterName[Length] <> ' ') and (AfterName[Length] <> #0) and (Length + 1 < ValueCapacity) do
  begin
    Value[Length] := AfterName[Length];
    Inc(Length);
  end;
  Value[Length] := #0;
  Result := True;
end;

end.
