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
  The ACPI watchdog (WDAT), as Linux 7.3.7's drivers/acpi/
  acpi_watchdog.c and drivers/watchdog/wdat_wdt.c: the table's checks
  and actions in Firmware.WdatTable, the registers reached as its
  entries' generic addresses say (memory mapped a page at a time, I/O
  ports), and a watchdog for Io.Watchdog:

  - probe: GET_STATUS read and SET_STATUS run (the boot status, "it
    reset the machine last time"), GET_RUNNING_STATE (a timer the
    firmware left running is armed by default, so it is petted:
    WDOG_HW_RUNNING), SET_REBOOT (where the table makes it
    configurable), the 30 s timeout (WDAT_DEFAULT_TIMEOUT);
  - start: SET_COUNTDOWN with timeout x 1000 / period, then
    SET_RUNNING_STATE; pet: RESET with the timeout as its parameter (as
    Linux passes wdd->timeout); stop: SET_STOPPED_STATE;
  - the timeouts it takes: the least count's (rounded up) to the most
    count's, in seconds.

  Not as Linux: no device node of its own (Linux registers the
  wdat_wdt platform device), and system sleep does not stop and restart
  it when the table says it stops in sleep (Io.Watchdog has no sleep
  hooks); memory inside ACPI NVS is mapped as device memory too. The
  kernel option acpi_no_watchdog leaves it alone, and while the table is
  there the Intel TCO cells are not made (acpi_has_watchdog,
  Io.Watchdog.AcpiHasWatchdog).
}
unit Drivers.WdatWatchdog;

{$mode objfpc}
{$pointermath on}

interface

