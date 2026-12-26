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
  The SP5100/SB800 TCO watchdog of AMD's fusion controller hubs, as
  Linux 7.3.7's drivers/watchdog/sp5100_tco.c drives it (on the
  sub-function Drivers.Piix4Smbus makes on the FCH's SMBus function; the
  PM registers' turn, request_muxed_region's, shared with it through
  Drivers.AmdFchPm):

  - the layout by the SMBus function: 1002:4385 below revision 40h the
    SP5100's; 1022:790B (or Hygon's) from revision 51h on (every Zen
    FCH) the embedded FCH's through MMIO (efch_mmio); 780B from 41h and
    790B from 49h the embedded FCH's through the PM index ports
    (efch); the rest the SB800's;
  - efch_mmio: the PM registers at FED80300h; DECODEEN (00h) bit 7
    (WDT_TMREN, which also starts the timer's clock) set if clear, the
    watchdog at FEB00000h or, when ISACONTROL (04h) bit 1 says the
    ACPI MMIO is on, FED80B00h; DECODEEN3 (03h): bits 2-3
    (WATCHDOG_DISABLE) cleared, the 1 s resolution (bits 0-1) set;
  - efch, sb800 and sp5100: the same through the PM index and data
    ports CD6h and CD7h (sb800: base at 48h, the ACPI MMIO's at 24h,
    config 4Ch; sp5100: base at 6Ch, PCI config 41h's decode enable,
    9Ch's SB resource MMIO);
  - the watchdog's two registers: control (bit 0 run, bit 1 fired, bit
    2 the action (0: reset, the module's default), bit 3 disabled by
    the hardware, bit 7 trigger) and the count in seconds (16 bits);
    the fired bit read (and cleared by the write back) as Linux's
    WDIOF_CARDRESET, the count set to the 60 s heartbeat, the timer
    stopped. Start: run, then trigger; pet: trigger; stop: run
    cleared.

  Linux reserves the regions (request_mem_region_muxed); nothing else
  here uses them. Not armed unless the watchdog option asks.
}
unit Drivers.Sp5100Tco;

{$mode objfpc}

interface

type
  TSp5100Layout = (Sp5100LayoutSp5100, Sp5100LayoutSb800, Sp5100LayoutEfch, Sp5100LayoutEfchMmio);

{ tco_reg_layout. }
function Sp5100LayoutOf(VendorId, DeviceId: Word; Revision: Byte): TSp5100Layout;

procedure RegisterSp5100TcoDriver;

implementation

uses
  Drivers.AmdFchPm,
  Abi.SystemCalls,
  Runtime.Atomic,
  Kernel.Arch.Cpu,
  Kernel.Clock,
  Memory.DeviceMapping,
  Hal.PortIo,
  Io.Pci,
  Io.PciBus,
  Io.Watchdog,
  Io.DeviceMatching,
  Io.DeviceNodes,
  Io.DeviceManager,
  Io.SubFunctionMatching,
  Io.SubFunctions,
  Debug.Output;

const
  WdtMapBytes = 8;
  WdtControl = 0;
  WdtCount = 4;
  StartStopBit = $01;
  FiredBit = $02;
  ActionResetBit = $04;
  DisabledBit = $08;
  TriggerBit = $80;

  PmIndexPort = $CD6;
  PmDataPort = $CD7;

  Sp5100SbResourceMmioBase = $9C;
  Sp5100PmWatchdogControl = $69;
  Sp5100PmWatchdogBase = $6C;
  Sp5100PciWatchdogMisc = $41;
  Sp5100PciWatchdogDecodeEnable = $08;
  Sp5100PmWatchdogDisable = $01;
  Sp5100PmWatchdogSecondResolution = $06;

  Sb800PmAcpiMmioEnable = $24;
  Sb800PmWatchdogControl = $48;
  Sb800PmWatchdogBase = $48;
  Sb800PmWatchdogConfig = $4C;
  Sb800PciWatchdogDecodeEnable = $01;
  Sb800PmWatchdogDisable = $02;
  Sb800PmWatchdogSecondResolution = $03;
  Sb800AcpiMmioDecodeEnable = $01;
  Sb800AcpiMmioMask = $03;
  Sb800PmWdtMmioOffset = $B00;

  EfchPmDecodeEnable = $00;
  EfchPmDecodeEnableWdtTimer = $80;
  EfchPmDecodeEnable3 = $03;
  EfchPmDecodeEnableSecondResolution = $03;
  EfchPmWatchdogDisable = $0C;
  EfchPmWdtAddress = $FEB00000;
  EfchPmIsaControl = $04;
  EfchPmIsaControlMmioEnable = $02;
  EfchPmAcpiMmioAddress = $FED80000;
  EfchPmAcpiMmioPmOffset = $300;
  EfchPmAcpiMmioWdtOffset = $B00;
  AmdZenSmbusRevision = $51;

  { WATCHDOG_HEARTBEAT; max_timeout. }
  DefaultHeartbeat = 60;
  MaximumTimeout = $FFFF;
  PageBytes = 4096;

var
  Layout: TSp5100Layout;
  WdtPage: PByte;
  Wdt: PByte;
  WdtAddress: LongWord;
  Fired: Boolean;
  Registered: TWatchdogDevice;

function Sp5100LayoutOf(VendorId, DeviceId: Word; Revision: Byte): TSp5100Layout;
begin
  if (VendorId = $1002) and (DeviceId = $4385) and (Revision < $40) then
    Result := Sp5100LayoutSp5100
  else if ((VendorId = $1022) or (VendorId = $1D94)) and (DeviceId = $790B) and (Revision >= AmdZenSmbusRevision) then
    Result := Sp5100LayoutEfchMmio
  else if ((VendorId = $1022) or (VendorId = $1D94)) and
     (((DeviceId = $780B) and (Revision >= $41)) or ((DeviceId = $790B) and (Revision >= $49))) then
    Result := Sp5100LayoutEfch
  else
    Result := Sp5100LayoutSb800;
end;

function ReadControl: LongWord;
begin
  Result := PLongWord(Wdt + WdtControl)^;
end;

procedure WriteControl(Value: LongWord);
begin
  PLongWord(Wdt + WdtControl)^ := Value;
  FullMemoryBarrier;
end;

procedure SetTimeout(Seconds: LongWord);
begin
  PLongWord(Wdt + WdtCount)^ := Seconds;
  FullMemoryBarrier;
end;

procedure StartTimer(Context: Pointer; Seconds: LongWord);
var
  Value: LongWord;
begin
  if Seconds = 0 then
    Seconds := 1;
  SetTimeout(Seconds);
  Value := ReadControl or StartStopBit;
  WriteControl(Value);
  WriteControl(Value or TriggerBit);
end;

procedure PetTimer(Context: Pointer);
begin
  WriteControl(ReadControl or TriggerBit);
end;

procedure StopTimer(Context: Pointer);
begin
  WriteControl(ReadControl and not LongWord(StartStopBit));
end;

procedure ResetNow(Context: Pointer);
const
  WaitNanoseconds = QWord(4) * 1000 * 1000 * 1000;
var
  Deadline: QWord;
begin
  StartTimer(Context, 1);
  Deadline := ClockNanoseconds + WaitNanoseconds;
  while ClockNanoseconds < Deadline do
    CpuRelax;
end;

function ReadPm8(Index: Byte): Byte;
begin
  WritePortByte(PmIndexPort, Index);
  Result := ReadPortByte(PmDataPort);
end;

procedure UpdatePm8(Index, Keep, SetBits: Byte);
var
  Value: Byte;
begin
  WritePortByte(PmIndexPort, Index);
  Value := ReadPortByte(PmDataPort);
  Value := (Value and Keep) or SetBits;
  WritePortByte(PmDataPort, Value);
end;

function ReadPm32(Index: Byte): LongWord;
var
  Offset: LongInt;
begin
  Result := 0;
  for Offset := 3 downto 0 do
    Result := (Result shl 8) + ReadPm8(Index + Byte(Offset));
end;

{ sp5100_tco_prepare_base: the first address, else the other. }
function MapBase(Address, Alternative: LongWord): Boolean;
var
  Chosen: LongWord;
begin
  Result := False;
  Chosen := Address;
  if Chosen = 0 then
    Chosen := Alternative;
  if Chosen = 0 then
    Exit;
  WdtPage := PByte(MapDeviceMemory(QWord(Chosen) and not QWord(PageBytes - 1), PageBytes));
  if WdtPage = nil then
    Exit;
  Wdt := WdtPage + (Chosen and (PageBytes - 1));
  WdtAddress := Chosen;
  Result := True;
end;

{ sp5100_tco_timer_init; False if the hardware disabled it. }
function InitializeTimer: Boolean;
var
  Value: LongWord;
begin
  Value := ReadControl;
  if (Value and DisabledBit) <> 0 then
    Exit(False);
  Fired := (Value and FiredBit) <> 0;
  { action=0: reset. }
  Value := Value and not LongWord(ActionResetBit);
  WriteControl(Value);
  SetTimeout(DefaultHeartbeat);
  StopTimer(nil);
  Result := True;
end;

function EfchMmioUpdate(Pm: PByte; Index, Keep, SetBits: Byte): Byte;
var
  Value: Byte;
begin
  Value := (Pm[Index] and Keep) or SetBits;
  Pm[Index] := Value;
  FullMemoryBarrier;
  Result := Pm[Index];
end;

{ sp5100_tco_setupdevice_mmio. }
function SetUpMmio(Node: PDeviceNode): Boolean;
var
  PmPage: PByte;
  Pm: PByte;
  Alternative: LongWord;
begin
  Result := False;
  PmPage := PByte(MapDeviceMemory(EfchPmAcpiMmioAddress, PageBytes));
  if PmPage = nil then
    Exit;
  Pm := PmPage + EfchPmAcpiMmioPmOffset;
  if (Pm[EfchPmDecodeEnable] and EfchPmDecodeEnableWdtTimer) = 0 then
    EfchMmioUpdate(Pm, EfchPmDecodeEnable, $FF, EfchPmDecodeEnableWdtTimer);
  if (Pm[EfchPmDecodeEnable] and EfchPmDecodeEnableWdtTimer) = 0 then
  begin
    SetNodeReason(Node, 'Failed to enable the timer');
    UnmapDeviceMemory(PmPage, PageBytes);
    Exit;
  end;
  Alternative := 0;
  if (Pm[EfchPmIsaControl] and EfchPmIsaControlMmioEnable) <> 0 then
    Alternative := EfchPmAcpiMmioAddress + EfchPmAcpiMmioWdtOffset;
  if MapBase(EfchPmWdtAddress, Alternative) then
  begin
    EfchMmioUpdate(Pm, EfchPmDecodeEnable3, not Byte(EfchPmWatchdogDisable), EfchPmDecodeEnableSecondResolution);
    Result := InitializeTimer;
    if not Result then
      SetNodeReason(Node, 'Watchdog hardware is disabled');
  end;
  UnmapDeviceMemory(PmPage, PageBytes);
end;

{ sp5100_tco_setupdevice through the PM index ports. }
function SetUpPorts(Node: PDeviceNode; Pci: PPciDevice): Boolean;
var
  Address, Alternative, Value: LongWord;
begin
  Result := False;
  Address := 0;
  Alternative := 0;
  case Layout of
    Sp5100LayoutSp5100:
      begin
        Address := ReadPm32(Sp5100PmWatchdogBase) and $FFFFFFF8;
        Value := PciRead32(Pci, Sp5100SbResourceMmioBase);
        if (Value and Sb800AcpiMmioMask) = Sb800AcpiMmioDecodeEnable then
          Alternative := (Value and not LongWord($FFF)) + Sb800PmWdtMmioOffset;
      end;
    Sp5100LayoutSb800:
      begin
        Address := ReadPm32(Sb800PmWatchdogBase) and $FFFFFFF8;
        Value := ReadPm32(Sb800PmAcpiMmioEnable);
        if (Value and Sb800AcpiMmioMask) = Sb800AcpiMmioDecodeEnable then
          Alternative := (Value and not LongWord($FFF)) + Sb800PmWdtMmioOffset;
      end;
    Sp5100LayoutEfch:
      begin
        if (ReadPm8(EfchPmDecodeEnable) and EfchPmDecodeEnableWdtTimer) <> 0 then
          Address := EfchPmWdtAddress;
        if (ReadPm8(EfchPmIsaControl) and EfchPmIsaControlMmioEnable) <> 0 then
          Alternative := EfchPmAcpiMmioAddress + EfchPmAcpiMmioWdtOffset;
      end;
  end;
  if not MapBase(Address, Alternative) then
  begin
    SetNodeReason(Node, 'no watchdog MMIO address');
    Exit;
  end;
  { tco_timer_enable. }
  case Layout of
    Sp5100LayoutSb800:
      begin
        UpdatePm8(Sb800PmWatchdogConfig, $FF, Sb800PmWatchdogSecondResolution);
        UpdatePm8(Sb800PmWatchdogControl, not Byte(Sb800PmWatchdogDisable), Sb800PciWatchdogDecodeEnable);
      end;
    Sp5100LayoutSp5100:
      begin
        PciWrite32(Pci, Sp5100PciWatchdogMisc, PciRead32(Pci, Sp5100PciWatchdogMisc) or Sp5100PciWatchdogDecodeEnable);
        UpdatePm8(Sp5100PmWatchdogControl, not Byte(Sp5100PmWatchdogDisable), Sp5100PmWatchdogSecondResolution);
      end;
    Sp5100LayoutEfch:
      UpdatePm8(EfchPmDecodeEnable3, not Byte(EfchPmWatchdogDisable), EfchPmDecodeEnableSecondResolution);
  end;
  Result := InitializeTimer;
  if not Result then
    SetNodeReason(Node, 'Watchdog hardware is disabled');
end;

procedure Unmap;
begin
  if WdtPage <> nil then
    UnmapDeviceMemory(WdtPage, PageBytes);
  WdtPage := nil;
  Wdt := nil;
end;

function StartTcoNode(Node: PDeviceNode): TDeviceStartStatus;
var
  Pci: PPciDevice;
  Done: Boolean;
begin
  if WatchdogIsPresent then
  begin
    SetNodeReason(Node, 'another watchdog is in use');
    Exit(DeviceStartDeclined);
  end;
  Pci := PciOfNode(SubFunctionParent(Node));
  if Pci = nil then
    Exit(DeviceStartFailed);
  Layout := Sp5100LayoutOf(Pci^.VendorId, Pci^.DeviceId, Pci^.Revision);
  AcquireFchPm;
  if Layout = Sp5100LayoutEfchMmio then
    Done := SetUpMmio(Node)
  else
    Done := SetUpPorts(Node, Pci);
  ReleaseFchPm;
  if not Done then
  begin
    Unmap;
    Exit(DeviceStartDeclined);
  end;
  Registered.Routines.Start := @StartTimer;
  Registered.Routines.Pet := @PetTimer;
  Registered.Routines.Stop := @StopTimer;
  Registered.Routines.ResetNow := @ResetNow;
  Registered.Context := nil;
  if Layout = Sp5100LayoutSp5100 then
    Registered.Name := 'SP5100 TCO timer'
  else
    Registered.Name := 'SB800 TCO timer';
  Registered.MaximumSeconds := MaximumTimeout;
  Registered.ArmByDefault := False;
  Registered.DefaultSeconds := DefaultHeartbeat;
  DebugBeginMessage;
  DebugWriteTag('watchdog');
  DebugWrite('Using 0x');
  DebugWriteHex(WdtAddress, 8);
  DebugWrite(' for watchdog MMIO address (');
  DebugWrite(Registered.Name);
  DebugWrite(')');
  if Fired then
    DebugWrite('; it reset the machine last time');
  DebugWriteLine('');
  DebugEndMessage;
  RegisterWatchdog(Registered);
  Result := DeviceStartOk;
end;

function StopTcoNode(Node: PDeviceNode; Reason: TDeviceStopReason): Boolean;
begin
  Result := True;
  UnregisterWatchdog(Registered);
end;

procedure RemoveTcoNode(Node: PDeviceNode);
begin
  Unmap;
end;

var
  TcoMatches: array[0..1] of TDeviceMatch;
  TcoDescription: TDriverDescription;

procedure RegisterSp5100TcoDriver;
begin
  PrepareFchPm;
  TcoMatches[0] := SubFunctionNameMatch(DeviceBusSubFunction, 'i2c-piix4.sp5100-tco', 0, nil);
  TcoMatches[1] := EndOfMatches;
  RegisterBusDriver(TcoDescription, DeviceBusSubFunction, 'sp5100-tco', @TcoMatches[0], DeviceServiceIoSystem,
    @StartTcoNode);
  TcoDescription.StopDevice := @StopTcoNode;
  TcoDescription.RemoveDevice := @RemoveTcoNode;
end;

end.
