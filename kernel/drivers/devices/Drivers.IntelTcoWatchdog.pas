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
  Intel's TCO watchdog, as Linux 7.3.7's drivers/watchdog/iTCO_wdt.c
  drives it: a function sub-node its parent's driver makes, with the
  parent's facts as the node's properties (Linux's platform data and
  resources):

    itco.version   the TCO version (2: ICH9 to the 9 Series LPC
                   bridges, Drivers.LpcIch; 6: Cannon Lake and later
                   PCHs, Drivers.I801Smbus)
    itco.tco-base  the 32 TCO I/O ports (TCOBASE)
    itco.gcs       versions 2 to 5: the physical address of the
                   register with NO_REBOOT (GCS in the RCBA, or the
                   PMC's configuration register)
    itco.name      the chipset ("ICH9", "Intel PCH")

  The timer counts down in 0.6 s ticks from TCOv2_TMR (4 to 3FFh); on
  its first run out it raises an SMI and starts again, on the second it
  resets the machine unless NO_REBOOT is set (GCS bit 5 on version 2,
  bit 4 on 3 and 5, bit 1 on 4; TCO1_CNT bit 0 on 6). TCO1_CNT bit 11
  (TCO_TMR_HLT) halts it, TCO_RLD written reloads it. Probe as Linux:
  NO_REBOOT cleared once to see that it can be (else the hardware or
  the firmware keeps the watchdog from resetting: left alone), the time
  out status bits cleared, NO_REBOOT set again unless the firmware left
  the timer running (Linux's WDOG_HW_RUNNING: the core pets it; here it
  is armed by default for 30 s, so it is petted), the 30 s heartbeat
  set. Parents: Drivers.LpcIch (2), Drivers.I801Smbus (4 with the
  P2SB's SMBCTRL, 6), Drivers.IntelPmcBxt (5, NO_REBOOT through the
  PMC's GCR: itco.no-reboot-pmc, compared under its mask as
  intel_pmc_gcr_update does). Versions 1 and 3 come from LPC bridges
  whose entries are not in Drivers.LpcIch.
}
unit Drivers.IntelTcoWatchdog;

{$mode objfpc}

interface

procedure RegisterIntelTcoWatchdogDriver;

implementation

uses
  Abi.SystemCalls,
  Runtime.Atomic,
  Kernel.Arch.Cpu,
  Kernel.Clock,
  Memory.DeviceMapping,
  Hal.PortIo,
  Io.Watchdog,
  Io.DeviceMatching,
  Io.DeviceNodes,
  Io.DeviceManager,
  Io.SubFunctionMatching,
  Debug.Output;

const
  TcoReload = $00;
  Tco1Status = $04;
  Tco2Status = $06;
  Tco1Control = $08;
  TcoV2Timer = $12;
  NmiNow = $0100;
  TimerHalt = $0800;
  TimeoutStatus = $0008;
  SecondTimeoutStatus = $0002;
  BootStatus = $0004;
  { WATCHDOG_TIMEOUT. }
  DefaultHeartbeat = 30;
  MinimumTicks = 4;
  MaximumTicks = $3FF;
  PageBytes = 4096;