{ At the I/O system's start (a system class module). }
procedure StartWdatWatchdog;

implementation

uses
  Runtime.Atomic,
  Kernel.Arch.Cpu,
  Kernel.Clock,
  Kernel.Options,
  Memory.KernelHeap,
  Memory.DeviceMapping,
  Hal.PortIo,
  Firmware.Acpi,
  Firmware.WdatTable,
  Io.Watchdog,
  Debug.Output;

const
  PageBytes = 4096;
  MaximumMappings = 8;
  { WDAT_DEFAULT_TIMEOUT. }
  DefaultTimeout = 30;

type
  TMapping = record
    Physical: QWord;
    Virtual: PByte;
  end;

var
  Table: ^TWdatTable;
  Access: TWdatAccess;
  Mappings: array[0..MaximumMappings - 1] of TMapping;
  MappingCount: LongInt;
  Registered: TWatchdogDevice;
  TimeoutSeconds: LongWord;
  Started: Boolean;

function MappedAddress(Physical: QWord): PByte;
var
  Index: LongInt;
  Page: QWord;
begin
  Page := Physical and not QWord(PageBytes - 1);
  for Index := 0 to MappingCount - 1 do
    if Mappings[Index].Physical = Page then
      Exit(Mappings[Index].Virtual + (Physical - Page));
  Result := nil;
  if MappingCount >= MaximumMappings then
    Exit;
  Mappings[MappingCount].Virtual := PByte(MapDeviceMemory(Page, PageBytes));
  if Mappings[MappingCount].Virtual = nil then
    Exit;
  Mappings[MappingCount].Physical := Page;
  Result := Mappings[MappingCount].Virtual + (Physical - Page);
  Inc(MappingCount);
end;

function ReadRegister(Context: Pointer; constref Entry: TWdatEntry; out Value: LongWord): Boolean;
var
  Address: PByte;
begin
  Value := 0;
  if not (Entry.AccessWidth in [1, 2, 3]) then
    Exit(False);
  if Entry.SpaceId = WdatSpaceIo then
  begin
    case Entry.AccessWidth of
      1: Value := ReadPortByte(Word(Entry.Address));
      2: Value := ReadPortWord(Word(Entry.Address));
      3: Value := ReadPortLongWord(Word(Entry.Address));
    end;
    Exit(True);
  end;
  Address := MappedAddress(Entry.Address);
  if Address = nil then
    Exit(False);
  case Entry.AccessWidth of
    1: Value := Address^;
    2: Value := PWord(Address)^;
    3: Value := PLongWord(Address)^;
  end;
  Result := True;
end;

function WriteRegister(Context: Pointer; constref Entry: TWdatEntry; Value: LongWord): Boolean;
var
  Address: PByte;
begin
  if not (Entry.AccessWidth in [1, 2, 3]) then
    Exit(False);
  if Entry.SpaceId = WdatSpaceIo then
  begin
    case Entry.AccessWidth of
      1: WritePortByte(Word(Entry.Address), Byte(Value));
      2: WritePortWord(Word(Entry.Address), Word(Value));
      3: WritePortLongWord(Word(Entry.Address), Value);
    end;
    Exit(True);
  end;
  Address := MappedAddress(Entry.Address);
  if Address = nil then
    Exit(False);
  case Entry.AccessWidth of
    1: Address^ := Byte(Value);
    2: PWord(Address)^ := Word(Value);
    3: PLongWord(Address)^ := Value;
  end;
  FullMemoryBarrier;
  Result := True;
end;

function Run(Action, Parameter: LongWord; Value: PLongWord): TWdatRun;
begin
  Result := RunWdatAction(Table^, Access, Action, Parameter, Value);
end;

function SetTimeout(Seconds: LongWord): Boolean;
begin
  Result := Run(WdatActionSetCountdown, Seconds * 1000 div Table^.TimerPeriodMilliseconds, nil) = WdatRunOk;
  if Result then
    TimeoutSeconds := Seconds;
end;

procedure StartTimer(Context: Pointer; Seconds: LongWord);
begin
  SetTimeout(Seconds);
  Run(WdatActionSetRunningState, 0, nil);
end;

procedure PetTimer(Context: Pointer);
begin
  Run(WdatActionReset, TimeoutSeconds, nil);
end;

procedure StopTimer(Context: Pointer);
begin
  Run(WdatActionSetStoppedState, 0, nil);
end;

function MinimumSeconds: LongWord;
begin
  Result := (Table^.TimerPeriodMilliseconds * Table^.MinimumCount + 999) div 1000;
  if Result = 0 then
    Result := 1;
end;

procedure ResetNow(Context: Pointer);
var
  Deadline: QWord;
begin
  StartTimer(Context, MinimumSeconds);
  Deadline := ClockNanoseconds + QWord(MinimumSeconds + 3) * 1000 * 1000 * 1000;
  while ClockNanoseconds < Deadline do
    CpuRelax;
end;

procedure Say(Text: PChar);
begin
  DebugBeginMessage;
  DebugWriteTag('wdat');
  DebugWriteLine(Text);
  DebugEndMessage;
end;

procedure StartWdatWatchdog;
var
  Header: PAcpiTableHeader;
  Parsed: TWdatParse;
  Status, Running: LongWord;
  Maximum: QWord;
begin
  if Started or KernelOptionIsSet('acpi_no_watchdog') then
    Exit;
  Header := FindAcpiTable('WDAT', 0);
  if Header = nil then
    Exit;
  Started := True;
  Table := AllocateZeroedKernelMemory(SizeOf(TWdatTable));
  if Table = nil then
    Exit;
  Parsed := ParseWdatTable(PByte(Header), Header^.Length, Table^);
  if Parsed <> WdatParsed then
  begin
    DebugBeginMessage;
    DebugWriteTag('wdat');
    DebugWrite('the WDAT table is not used: ');
    DebugWriteLine(WdatParseText(Parsed));
    DebugEndMessage;
    Exit;
  end;
  if WatchdogIsPresent then
  begin
    Say('another watchdog is in use; the WDAT one is left alone');
    Exit;
  end;
  Access.Context := nil;
  Access.Read := @ReadRegister;
  Access.Write := @WriteRegister;
  { wdat_wdt_boot_status. }
  Status := 0;
  if (Run(WdatActionGetStatus, 0, @Status) = WdatRunFailed) then
    Say('Failed to read boot status');
  if Run(WdatActionSetStatus, 0, nil) = WdatRunFailed then
    Say('Failed to clear boot status');
  Running := 0;
  if Run(WdatActionGetRunningState, 0, @Running) = WdatRunFailed then
    Say('Failed to read running state');
  if Run(WdatActionSetReboot, 0, nil) = WdatRunFailed then
  begin
    Say('Failed to enable reboot when watchdog triggers');
    Exit;
  end;
  if not SetTimeout(DefaultTimeout) then
  begin
    Say('the countdown cannot be set');
    Exit;
  end;
  Maximum := QWord(Table^.TimerPeriodMilliseconds) * Table^.MaximumCount div 1000;
  if Maximum > $FFFFFFFF then
    Maximum := $FFFFFFFF;
  Registered.Routines.Start := @StartTimer;
  Registered.Routines.Pet := @PetTimer;
  Registered.Routines.Stop := @StopTimer;
  Registered.Routines.ResetNow := @ResetNow;
  Registered.Context := nil;
  Registered.Name := 'ACPI watchdog (WDAT)';
  Registered.MaximumSeconds := LongWord(Maximum);
  Registered.ArmByDefault := Running <> 0;
  Registered.DefaultSeconds := DefaultTimeout;
  DebugBeginMessage;
  DebugWriteTag('wdat');
  DebugWrite('ACPI watchdog: ');
  DebugWriteDecimal(Table^.Count);
  DebugWrite(' actions, period ');
  DebugWriteDecimal(Table^.TimerPeriodMilliseconds);
  DebugWrite(' ms, ');
  DebugWriteDecimal(MinimumSeconds);
  DebugWrite(' to ');
  DebugWriteDecimal(LongWord(Maximum));
  DebugWrite(' s');
  if Status <> 0 then
    DebugWrite('; it reset the machine last time');
  if Running <> 0 then
    DebugWrite('; the firmware left it running: petted from now on');
  DebugWriteLine('');
  DebugEndMessage;
  RegisterWatchdog(Registered);
end;

end.
