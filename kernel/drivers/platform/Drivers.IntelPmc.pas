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
  The Intel PMC core driver on the machine (Linux 7.3.7's
  drivers/platform/x86/intel/pmc: core.c's probe, suspend and resume,
  pltdrv.c, ssram_telemetry.c's base discovery, the generations' init,
  suspend and resume routines), the logic being Drivers.IntelPmcCore's
  and the tables Drivers.IntelPmcSpt to Drivers.IntelPmcNvl's.

  Found (StartIntelPmc, by the platform thread): an Intel processor of
  intel_pmc_core_ids and an ACPI device INT33A1 (the Intel power engine;
  its _CID PNP0D80 is the LPS0 device acpi-lps0 drives, so this driver
  does not bind it, it only reads its _DSM and _DSD), or with no such
  device on pltdrv.c's models outside a hypervisor. The primary PMC's
  PWRMBASE from the SSRAM device on Meteor Lake and later (and the IOE
  and PCH PMCs' there too), else the LPIT's SLP_S0 residency counter
  less the map's slp_s0 offset, else 0xFE000000. Then the generation's
  D3 fixups, the low power modes, Tiger Lake's and Alder Lake's
  substate requirements (the S0ix _DSM), the read lock bit, the HP
  Elite x2 1013 G3's crystal quirk, and the views:
    [pmc] Intel PMC core (INTEL_ALDERLAKE, PWRMBASE 0xFE000000, 2
    substates S0i2.0 S0i3.0): /dev/pmc_core

  Suspend to idle (Power.PlatformProviders' low-power idle device):
  going in, Cannon Lake's suspend (C1 auto demotion off on each
  processor, the GbE's LTR ignored), every LTR ignored but the ME's,
  the package C-state and SLP_S0 counters saved; coming out, all
  restored and the check made:
    [pmc] S0ix reached: SLP_S0 residency 1830512 us
  or "S0ix NOT reached" with, under pmc.warn_on_s0ix_failures=1, what
  the reference prints (the deepest package C-state, or SLP_S0_DBG and
  LPM_STATUS). pmc.ltr_ignore_all_suspend=0 keeps the LTRs.

  Left out: the PMT telemetry views (substate requirements on Meteor
  Lake and later, die_c6_us_show, pkgc_ltr_blocker_show,
  pkgc_blocker_residency_show): no Intel PMT/VSEC driver here.
}
unit Drivers.IntelPmc;

{$mode objfpc}
{$pointermath on}

interface

procedure StartIntelPmc;
procedure StopIntelPmc;
function IntelPmcIsPresent: Boolean;
{ Io.BuiltinDrivers (or the module's entry): the PMC as a low-power
  idle device (Power.PlatformProviders). }
procedure RegisterIntelPmcIdle;

implementation

uses
  Abi.SystemCalls,
  Runtime.Memory,
  Runtime.Text,
  Kernel.Arch.Cpu,
  Kernel.Arch.ModelSpecificAccess,
  Kernel.Clock,
  Kernel.Scheduler,
  Kernel.Mutex,
  Kernel.Options,
  Power.EveryProcessor,
  Kernel.Processors,
  Memory.DeviceMapping,
  Io.Pci,
  Io.PciBus,
  Io.DeviceNodes,
  Io.PlatformDevices,
  Io.PlatformProperties,
  Io.ViewText,
  Io.DiagnosticFiles,
  Firmware.Acpi,
  Firmware.ReportTables,
  Firmware.SmbiosStrings,
  Firmware.AmlValues,
  Firmware.AmlNamespace,
  Firmware.AmlInterpreter,
  Io.AcpiNamespace,
  Power.PlatformProviders,
  Drivers.IntelPmcTypes,
  Drivers.IntelPmcCore,
  Drivers.IntelPmcCnp,
  Drivers.IntelPmcModels,
  Debug.Output;

const
  IntelVendorId = $8086;
  MsrTimeStampCounter = $10;
  CpuidHypervisorBit = LongWord(1) shl 31;
  MaximumSavedProcessors = 256;
  PciCapabilityPowerManagement = $01;
  PciPowerControlStatus = 4;
  PciPowerStateMask = 3;
  PciPowerStateD3Hot = 3;
  ViewBytes = 16 * 1024;
  LogBytes = 8 * 1024;

  { pltdrv.c's intel_pmc_core_platform_ids (family 6). }
  PlatformModels: array[0..7] of Byte = ($4E, $5E, $8E, $9E, $66, $7E, $A5, $A6);

  { The SSRAM PCI devices (ssram_telemetry.c): the main PMC's device
    found by PCI with the IOE's and PCH's behind it, or by ACPI on Nova
    Lake (each its own, by index). }
  SsramPciDevices: array[0..6] of Word = ($7E7F, $AE7F, $777F, $A87F, $E37F, $E47F, $4D7F);
  SsramAcpiDevices: array[0..2] of record Id: Word; Index: Byte; end = (
    (Id: $D37E; Index: 0), (Id: $D47E; Index: 0), (Id: $6E27; Index: 2));

  ViewNames: array[0..17] of PChar = (
    'slp_s0_residency_usec', 'pch_ip_power_gating_status', 'ltr_ignore', 'ltr_restore', 'ltr_show',
    's0ix_blocker', 'package_cstate_show', 'pll_status', 'mphy_core_lanes_power_gating_status',
    'slp_s0_debug_status', 'slp_s0_dbg_latch', 'substate_residencies', 'substate_status_registers',
    'substate_live_status_registers', 'lpm_latch_mode', 'substate_requirements', 'pson_residency_usec',
    'etr3');

type
  TMapping = record
    Base: PByte;
    Bytes: QWord;
  end;

var
  Present: Boolean = False;
  Device: TPmcDevice;
  Mappings: array[0..MaximumPmcCount - 1] of TMapping;
  ModelName: array[0..31] of Char;
  Lock: TMutex;
  LockReady: Boolean = False;
  PowerEngine: PPlatformDevice;
  PsonEnabled: Boolean;
  Views: PDiagnosticFile;
  ViewIndex: array[0..High(ViewNames)] of LongInt;
  SavedCStateControl: array[0..MaximumSavedProcessors - 1] of QWord;
  LogText: array[0..LogBytes - 1] of Char;

{ --- Register access ------------------------------------------------------------ }

function Read32(Context: Pointer; Pmc: LongInt; Offset: LongWord): LongWord;
begin
  if (Mappings[Pmc].Base = nil) or (Offset + 4 > Mappings[Pmc].Bytes) then
    Exit(0);
  Result := PLongWord(Mappings[Pmc].Base + Offset)^;
end;

procedure Write32(Context: Pointer; Pmc: LongInt; Offset, Value: LongWord);
begin
  if (Mappings[Pmc].Base = nil) or (Offset + 4 > Mappings[Pmc].Bytes) then
    Exit;
  PLongWord(Mappings[Pmc].Base + Offset)^ := Value;
end;

function Read8(Context: Pointer; Pmc: LongInt; Offset: LongWord): Byte;
begin
  if (Mappings[Pmc].Base = nil) or (Offset + 1 > Mappings[Pmc].Bytes) then
    Exit(0);
  Result := Mappings[Pmc].Base[Offset];
end;

function ReadMsr(Context: Pointer; Msr: LongWord; out Value: QWord): Boolean;
begin
  Result := ReadModelSpecificRegisterSafely(Msr, Value);
end;

procedure SleepFor(Context: Pointer; Milliseconds: LongWord);
begin
  SleepMilliseconds(Milliseconds);
end;

{ --- Log ---------------------------------------------------------------------------- }

procedure Say(Text: PChar);
begin
  DebugBeginMessage;
  DebugWriteTag('pmc');
  DebugWriteLine(Text);
  DebugEndMessage;
end;

{ The text a check wrote, line by line. }
procedure SayLines(Text: PChar);
var
  Start: PtrUInt;
  Index: PtrUInt;
  Line: array[0..255] of Char;
  Length_: PtrUInt;
begin
  Start := 0;
  Index := 0;
  while True do
  begin
    if (Text[Index] = #10) or (Text[Index] = #0) then
    begin
      Length_ := Index - Start;
      if Length_ > High(Line) then
        Length_ := High(Line);
      if Length_ > 0 then
      begin
        CopyMemory(@Line[0], @Text[Start], Length_);
        Line[Length_] := #0;
        Say(@Line[0]);
      end;
      if Text[Index] = #0 then
        Break;
      Start := Index + 1;
    end;
    Inc(Index);
  end;
end;

{ --- Finding it ---------------------------------------------------------------------- }

function IsIntel(out Family, Model: LongWord; out UnderHypervisor: Boolean): Boolean;
var
  Registers: TCpuidResult;
  BaseFamily: LongWord;
begin
  Family := 0;
  Model := 0;
  UnderHypervisor := False;
  ExecuteCpuid(0, 0, Registers);
  { "GenuineIntel": EBX, EDX, ECX. }
  Result := (Registers.Ebx = $756E6547) and (Registers.Edx = $49656E69) and (Registers.Ecx = $6C65746E);
  if not Result then
    Exit;
  ExecuteCpuid(1, 0, Registers);
  BaseFamily := (Registers.Eax shr 8) and $F;
  Family := BaseFamily;
  if BaseFamily = $F then
    Family := BaseFamily + ((Registers.Eax shr 20) and $FF);
  Model := (Registers.Eax shr 4) and $F;
  if (BaseFamily = 6) or (BaseFamily = $F) then
    Model := Model or (((Registers.Eax shr 16) and $F) shl 4);
  UnderHypervisor := (Registers.Ecx and CpuidHypervisorBit) <> 0;
end;

function FindModel(Family, Model: LongWord): PPmcDeviceInfo;
var
  Index: LongInt;
begin
  for Index := 0 to High(PmcCpuModels) do
    if (PmcCpuModels[Index].Family = Family) and (PmcCpuModels[Index].Model = Model) then
      Exit(PmcCpuModels[Index].Info);
  Result := nil;
end;

function IsPlatformModel(Family, Model: LongWord): Boolean;
var
  Index: LongInt;
begin
  Result := False;
  if Family <> 6 then
    Exit;
  for Index := 0 to High(PlatformModels) do
    if PlatformModels[Index] = Model then
      Exit(True);
end;

function FindIntelPci(DeviceId: Word): PPciDevice;
var
  Index: Integer;
  Pci: PPciDevice;
begin
  for Index := 0 to PciDeviceCount - 1 do
  begin
    Pci := PciDeviceAt(Index);
    if (Pci <> nil) and not Pci^.Removed and (Pci^.VendorId = IntelVendorId) and (Pci^.DeviceId = DeviceId) then
      Exit(Pci);
  end;
  Result := nil;
end;

function MapPmc(Index: LongInt; Base: QWord; Map: PPmcRegisterMap; DeviceId: Word): Boolean;
begin
  Mappings[Index].Bytes := LongWord(Map^.RegisterMapLength);
  Mappings[Index].Base := PByte(MapDeviceMemory(Base, Mappings[Index].Bytes));
  Result := Mappings[Index].Base <> nil;
  if not Result then
    Exit;
  Device.Pmcs[Index].Present := True;
  Device.Pmcs[Index].BaseAddress := Base;
  Device.Pmcs[Index].Map := Map;
  Device.Pmcs[Index].DeviceId := DeviceId;
end;

function FindRegisterMap(List: PPmcInfo; DeviceId: Word): PPmcRegisterMap;
begin
  Result := nil;
  if List = nil then
    Exit;
  while List^.Map <> nil do
  begin
    if List^.DeviceId = DeviceId then
      Exit(List^.Map);
    Inc(List);
  end;
end;

function ReadSsram64(Base: PByte; Offset: LongWord): QWord;
begin
  { lo_hi_readq }
  Result := PLongWord(Base + Offset)^;
  Result := Result or (QWord(PLongWord(Base + Offset + 4)^) shl 32);
end;

{ pmc_ssram_get_devid_pwrmbase on an SSRAM header at Physical. }
function ReadSsramHeader(Physical: QWord; out PwrmBase: QWord; out DeviceId: Word; out IoeBase, PchBase: QWord): Boolean;
var
  Header: PByte;
begin
  Result := False;
  PwrmBase := 0;
  DeviceId := 0;
  IoeBase := 0;
  PchBase := 0;
  if Physical = 0 then
    Exit;
  Header := PByte(MapDeviceMemory(Physical, SsramHeaderSize));
  if Header = nil then
    Exit;
  PwrmBase := ReadSsram64(Header, SsramPwrmOffset) and SsramBaseAddressMask;
  DeviceId := PWord(Header + SsramDeviceIdOffset)^;
  IoeBase := ReadSsram64(Header, SsramIoeOffset) and SsramBaseAddressMask;
  PchBase := ReadSsram64(Header, SsramPchOffset) and SsramBaseAddressMask;
  UnmapDeviceMemory(Header, SsramHeaderSize);
  Result := True;
end;

{ pmc_core_pmc_add for one PMC found in SSRAM. }
procedure AddSsramPmc(Info: PPmcDeviceInfo; Index: LongInt; PwrmBase: QWord; DeviceId: Word);
var
  Map: PPmcRegisterMap;
begin
  Map := FindRegisterMap(Info^.RegisterMapList, DeviceId);
  if (Map = nil) or (PwrmBase = 0) then
    Exit;
  MapPmc(Index, PwrmBase, Map, DeviceId);
end;

function InList(Info: PPmcDeviceInfo; Index: LongInt): Boolean;
var
  Entry: LongInt;
begin
  Result := False;
  for Entry := 0 to LongInt(Info^.PmcCount) - 1 do
    if Info^.PmcList[Entry] = Index then
      Exit(True);
end;

{ pmc_core_ssram_get_reg_base: False when the main PMC was not found. }
function FindSsramPmcs(Info: PPmcDeviceInfo): Boolean;
var
  Index: LongInt;
  Pci: PPciDevice;
  Bar: TPciBar;
  PwrmBase, IoeSsram, PchSsram: QWord;
  Ignored1, Ignored2: QWord;
  DeviceId: Word;
begin
  for Index := 0 to High(SsramPciDevices) do
  begin
    Pci := FindIntelPci(SsramPciDevices[Index]);
    if (Pci = nil) or not PciReadBar(Pci, 0, Bar) or Bar.IsIoPort then
      Continue;
    PciEnableDevice(Pci, False);
    if not ReadSsramHeader(Bar.PhysicalAddress, PwrmBase, DeviceId, IoeSsram, PchSsram) then
      Continue;
    if InList(Info, PmcIndexMain) then
      AddSsramPmc(Info, PmcIndexMain, PwrmBase, DeviceId);
    { The secondary PMCs' SSRAM behind hidden devices, at fixed offsets
      of the main one's (0: not there). }
    if InList(Info, PmcIndexIoe) and ReadSsramHeader(IoeSsram, PwrmBase, DeviceId, Ignored1, Ignored2) then
      AddSsramPmc(Info, PmcIndexIoe, PwrmBase, DeviceId);
    if InList(Info, PmcIndexPch) and ReadSsramHeader(PchSsram, PwrmBase, DeviceId, Ignored1, Ignored2) then
      AddSsramPmc(Info, PmcIndexPch, PwrmBase, DeviceId);
    Break;
  end;
  for Index := 0 to High(SsramAcpiDevices) do
  begin
    Pci := FindIntelPci(SsramAcpiDevices[Index].Id);
    if (Pci = nil) or not PciReadBar(Pci, 0, Bar) or Bar.IsIoPort then
      Continue;
    PciEnableDevice(Pci, False);
    if ReadSsramHeader(Bar.PhysicalAddress, PwrmBase, DeviceId, Ignored1, Ignored2) and
       InList(Info, SsramAcpiDevices[Index].Index) then
      AddSsramPmc(Info, SsramAcpiDevices[Index].Index, PwrmBase, DeviceId);
  end;
  Result := Device.Pmcs[PmcIndexMain].Present;
end;

{ get_primary_reg_base. }
function FindPrimaryBase(Map: PPmcRegisterMap): Boolean;
var
  Table: PAcpiTableHeader;
  Address: QWord;
  Base: QWord;
begin
  Address := 0;
  Table := FindAcpiTable('LPIT', 0);
  if Table <> nil then
    Address := FindLpitResidencyAddress(PByte(Table), Table^.Length);
  if Address <> 0 then
    Base := Address - Map^.SlpS0Offset
  else
    Base := PmcBaseAddressDefault;
  Result := MapPmc(PmcIndexMain, Base, Map, 0);
end;

{ pmc_core_set_device_d3: an Intel device without a driver to D3hot. }
procedure SetDeviceD3(DeviceId: Word);
var
  Pci: PPciDevice;
  Node: PDeviceNode;
  Capability: Word;
  Control: Word;
begin
  Pci := FindIntelPci(DeviceId);
  if Pci = nil then
    Exit;
  Node := FindPciNode(Pci);
  if (Node <> nil) and (Node^.Driver <> nil) then
    Exit;
  Capability := FindPciCapability(Pci, PciCapabilityPowerManagement);
  if Capability = 0 then
    Exit;
  Control := PciRead16(Pci, Capability + PciPowerControlStatus);
  if (Control and PciPowerStateMask) = PciPowerStateD3Hot then
    Exit;
  DebugBeginMessage;
  DebugWriteTag('pmc');
  DebugWrite('8086:');
  DebugWriteHex(DeviceId, 4);
  DebugWriteLine(': Setting to D3hot');
  DebugEndMessage;
  PciWrite16(Pci, Capability + PciPowerControlStatus, (Control and not PciPowerStateMask) or PciPowerStateD3Hot);
  { The PCI PM D0 to D3hot transition time. }
  SleepMilliseconds(10);
end;

procedure DoD3Fixups(Info: PPmcDeviceInfo);
var
  Index: LongInt;
begin
  for Index := 0 to LongInt(Info^.D3DeviceCount) - 1 do
    SetDeviceD3(Info^.D3Devices[Index]);
end;

{ The S0ix _DSM's function 1 (pmc_core_get_tgl_lpm_reqs). }
procedure ReadTigerLakeRequirements;
const
  { 57a6512e-3979-4e9d-9708-ff13b2508972 in its ACPI byte order. }
  S0ixGuid: array[0..15] of Byte = ($2E, $51, $A6, $57, $79, $39, $9D, $4E, $97, $08, $FF, $13, $B2, $50, $89, $72);
var
  Method: PAmlNode;
  Arguments: array[0..3] of TAmlValue;
  Value: TAmlValue;
  Index: LongInt;
begin
  if (PowerEngine = nil) or (PowerEngine^.Node = nil) then
    Exit;
  LockAmlInterpreter;
  Method := FindChild(PAmlNode(PowerEngine^.Node), SegmentOf('_DSM'));
  if Method <> nil then
  begin
    Arguments[0] := MakeBufferFrom(@S0ixGuid[0], SizeOf(S0ixGuid));
    Arguments[1] := MakeInteger(0);
    Arguments[2] := MakeInteger(S0ixDsmGetLowModeRegisters);
    Arguments[3] := MakePackage(0);
    if EvaluateNode(Method, @Arguments[0], 4, Value) then
    begin
      if Value.Kind = AmlBuffer then
        TakePmcTigerLakeRequirements(Device, ValueData(Value), ValueLength(Value));
      ReleaseValue(Value);
    end;
    for Index := 0 to 3 do
      ReleaseValue(Arguments[Index]);
  end;
  UnlockAmlInterpreter;
end;

function DmiMatches(StructureType: Byte; Field: Integer; Wanted: PChar): Boolean;
var
  Header: TAbiSmbiosTables;
  Table: PByte;
  Text: array[0..63] of Char;
begin
  Result := False;
  Table := ReportedSmbiosTable(Header);
  if (Table <> nil) and FindSmbiosString(Table, Header.TableLength, StructureType, Field, @Text[0], SizeOf(Text)) then
    Result := TextIsEqual(@Text[0], Wanted);
end;

{ pmc_core_do_dmi_quirks: the HP Elite x2 1013 G3's firmware keeps the
  24 MHz crystal up until the PMC asserts SLP_S0#. }
procedure DoDmiQuirks;
var
  Map: PPmcRegisterMap;
  Value: LongWord;
begin
  if not DmiMatches(1, SmbiosManufacturerField, 'HP') or
     not DmiMatches(1, SmbiosProductNameField, 'HP Elite x2 1013 G3') then
    Exit;
  Map := Device.Pmcs[PmcIndexMain].Map;
  Value := ReadPmcRegister(Device, PmcIndexMain, Map^.PmVric1Offset);
  Value := (Value or SptPmcVric1CrystalShutdownQualificationDisable) and not SptPmcVric1SlpS0LowVoltageEnable;
  WritePmcRegister(Device, PmcIndexMain, Map^.PmVric1Offset, Value);
end;

{ tsc_khz, measured over 20 ms. }
function MeasureTscKilohertz: QWord;
var
  StartTsc, EndTsc: QWord;
  StartTime, EndTime: QWord;
begin
  StartTime := ClockNanoseconds;
  StartTsc := ReadModelSpecificRegister(MsrTimeStampCounter);
  SleepMilliseconds(20);
  EndTsc := ReadModelSpecificRegister(MsrTimeStampCounter);
  EndTime := ClockNanoseconds;
  if EndTime <= StartTime then
    Exit(0);
  Result := ((EndTsc - StartTsc) * 1000000) div (EndTime - StartTime);
end;

{ pmc_core_get_crystal_freq. }
function CrystalFrequency: LongWord;
var
  Registers: TCpuidResult;
begin
  Result := 0;
  ExecuteCpuid(0, 0, Registers);
  if Registers.Eax < $15 then
    Exit;
  ExecuteCpuid($15, 0, Registers);
  if (Registers.Ebx = 0) or (Registers.Eax = 0) then
    Exit;
  Result := Registers.Ecx;
end;

function OptionIsZero(Name: PChar): Boolean;
var
  Number: QWord;
begin
  Result := GetKernelOptionNumber(Name, Number) and (Number = 0);
end;

function OptionIsOne(Name: PChar): Boolean;
var
  Number: QWord;
begin
  Result := GetKernelOptionNumber(Name, Number) and (Number = 1);
end;

{ --- Views ------------------------------------------------------------------------------ }

procedure RenderView(Context: Pointer; Index: LongInt; var View: TViewText);
begin
  if not Present then
    Exit;
  AcquireMutex(Lock);
  case ViewIndex[Index] of
    0: ViewPmcSlpS0Residency(Device, View);
    1: ViewPmcPpfear(Device, View);
    4: ViewPmcLtr(Device, View);
    5: ViewPmcS0ixBlocker(Device, View);
    6: ViewPmcPackageCState(Device, View);
    7: ViewPmcPll(Device, View);
    8: ViewPmcMphy(Device, View);
    9: ViewPmcSlpS0Debug(Device, View);
    10: ViewPmcSlpS0DebugLatch(Device, View);
    11: ViewPmcSubstateResidencies(Device, View);
    12: ViewPmcSubstateStatus(Device, View);
    13: ViewPmcSubstateLiveStatus(Device, View);
    14: ViewPmcLpmLatchMode(Device, View);
    15:
      if Device.Info^.Requirements = PmcRequirementsBlockerTable then
        ViewPmcSubstateBlockerRequirements(Device, View)
      else
        ViewPmcSubstateRequirements(Device, View);
    16: ViewPmcPsonResidency(Device, View);
    17: ViewPmcEtr3(Device, View);
  end;
  ReleaseMutex(Lock);
end;

function WriteView(Context: Pointer; Index: LongInt; Text: PChar; Count: LongWord): LongInt;
begin
  if not Present then
    Exit(PmcErrorNoDevice);
  AcquireMutex(Lock);
  case ViewIndex[Index] of
    2: Result := WritePmcLtrIgnore(Device, Text, Count);
    3: Result := WritePmcLtrRestore(Device, Text, Count);
    10: Result := WritePmcSlpS0DebugLatch(Device, Text, Count);
    14: Result := WritePmcLpmLatchMode(Device, Text, Count);
    17: Result := WritePmcEtr3(Device, Text, Count);
  else
    Result := PmcErrorInvalid;
  end;
  ReleaseMutex(Lock);
end;

procedure MakeViews;
var
  Set_: TDiagnosticViews;
  Index: LongInt;
begin
  StartDiagnosticViews(Set_, @RenderView, @WriteView, nil);
  for Index := 0 to High(ViewNames) do
  begin
    if not PmcHasView(Device, ViewNames[Index], PsonEnabled) then
      Continue;
    ViewIndex[Set_.Count] := Index;
    { ltr_ignore reads empty, ltr_restore is write-only (0200). }
    AddDiagnosticView(Set_, ViewNames[Index], Index <> 3,
      Index in [2, 3, 10, 14, 17]);
  end;
  Views := CreateDiagnosticFile('pmc_core', Set_);
end;

{ --- Start and stop ---------------------------------------------------------------- }

procedure WriteFound(Family, Model: LongWord);
var
  Index: LongInt;
begin
  DebugBeginMessage;
  DebugWriteTag('pmc');
  DebugWrite('Intel PMC core (family ');
  DebugWriteDecimal(Family);
  DebugWrite(' model 0x');
  DebugWriteHex(Model, 2);
  DebugWrite(', PWRMBASE 0x');
  DebugWriteHex(Device.Pmcs[PmcIndexMain].BaseAddress, 8);
  for Index := 1 to MaximumPmcCount - 1 do
    if Device.Pmcs[Index].Present then
    begin
      DebugWrite(', PMC');
      DebugWriteDecimal(Index);
      DebugWrite(' 0x');
      DebugWriteHex(Device.Pmcs[Index].BaseAddress, 8);
    end;
  DebugWrite(', ');
  DebugWriteDecimal(Device.Pmcs[PmcIndexMain].LpmModeCount);
  DebugWrite(' substates');
  for Index := 0 to Device.Pmcs[PmcIndexMain].LpmModeCount - 1 do
  begin
    DebugWrite(' ');
    DebugWrite(PmcLpmModes[Device.Pmcs[PmcIndexMain].LpmEnabledModes[Index]]);
  end;
  if Device.XramReadBit then
    DebugWrite(', PMC_READ_DISABLE set');
  if Views <> nil then
    DebugWriteLine('): /dev/pmc_core')
  else
    DebugWriteLine(')');
  DebugEndMessage;
end;

procedure StartIntelPmc;
var
  Family, Model: LongWord;
  UnderHypervisor: Boolean;
  Info: PPmcDeviceInfo;
  Access: TPmcAccess;
  Index: Integer;
  Number: QWord;
  Ssram: Boolean;
begin
  StopIntelPmc;
  if not LockReady then
  begin
    InitializeMutex(Lock);
    LockReady := True;
  end;
  if not IsIntel(Family, Model, UnderHypervisor) then
    Exit;
  Info := FindModel(Family, Model);
  if Info = nil then
    Exit;
  PowerEngine := nil;
  Index := FindPlatformDevice('INT33A1', 0);
  if Index >= 0 then
    PowerEngine := PlatformDeviceAt(Index)
  else if UnderHypervisor or not IsPlatformModel(Family, Model) then
    Exit;
  Access.Context := nil;
  Access.Read32 := @Read32;
  Access.Write32 := @Write32;
  Access.Read8 := @Read8;
  Access.ReadMsr := @ReadMsr;
  Access.Sleep := @SleepFor;
  InitializePmcDevice(Device, Access);
  FillMemory(@Mappings, SizeOf(Mappings), 0);
  Device.Info := Info;
  Device.CrystalFrequency := CrystalFrequency;
  Device.WarnOnS0ixFailures := OptionIsOne('pmc.warn_on_s0ix_failures');
  Device.LtrIgnoreAllSuspend := not OptionIsZero('pmc.ltr_ignore_all_suspend');
  { The generation's init. }
  if Info^.Setup = PmcInitializeSunrisePoint then
    { Coffee Lake: Kaby Lake's CPU with Cannon Point's PCH. }
    if FindIntelPci(SptPmcPciDeviceId) = nil then
    begin
      Info := @CnpPmcDev;
      Device.Info := Info;
    end;
  DoD3Fixups(Info);
  Ssram := (Info^.RegisterMapList <> nil) and FindSsramPmcs(Info);
  if not Ssram then
  begin
    if Info^.RegisterMapList <> nil then
      Say('Failed to get PMC info from SSRAM, using legacy init');
    if not FindPrimaryBase(Info^.Map) then
    begin
      Say('its registers could not be mapped: not used');
      StopIntelPmc;
      Exit;
    end;
  end;
  GetPmcLowPowerModes(Device);
  if Info^.Setup = PmcInitializeTigerLake then
    ReadTigerLakeRequirements;
  Device.XramReadBit := PmcCheckReadLockBit(Device);
  DoDmiQuirks;
  Device.TscKilohertz := MeasureTscKilohertz;
  PsonEnabled := (PowerEngine <> nil) and
    PlatformPropertyInteger(PowerEngine, 'intel-cec-pson-switching-enabled-in-s0', Number) and (Number = 1);
  Present := True;
  MakeViews;
  WriteFound(Family, Model);
end;

procedure StopIntelPmc;
var
  Index: LongInt;
begin
  Present := False;
  if Views <> nil then
    RemoveDiagnosticFile(Views);
  for Index := 0 to MaximumPmcCount - 1 do
  begin
    if Mappings[Index].Base <> nil then
      UnmapDeviceMemory(Mappings[Index].Base, Mappings[Index].Bytes);
    Mappings[Index].Base := nil;
    Device.Pmcs[Index].Present := False;
  end;
end;

function IntelPmcIsPresent: Boolean;
begin
  Result := Present;
end;

{ --- Suspend to idle ---------------------------------------------------------------- }

procedure DisableC1AutoDemote(Context: Pointer);
var
  Value: QWord;
  Processor: LongWord;
begin
  Processor := CurrentProcessorIndex;
  if (Processor >= MaximumSavedProcessors) or
     not ReadModelSpecificRegisterSafely(MsrPackageCStateConfigurationControl, Value) then
    Exit;
  SavedCStateControl[Processor] := Value;
  WriteModelSpecificRegister(MsrPackageCStateConfigurationControl, Value and not NehalemC1AutoDemote);
end;

procedure RestoreC1AutoDemote(Context: Pointer);
var
  Processor: LongWord;
begin
  Processor := CurrentProcessorIndex;
  if Processor < MaximumSavedProcessors then
    WriteModelSpecificRegister(MsrPackageCStateConfigurationControl, SavedCStateControl[Processor]);
end;

procedure EnterIntelPmcIdle;
begin
  if not Present then
    Exit;
  { s2idle_cpu_quirk: suspend to idle is never through the firmware. }
  if Device.Info^.SuspendCannonLake then
    RunOnEveryProcessor(@DisableC1AutoDemote, nil);
  AcquireMutex(Lock);
  if not PmcSuspend(Device, False) then
    Say('the package C-state or SLP_S0 counters could not be read');
  ReleaseMutex(Lock);
end;

procedure LeaveIntelPmcIdle(SleptMilliseconds: QWord);
var
  Log: TViewText;
begin
  if not Present then
    Exit;
  DoD3Fixups(Device.Info);
  if Device.Info^.SuspendCannonLake then
    RunOnEveryProcessor(@RestoreC1AutoDemote, nil);
  StartViewText(Log, @LogText[0], SizeOf(LogText));
  AcquireMutex(Lock);
  PmcResume(Device, False, Log);
  ReleaseMutex(Lock);
  DebugBeginMessage;
  DebugWriteTag('pmc');
  if Device.LastS0ixFailed then
    DebugWrite('S0ix NOT reached: ')
  else
    DebugWrite('S0ix reached: ');
  DebugWrite('SLP_S0 residency ');
  DebugWriteDecimal(Device.LastS0ixMicroseconds);
  DebugWrite(' us of ');
  DebugWriteDecimal(SleptMilliseconds);
  DebugWriteLine(' ms');
  DebugEndMessage;
  if Log.Length > 0 then
    SayLines(@LogText[0]);
end;

procedure GetIdleReport(out Report: TLowPowerIdleReport);
begin
  Report.Known := Present and Device.LastS0ixKnown;
  Report.ReachedS0i3 := Report.Known and not Device.LastS0ixFailed;
  if Report.Known then
    Report.S0i3Microseconds := Device.LastS0ixMicroseconds
  else
    Report.S0i3Microseconds := 0;
end;

procedure PmcStarted(Node: PDeviceNode);
begin
  { acpi-lps0's node (INT33A1's) started again after a stop. }
  if (Node^.StopCount > 0) and (PowerEngine <> nil) and (Node = PowerEngine^.DeviceNode) then
    StartIntelPmc;
end;

procedure RegisterIntelPmcIdle;
var
  Operations: TLowPowerIdleOperations;
begin
  Operations.Start := @StartIntelPmc;
  Operations.Stop := @StopIntelPmc;
  Operations.Started := @PmcStarted;
  Operations.Enter := @EnterIntelPmcIdle;
  Operations.Leave := @LeaveIntelPmcIdle;
  Operations.GetReport := @GetIdleReport;
  RegisterLowPowerIdleDevice(Operations);
end;

end.