var
  Version: LongWord;
  TcoBase: Word;
  GcsPage: PByte;
  Gcs: PLongWord;
  ChipName: array[0..31] of Char;
  Registered: TWatchdogDevice;
  WasRunning: Boolean;
  { no_reboot_use_pmc: NO_REBOOT is PMC_CFG_NO_REBOOT_EN in the PMC's
    GCR (itco.gcs the GCR's PMC_CFG). }
  UsePmc: Boolean;

function SecondsToTicks(Seconds: LongWord): LongWord;
begin
  if Version = 3 then
    Result := Seconds
  else
    Result := (Seconds * 10) div 6;
end;

function NoRebootBit: LongWord;
begin
  case Version of
    3, 5: Result := $10;
    2: Result := $20;
  else
    Result := $02;
  end;
end;

{ update_no_reboot_bit_cnt (6 and later) and _mem (2 to 5); False when
  the bit did not take. }
function UpdateNoReboot(SetIt: Boolean): Boolean;
var
  Value, Again: LongWord;
  Word16, Word16Again: Word;
begin
  if Version >= 6 then
  begin
    Word16 := ReadPortWord(TcoBase + Tco1Control) and not NmiNow;
    if SetIt then
      Word16 := Word16 or 1
    else
      Word16 := Word16 and not Word(1);
    WritePortWord(TcoBase + Tco1Control, Word16);
    Word16Again := ReadPortWord(TcoBase + Tco1Control) and not NmiNow;
    Exit(Word16 = Word16Again);
  end;
  if Gcs = nil then
    Exit(False);
  Value := Gcs^;
  if SetIt then
    Value := Value or NoRebootBit
  else
    Value := Value and not NoRebootBit;
  Gcs^ := Value;
  FullMemoryBarrier;
  Again := Gcs^;
  { intel_pmc_gcr_update compares only the bit; update_no_reboot_bit_mem
    the whole register. }
  if UsePmc then
    Result := (Value and NoRebootBit) = (Again and NoRebootBit)
  else
    Result := Value = Again;
end;

{ iTCO_wdt_set_timeout. }
function SetTimeout(Seconds: LongWord): Boolean;
var
  Ticks: LongWord;
  Value: Word;
begin
  Ticks := SecondsToTicks(Seconds);
  if (Ticks < MinimumTicks) or (Ticks > MaximumTicks) then
    Exit(False);
  Value := ReadPortWord(TcoBase + TcoV2Timer) and $FC00;
  Value := Value or Word(Ticks);
  WritePortWord(TcoBase + TcoV2Timer, Value);
  Result := (ReadPortWord(TcoBase + TcoV2Timer) and $3FF) = Ticks;
end;

procedure StartTimer(Context: Pointer; Seconds: LongWord);
var
  Value: Word;
begin
  if not SetTimeout(Seconds) then
    SetTimeout(DefaultHeartbeat);
  if not UpdateNoReboot(False) then
    Exit;
  { iTCO_wdt_start: reload, then the halt bit cleared. }
  WritePortWord(TcoBase + TcoReload, 1);
  Value := ReadPortWord(TcoBase + Tco1Control);
  Value := Value and $F7FF;
  WritePortWord(TcoBase + Tco1Control, Value);
end;

procedure PetTimer(Context: Pointer);
begin
  WritePortWord(TcoBase + TcoReload, 1);
end;

procedure StopTimer(Context: Pointer);
var
  Value: Word;
begin
  Value := ReadPortWord(TcoBase + Tco1Control);
  Value := Value or TimerHalt;
  WritePortWord(TcoBase + Tco1Control, Value);
  UpdateNoReboot(True);
end;

procedure ResetNow(Context: Pointer);
const
  WaitNanoseconds = QWord(8) * 1000 * 1000 * 1000;
var
  Deadline: QWord;
begin
  { The shortest time out (5 ticks, 3 s), run out twice. }
  StartTimer(Context, 3);
  Deadline := ClockNanoseconds + WaitNanoseconds;
  while ClockNanoseconds < Deadline do
    CpuRelax;
end;

function ReadNumber(Node: PDeviceNode; Name: PChar; out Value: Int64): Boolean;
begin
  Value := 0;
  Result := ReadNodeIntegerProperty(Node, Name, Value);
end;

procedure SayFound;
begin
  DebugBeginMessage;
  DebugWriteTag('watchdog');
  DebugWrite('Found a ');
  DebugWrite(@ChipName[0]);
  DebugWrite(' TCO device (Version=');
  DebugWriteDecimal(Version);
  DebugWrite(', TCOBASE=0x');
  DebugWriteHex(TcoBase, 4);
  DebugWrite(')');
  if WasRunning then
    DebugWrite('; the firmware left it running: petted from now on');
  DebugWriteLine('');
  DebugEndMessage;
end;

function StartTcoNode(Node: PDeviceNode): TDeviceStartStatus;
var
  Number, GcsAddress: Int64;
begin
  if WatchdogIsPresent then
  begin
    SetNodeReason(Node, 'another watchdog is in use');
    Exit(DeviceStartDeclined);
  end;
  if not ReadNumber(Node, 'itco.version', Number) or (Number < 2) or (Number > 6) or
     not ReadNumber(Node, 'itco.tco-base', GcsAddress) or (GcsAddress <= 0) or (GcsAddress > $FFE0) then
  begin
    SetNodeReason(Node, 'its parent gave no TCO version this driver takes (2 to 6) or no TCO ports');
    Exit(DeviceStartDeclined);
  end;
  Version := LongWord(Number);
  TcoBase := Word(GcsAddress);
  UsePmc := ReadNumber(Node, 'itco.no-reboot-pmc', Number) and (Number <> 0);
  ChipName[0] := #0;
  if not ReadNodeTextProperty(Node, 'itco.name', @ChipName[0], SizeOf(ChipName)) then
    ChipName := 'Intel';
  Gcs := nil;
  GcsPage := nil;
  if Version < 6 then
  begin
    if not ReadNumber(Node, 'itco.gcs', GcsAddress) or (GcsAddress <= 0) then
    begin
      SetNodeReason(Node, 'no NO_REBOOT register (GCS) from its parent');
      Exit(DeviceStartFailed);
    end;
    GcsPage := PByte(MapDeviceMemory(QWord(GcsAddress) and not QWord(PageBytes - 1), PageBytes));
    if GcsPage = nil then
      Exit(DeviceStartFailed);
    Gcs := PLongWord(GcsPage + (QWord(GcsAddress) and (PageBytes - 1)));
  end;
  if not UpdateNoReboot(False) then
  begin
    { "unable to reset NO_REBOOT flag, device disabled by hardware/BIOS" }
    SetNodeReason(Node, 'its NO_REBOOT flag cannot be cleared: the hardware or the firmware keeps it from resetting');
    if GcsPage <> nil then
      UnmapDeviceMemory(GcsPage, PageBytes);
    GcsPage := nil;
    Gcs := nil;
    Exit(DeviceStartDeclined);
  end;
  WritePortWord(TcoBase + Tco1Status, TimeoutStatus);
  WritePortWord(TcoBase + Tco2Status, SecondTimeoutStatus);
  if Version = 2 then
    WritePortWord(TcoBase + Tco2Status, BootStatus);
  { iTCO_wdt_set_running. }
  WasRunning := (ReadPortWord(TcoBase + Tco1Control) and TimerHalt) = 0;
  if not WasRunning then
    UpdateNoReboot(True);
  SetTimeout(DefaultHeartbeat);

  Registered.Routines.Start := @StartTimer;
  Registered.Routines.Pet := @PetTimer;
  Registered.Routines.Stop := @StopTimer;
  Registered.Routines.ResetNow := @ResetNow;
  Registered.Context := nil;
  Registered.Name := 'Intel TCO watchdog';
  Registered.MaximumSeconds := (MaximumTicks * 6) div 10;
  Registered.ArmByDefault := WasRunning;
  Registered.DefaultSeconds := DefaultHeartbeat;
  SayFound;
  RegisterWatchdog(Registered);
  Result := DeviceStartOk;
end;

{ watchdog_stop_on_unregister. }
function StopTcoNode(Node: PDeviceNode; Reason: TDeviceStopReason): Boolean;
begin
  Result := True;
  UnregisterWatchdog(Registered);
end;

procedure RemoveTcoNode(Node: PDeviceNode);
begin
  if GcsPage <> nil then
    UnmapDeviceMemory(GcsPage, PageBytes);
  GcsPage := nil;
  Gcs := nil;
end;

var
  TcoMatches: array[0..3] of TDeviceMatch;
  TcoDescription: TDriverDescription;

procedure RegisterIntelTcoWatchdogDriver;
begin
  TcoMatches[0] := SubFunctionNameMatch(DeviceBusSubFunction, 'lpc-ich.itco-wdt', 0, nil);
  TcoMatches[1] := SubFunctionNameMatch(DeviceBusSubFunction, 'i801-smbus.itco-wdt', 0, nil);
  TcoMatches[2] := SubFunctionNameMatch(DeviceBusSubFunction, 'intel-pmc-bxt.itco-wdt', 0, nil);
  TcoMatches[3] := EndOfMatches;
  RegisterBusDriver(TcoDescription, DeviceBusSubFunction, 'itco-wdt', @TcoMatches[0], DeviceServiceIoSystem,
    @StartTcoNode);
  TcoDescription.StopDevice := @StopTcoNode;
  TcoDescription.RemoveDevice := @RemoveTcoNode;
end;

end.
