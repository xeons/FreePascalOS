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
  The Intel PMC core driver's logic (Linux 7.3.7's
  drivers/platform/x86/intel/pmc/core.c), over register access given
  by the caller (Drivers.IntelPmc on hardware, the host test against a
  played PMC):
  - the SLP_S0 residency (pmc_core_dev_state_get with
    pmc_core_adjust_slp_s0_step: Alder Lake's PCH has no SLP_S0
    counter and its low power mode counter's 30.5 us tick is used), the
    PSON residency, the read lock bit;
  - LTR: decoding (convert_ltr_scale, the snoop and non-snoop halves),
    ignoring one by its ltr_show index over several PMCs
    (pmc_core_send_ltr_ignore), ignoring all around suspend and
    restoring them (pmc_core_ltr_ignore_all, which takes the ME's back:
    ignoring it keeps Alder Lake's PCH out of the deeper substates);
  - the low power modes (pmc_core_pmc_get_low_power_modes: LPM_EN's
    modes ordered by LPM_PRI when it verifies, else LPM_DEFAULT_PRI);
  - suspend and resume (pmc_core_suspend, pmc_core_resume_common): the
    package C-state and S0ix counters saved, compared after, and when
    S0ix failed, why (the deepest package C-state not reached, or the
    SLP_S0 debug and low power mode status registers);
  - every debugfs view of pmc_core, in the reference's format, and its
    writes (ltr_ignore, ltr_restore, lpm_latch_mode, slp_s0_dbg_latch)
    and the etr3 attribute.
  Plain Pascal: the host test uses it. The caller serializes (the
  reference's pmcdev->lock).
}
unit Drivers.IntelPmcCore;

{$mode objfpc}
{$pointermath on}

interface

uses
  Io.ViewText,
  Drivers.IntelPmcTypes;

const
  PmcErrorInvalid = -22;
  PmcErrorBusy = -16;
  PmcErrorUnsupported = -95;
  PmcErrorAccess = -13;
  PmcErrorIo = -5;
  PmcErrorNoDevice = -19;
  { 8 modes of at most 15 maps, or 107 blockers. }
  PmcRequirementCapacity = 128;

type
  TPmcAccess = record
    Context: Pointer;
    Read32: function(Context: Pointer; Pmc: LongInt; Offset: LongWord): LongWord;
    Write32: procedure(Context: Pointer; Pmc: LongInt; Offset, Value: LongWord);
    Read8: function(Context: Pointer; Pmc: LongInt; Offset: LongWord): Byte;
    { rdmsrq_safe: False when the MSR cannot be read. }
    ReadMsr: function(Context: Pointer; Msr: LongWord; out Value: QWord): Boolean;
    Sleep: procedure(Context: Pointer; Milliseconds: LongWord);
  end;

  { struct pmc. }
  TPmcState = record
    Present: Boolean;
    BaseAddress: QWord;
    Map: PPmcRegisterMap;
    HasRequirements: Boolean;
    Requirements: array[0..PmcRequirementCapacity - 1] of LongWord;
    LtrIgnoreSaved: LongWord;
    LpmModeCount: Byte;
    LpmEnabledModes: array[0..LpmMaximumModeCount - 1] of Byte;
    DeviceId: Word;
  end;

  { struct pmc_dev. }
  TPmcDevice = record
    Access: TPmcAccess;
    Pmcs: array[0..MaximumPmcCount - 1] of TPmcState;
    Info: PPmcDeviceInfo;
    CrystalFrequency: LongWord;
    XramReadBit: Boolean;
    S0ixCounter: QWord;
    PackageCResidency: array[0..MsrMapCount - 1] of QWord;
    SlpS0DebugLatch: Boolean;
    TscKilohertz: QWord;
    { module parameters: warn_on_s0ix_failures (off), ltr_ignore_all_suspend (on). }
    WarnOnS0ixFailures: Boolean;
    LtrIgnoreAllSuspend: Boolean;
    { The last resume's check. }
    LastS0ixKnown: Boolean;
    LastS0ixFailed: Boolean;
    LastS0ixMicroseconds: QWord;
  end;

  TPmcView = procedure(var Device: TPmcDevice; var View: TViewText);

{ Clears Device with the module parameters' defaults. }
procedure InitializePmcDevice(out Device: TPmcDevice; constref Access: TPmcAccess);
function ReadPmcRegister(var Device: TPmcDevice; Pmc: LongInt; Offset: LongWord): LongWord;
procedure WritePmcRegister(var Device: TPmcDevice; Pmc: LongInt; Offset, Value: LongWord);
{ pmc_core_adjust_slp_s0_step. }
function AdjustPmcSlpS0Step(constref Pmc: TPmcState; Value: LongWord): QWord;
{ pmc_core_dev_state_get: the primary PMC's SLP_S0 residency (us). }
function ReadPmcSlpS0Residency(var Device: TPmcDevice): QWord;
function PmcCheckReadLockBit(var Device: TPmcDevice): Boolean;
function ConvertPmcLtrScale(Scale: LongWord): LongWord;
procedure DecodePmcLtr(Raw: LongWord; out NonSnoop, Snoop: QWord);
function SendPmcLtrIgnore(var Device: TPmcDevice; Value: LongWord; Ignore: Boolean): LongInt;
procedure PmcLtrIgnoreAll(var Device: TPmcDevice);
procedure PmcLtrRestoreAll(var Device: TPmcDevice);
{ pmc_core_pri_verify. }
function VerifyPmcPriority(Priority: LongWord; out Order: array of Byte): Boolean;
procedure GetPmcLowPowerModes(var Device: TPmcDevice);
{ The maximum hardware sleep the counter can measure (us,
  pm_report_max_hw_sleep). }
function PmcMaximumHardwareSleep(var Device: TPmcDevice): QWord;
{ set_etr3. }
function SetPmcEtr3(var Device: TPmcDevice): LongInt;

{ pmc_core_suspend: ViaFirmware is pm_suspend_via_firmware (S3).
  Cannon Lake's suspend (the GbE's LTR ignored) when the generation
  has it; the C1 auto demotion is the caller's. False: a counter could
  not be read (-EIO). }
function PmcSuspend(var Device: TPmcDevice; ViaFirmware: Boolean): Boolean;
{ pmc_core_resume with cnl_resume and pmc_core_resume_common: the LTRs
  restored, the S0ix check made (LastS0ix*), and with
  WarnOnS0ixFailures what blocked it written to Log. }
procedure PmcResume(var Device: TPmcDevice; ViaFirmware: Boolean; var Log: TViewText);

{ The debugfs views (pmc_core/NAME). }
procedure ViewPmcSlpS0Residency(var Device: TPmcDevice; var View: TViewText);
procedure ViewPmcPpfear(var Device: TPmcDevice; var View: TViewText);
procedure ViewPmcMphy(var Device: TPmcDevice; var View: TViewText);
procedure ViewPmcPll(var Device: TPmcDevice; var View: TViewText);
procedure ViewPmcLtr(var Device: TPmcDevice; var View: TViewText);
procedure ViewPmcS0ixBlocker(var Device: TPmcDevice; var View: TViewText);
procedure ViewPmcPackageCState(var Device: TPmcDevice; var View: TViewText);
procedure ViewPmcSlpS0Debug(var Device: TPmcDevice; var View: TViewText);
procedure ViewPmcSubstateResidencies(var Device: TPmcDevice; var View: TViewText);
procedure ViewPmcSubstateStatus(var Device: TPmcDevice; var View: TViewText);
procedure ViewPmcSubstateLiveStatus(var Device: TPmcDevice; var View: TViewText);
procedure ViewPmcLpmLatchMode(var Device: TPmcDevice; var View: TViewText);
procedure ViewPmcSubstateRequirements(var Device: TPmcDevice; var View: TViewText);
procedure ViewPmcSubstateBlockerRequirements(var Device: TPmcDevice; var View: TViewText);
procedure ViewPmcPsonResidency(var Device: TPmcDevice; var View: TViewText);
procedure ViewPmcEtr3(var Device: TPmcDevice; var View: TViewText);
procedure ViewPmcSlpS0DebugLatch(var Device: TPmcDevice; var View: TViewText);

{ The writes: the count taken, or a PmcError. }
function WritePmcLtrIgnore(var Device: TPmcDevice; Text: PChar; Count: LongWord): LongInt;
function WritePmcLtrRestore(var Device: TPmcDevice; Text: PChar; Count: LongWord): LongInt;
function WritePmcLpmLatchMode(var Device: TPmcDevice; Text: PChar; Count: LongWord): LongInt;
function WritePmcSlpS0DebugLatch(var Device: TPmcDevice; Text: PChar; Count: LongWord): LongInt;
function WritePmcEtr3(var Device: TPmcDevice; Text: PChar; Count: LongWord): LongInt;

{ Which views a PMC has (pmc_core_dbgfs_register's conditions);
  PsonEnabled: the ACPI property intel-cec-pson-switching-enabled-in-s0
  is 1. }
function PmcHasView(var Device: TPmcDevice; Name: PChar; PsonEnabled: Boolean): Boolean;

{ lpit_read_residency_count_address (drivers/acpi/acpi_lpit.c's
  lpit_process): the first enabled native C-state descriptor's
  residency counter in system memory, 0 if the LPIT has none. }
function FindLpitResidencyAddress(Table: PByte; Length: LongWord): QWord;

{ The S0ix _DSM's low power mode registers (tgl.c): Buffer of Length
  bytes is LPM_MAX_NUM_MODES * lpm_num_maps * 4 bytes or refused. }
function TakePmcTigerLakeRequirements(var Device: TPmcDevice; Buffer: PByte; Length: LongWord): Boolean;

implementation

uses
  Runtime.Memory,
  Drivers.IntelPmcAdl;

const
  ReadDeniedText = 'Access denied: please disable PMC_READ_DISABLE setting in BIOS.';

{ --- Access ------------------------------------------------------------------- }

procedure InitializePmcDevice(out Device: TPmcDevice; constref Access: TPmcAccess);
begin
  FillMemory(@Device, SizeOf(Device), 0);
  Device.Access := Access;
  Device.WarnOnS0ixFailures := False;
  Device.LtrIgnoreAllSuspend := True;
end;

function ReadPmcRegister(var Device: TPmcDevice; Pmc: LongInt; Offset: LongWord): LongWord;
begin
  Result := Device.Access.Read32(Device.Access.Context, Pmc, Offset);
end;

procedure WritePmcRegister(var Device: TPmcDevice; Pmc: LongInt; Offset, Value: LongWord);
begin
  Device.Access.Write32(Device.Access.Context, Pmc, Offset, Value);
end;

function ReadByte(var Device: TPmcDevice; Pmc: LongInt; Offset: LongWord): Byte;
begin
  Result := Device.Access.Read8(Device.Access.Context, Pmc, Offset);
end;

procedure SleepMilliseconds(var Device: TPmcDevice; Milliseconds: LongWord);
begin
  if Assigned(Device.Access.Sleep) then
    Device.Access.Sleep(Device.Access.Context, Milliseconds);
end;

function ReadMsr(var Device: TPmcDevice; Msr: LongWord; out Value: QWord): Boolean;
begin
  Value := 0;
  Result := Assigned(Device.Access.ReadMsr) and Device.Access.ReadMsr(Device.Access.Context, Msr, Value);
end;

function MapLength(Maps: PPPmcBitMap): LongInt;
begin
  Result := 0;
  if Maps = nil then
    Exit;
  while Maps[Result] <> nil do
    Inc(Result);
end;

function TextEquals(A, B: PChar): Boolean;
var
  Index: LongInt;
begin
  Index := 0;
  while (A[Index] <> #0) and (A[Index] = B[Index]) do
    Inc(Index);
  Result := A[Index] = B[Index];
end;

{ sysfs_streq: equal but for one trailing newline on either. }
function SysfsEquals(Text: PChar; Count: LongWord; Wanted: PChar): Boolean;
var
  Index: LongWord;
begin
  Index := 0;
  while (Index < Count) and (Text[Index] <> #0) and (Wanted[Index] <> #0) and (Text[Index] = Wanted[Index]) do
    Inc(Index);
  if Wanted[Index] <> #0 then
    Exit(False);
  if (Index >= Count) or (Text[Index] = #0) then
    Exit(True);
  Result := (Text[Index] = #10) and ((Index + 1 >= Count) or (Text[Index + 1] = #0));
end;

{ kstrtou32 in Base: digits with at most one trailing newline. }
function ParseNumber(Text: PChar; Count: LongWord; Base: LongWord; out Value: LongWord): Boolean;
var
  Index: LongWord;
  Digit: LongWord;
  Total: QWord;
  Character: Char;
begin
  Value := 0;
  Total := 0;
  Index := 0;
  if (Base = 16) and (Count >= 2) and (Text[0] = '0') and ((Text[1] = 'x') or (Text[1] = 'X')) then
    Index := 2;
  if Index >= Count then
    Exit(False);
  Result := False;
  while Index < Count do
  begin
    Character := Text[Index];
    if Character = #0 then
      Break;
    if Character = #10 then
    begin
      if (Index + 1 < Count) and (Text[Index + 1] <> #0) then
        Exit(False);
      Break;
    end;
    case Character of
      '0'..'9': Digit := Ord(Character) - Ord('0');
      'a'..'f': Digit := Ord(Character) - Ord('a') + 10;
      'A'..'F': Digit := Ord(Character) - Ord('A') + 10;
    else
      Exit(False);
    end;
    if Digit >= Base then
      Exit(False);
    Total := Total * Base + Digit;
    if Total > $FFFFFFFF then
      Exit(False);
    Result := True;
    Inc(Index);
  end;
  Value := LongWord(Total);
end;

{ --- Counters ------------------------------------------------------------------- }

function AdjustPmcSlpS0Step(constref Pmc: TPmcState; Value: LongWord): QWord;
begin
  if Pmc.Map = @AdlRegMap then
    Result := QWord(Value) * (QWord(Pmc.Map^.LpmResidencyCounterStepX2) shr 1)
  else
    Result := QWord(Value) * QWord(Pmc.Map^.SlpS0ResidencyCounterStep);
end;

function ReadPmcSlpS0Residency(var Device: TPmcDevice): QWord;
begin
  Result := AdjustPmcSlpS0Step(Device.Pmcs[PmcIndexMain],
    ReadPmcRegister(Device, PmcIndexMain, Device.Pmcs[PmcIndexMain].Map^.SlpS0Offset));
end;

function PmcCheckReadLockBit(var Device: TPmcDevice): Boolean;
var
  Map: PPmcRegisterMap;
begin
  Map := Device.Pmcs[PmcIndexMain].Map;
  Result := (ReadPmcRegister(Device, PmcIndexMain, Map^.PmConfigurationOffset) and
    (LongWord(1) shl Map^.PmReadDisableBit)) <> 0;
end;

function PmcMaximumHardwareSleep(var Device: TPmcDevice): QWord;
begin
  Result := QWord(SlpS0ResidencyCounterMask) * AdjustPmcSlpS0Step(Device.Pmcs[PmcIndexMain], 1);
end;

{ --- LTR -------------------------------------------------------------------------- }

function ConvertPmcLtrScale(Scale: LongWord): LongWord;
begin
  { 0 to 5 per the PCIe LTR ECN; 6 and 7 are invalid. }
  if Scale > 5 then
    Exit(0);
  Result := LongWord(1) shl (5 * Scale);
end;

procedure DecodePmcLtr(Raw: LongWord; out NonSnoop, Snoop: QWord);
var
  SnoopLtr: Word;
  NonSnoopLtr: Word;
begin
  NonSnoop := 0;
  Snoop := 0;
  SnoopLtr := Raw and not MtpmcMask;
  NonSnoopLtr := (Raw shr 16) and not MtpmcMask;
  if (Raw and LtrRequirementNonSnoop) <> 0 then
    NonSnoop := QWord(NonSnoopLtr and LtrDecodedValueMask) *
      ConvertPmcLtrScale((NonSnoopLtr shr LtrDecodedScaleShift) and LtrDecodedScaleMask);
  if (Raw and LtrRequirementSnoop) <> 0 then
    Snoop := QWord(SnoopLtr and LtrDecodedValueMask) *
      ConvertPmcLtrScale((SnoopLtr shr LtrDecodedScaleShift) and LtrDecodedScaleMask);
end;

function SendPmcLtrIgnore(var Device: TPmcDevice; Value: LongWord; Ignore: Boolean): LongInt;
var
  Index: LongInt;
  LtrIndex: Int64;
  Map: PPmcRegisterMap;
  Register_: LongWord;
begin
  LtrIndex := Value;
  Index := 0;
  Map := nil;
  { The index given counts ltr_show's lines over every PMC, with each
    PMC's CURRENT_PLATFORM and AGGREGATED_SYSTEM. }
  while (Index < MaximumPmcCount) and (LtrIndex >= 0) do
  begin
    if Device.Pmcs[Index].Present then
    begin
      Map := Device.Pmcs[Index].Map;
      if LtrIndex <= Map^.LtrIgnoreMaximum then
        Break;
      LtrIndex := LtrIndex - (Int64(Map^.LtrIgnoreMaximum) + 2) - 1;
    end;
    Inc(Index);
  end;
  if (Index >= MaximumPmcCount) or (LtrIndex < 0) or (Map = nil) then
    Exit(PmcErrorInvalid);
  Register_ := ReadPmcRegister(Device, Index, Map^.LtrIgnoreOffset);
  if Ignore then
    Register_ := Register_ or (LongWord(1) shl LtrIndex)
  else
    Register_ := Register_ and not (LongWord(1) shl LtrIndex);
  WritePmcRegister(Device, Index, Map^.LtrIgnoreOffset, Register_);
  Result := 0;
end;

function LowBits(Highest: LongWord): LongWord;
begin
  if Highest >= 31 then
    Result := $FFFFFFFF
  else
    Result := (LongWord(1) shl (Highest + 1)) - 1;
end;

procedure PmcLtrIgnoreAll(var Device: TPmcDevice);
var
  Index: LongInt;
  Map: PPmcRegisterMap;
begin
  for Index := 0 to MaximumPmcCount - 1 do
  begin
    if not Device.Pmcs[Index].Present then
      Continue;
    Map := Device.Pmcs[Index].Map;
    Device.Pmcs[Index].LtrIgnoreSaved := ReadPmcRegister(Device, Index, Map^.LtrIgnoreOffset);
    WritePmcRegister(Device, Index, Map^.LtrIgnoreOffset,
      Device.Pmcs[Index].LtrIgnoreSaved or LowBits(Map^.LtrIgnoreMaximum));
  end;
  { Ignoring the ME keeps Alder Lake PCHs out of the deeper substates. }
  SendPmcLtrIgnore(Device, MeLtrIndex, False);
end;

procedure PmcLtrRestoreAll(var Device: TPmcDevice);
var
  Index: LongInt;
begin
  for Index := 0 to MaximumPmcCount - 1 do
    if Device.Pmcs[Index].Present then
      WritePmcRegister(Device, Index, Device.Pmcs[Index].Map^.LtrIgnoreOffset, Device.Pmcs[Index].LtrIgnoreSaved);
end;

{ --- Low power modes -------------------------------------------------------------- }

function VerifyPmcPriority(Priority: LongWord; out Order: array of Byte): Boolean;
var
  Index: LongInt;
  Other: LongInt;
  Level: LongWord;
begin
  for Index := 0 to High(Order) do
    Order[Index] := 0;
  if Priority = 0 then
    Exit(False);
  { Each nibble is one mode's priority level. }
  for Index := 0 to LpmMaximumModeCount - 1 do
  begin
    Level := Priority and $F;
    if Level >= LpmMaximumModeCount then
      Exit(False);
    Order[Index] := Level;
    Priority := Priority shr 4;
  end;
  for Index := 0 to LpmMaximumModeCount - 2 do
    for Other := Index + 1 to LpmMaximumModeCount - 1 do
      if Order[Index] = Order[Other] then
        Exit(False);
  Result := True;
end;

function PopulationCount(Value: LongWord): Byte;
begin
  Result := 0;
  while Value <> 0 do
  begin
    Inc(Result, Value and 1);
    Value := Value shr 1;
  end;
end;

procedure GetOneLowPowerModes(var Device: TPmcDevice; Index: LongInt);
const
  DefaultPriority: array[0..LpmMaximumModeCount - 1] of Byte = (7, 6, 2, 5, 4, 1, 3, 0);
var
  PriorityOrder: array[0..LpmMaximumModeCount - 1] of Byte;
  ModeOrder: array[0..LpmMaximumModeCount - 1] of Byte;
  Map: PPmcRegisterMap;
  Enabled: LongWord;
  Mode: LongInt;
  Priority: LongInt;
  Count: LongInt;
begin
  Map := Device.Pmcs[Index].Map;
  if Map^.LpmMapCount = 0 then
    Exit;
  PriorityOrder := DefaultPriority;
  Enabled := ReadPmcRegister(Device, Index, Map^.LpmEnableOffset);
  { On Meteor Lake bit 31 is an enable bit, not a mode. }
  Device.Pmcs[Index].LpmModeCount := PopulationCount(Enabled and $FF);
  if VerifyPmcPriority(ReadPmcRegister(Device, Index, Map^.LpmPriorityOffset), ModeOrder) then
    for Mode := 0 to LpmMaximumModeCount - 1 do
      PriorityOrder[ModeOrder[Mode]] := Mode;
  Count := 0;
  for Priority := LpmMaximumModeCount - 1 downto 0 do
  begin
    Mode := PriorityOrder[Priority];
    if (Enabled and (LongWord(1) shl Mode)) = 0 then
      Continue;
    Device.Pmcs[Index].LpmEnabledModes[Count] := Mode;
    Inc(Count);
  end;
end;

procedure GetPmcLowPowerModes(var Device: TPmcDevice);
var
  Index: LongInt;
begin
  for Index := 0 to MaximumPmcCount - 1 do
    if Device.Pmcs[Index].Present then
      GetOneLowPowerModes(Device, Index);
end;

function SetPmcEtr3(var Device: TPmcDevice): LongInt;
var
  Map: PPmcRegisterMap;
  Register_: LongWord;
begin
  Map := Device.Pmcs[PmcIndexMain].Map;
  if Map^.Etr3Offset = 0 then
    Exit(PmcErrorUnsupported);
  Register_ := ReadPmcRegister(Device, PmcIndexMain, Map^.Etr3Offset);
  if (Register_ and Etr3Cf9Lock) <> 0 then
    Exit(PmcErrorAccess);
  WritePmcRegister(Device, PmcIndexMain, Map^.Etr3Offset, Register_ or Etr3Cf9GlobalReset);
  if (ReadPmcRegister(Device, PmcIndexMain, Map^.Etr3Offset) and Etr3Cf9GlobalReset) = 0 then
    Exit(PmcErrorIo);
  Result := 0;
end;

function TakePmcTigerLakeRequirements(var Device: TPmcDevice; Buffer: PByte; Length: LongWord): Boolean;
var
  Wanted: LongWord;
  Index: LongInt;
begin
  Wanted := LpmMaximumModeCount * LongWord(Device.Pmcs[PmcIndexMain].Map^.LpmMapCount) * 4;
  Result := (Buffer <> nil) and (Length = Wanted) and (Wanted div 4 <= PmcRequirementCapacity);
  if not Result then
    Exit;
  for Index := 0 to LongInt(Wanted div 4) - 1 do
    Device.Pmcs[PmcIndexMain].Requirements[Index] := PLongWord(Buffer)[Index];
  Device.Pmcs[PmcIndexMain].HasRequirements := True;
end;

function FindLpitResidencyAddress(Table: PByte; Length: LongWord): QWord;
const
  HeaderBytes = 36;
  NativeBytes = 56;
  SystemMemory = 0;
var
  Offset: LongWord;
  EntryLength: LongWord;
begin
  Result := 0;
  if (Table = nil) or (Length < HeaderBytes) then
    Exit;
  Offset := HeaderBytes;
  while Offset + NativeBytes <= Length do
  begin
    EntryLength := PLongWord(Table + Offset + 4)^;
    { type 0 (native C-state), flags 0 (enabled) }
    if (PLongWord(Table + Offset)^ = 0) and (PLongWord(Table + Offset + 12)^ = 0) and
       (Table[Offset + 36] = SystemMemory) and (PQWord(Table + Offset + 40)^ <> 0) then
      Exit(PQWord(Table + Offset + 40)^);
    if EntryLength = 0 then
      Exit;
    Offset := Offset + EntryLength;
  end;
end;

{ --- Views ------------------------------------------------------------------------ }

procedure AddPmcPrefix(var View: TViewText; Pmc: LongInt);
begin
  AddViewText(View, 'PMC');
  AddViewDecimal(View, Pmc);
  AddViewText(View, ':');
end;

procedure ViewPmcSlpS0Residency(var Device: TPmcDevice; var View: TViewText);
begin
  AddViewDecimal(View, ReadPmcSlpS0Residency(Device));
  AddViewCharacter(View, #10);
end;

procedure ViewPmcPsonResidency(var Device: TPmcDevice; var View: TViewText);
var
  Map: PPmcRegisterMap;
begin
  Map := Device.Pmcs[PmcIndexMain].Map;
  AddViewDecimal(View, QWord(ReadPmcRegister(Device, PmcIndexMain, Map^.PsonResidencyOffset)) *
    Map^.PsonResidencyCounterStep);
  AddViewCharacter(View, #10);
end;

procedure ViewPmcPpfear(var Device: TPmcDevice; var View: TViewText);
var
  Pmc: LongInt;
  Map: PPmcRegisterMap;
  Registers: array[0..PpfearMaximumEntries - 1] of Byte;
  Index: LongInt;
  MapIndex: LongInt;
  Ip: LongInt;
  Entry: PPmcBitMap;
begin
  for Pmc := 0 to MaximumPmcCount - 1 do
  begin
    if not Device.Pmcs[Pmc].Present then
      Continue;
    Map := Device.Pmcs[Pmc].Map;
    if Map^.PfearStatus = nil then
      Continue;
    Index := 0;
    while (Index < Map^.PpfearBuckets) and (Index < PpfearMaximumEntries) do
    begin
      Registers[Index] := ReadByte(Device, Pmc, Map^.Ppfear0Offset + LongWord(Index));
      Inc(Index);
    end;
    Ip := 0;
    MapIndex := 0;
    while Map^.PfearStatus[MapIndex] <> nil do
    begin
      Index := 0;
      Entry := Map^.PfearStatus[MapIndex];
      while (Entry[Index].Name <> nil) and (Index < Map^.PpfearBuckets * 8) do
      begin
        AddPmcPrefix(View, Pmc);
        AddViewText(View, 'PCH IP: ');
        AddViewDecimalLeft(View, Ip, 2);
        AddViewText(View, ' - ');
        AddViewLeft(View, Entry[Index].Name, 32);
        AddViewText(View, #9'State: ');
        if (Entry[Index].Mask and Registers[Index div 8]) <> 0 then
          AddViewLine(View, 'Off')
        else
          AddViewLine(View, 'On');
        Inc(Ip);
        Inc(Index);
      end;
      Inc(MapIndex);
    end;
  end;
end;

{ pmc_core_send_msg: False when the link stays busy (-EBUSY). }
function SendXramMessage(var Device: TPmcDevice; Address: LongWord): Boolean;
var
  Tries: LongInt;
begin
  Tries := MessageRetries;
  while Tries > 0 do
  begin
    if (ReadPmcRegister(Device, PmcIndexMain, SptPmcPmStatusOffset) and
        (LongWord(1) shl SptPmcMessageFullStatusBit)) = 0 then
      Break;
    SleepMilliseconds(Device, 5);
    Dec(Tries);
  end;
  if (Tries <= 0) and ((ReadPmcRegister(Device, PmcIndexMain, SptPmcPmStatusOffset) and
      (LongWord(1) shl SptPmcMessageFullStatusBit)) <> 0) then
    Exit(False);
  WritePmcRegister(Device, PmcIndexMain, SptPmcMtpmcOffset, (Address and MtpmcMask) or (LongWord(1) shl 1));
  Result := True;
end;

procedure AddGated(var View: TViewText; Name: PChar; Active: Boolean; OnText, OffText: PChar);
begin
  AddViewLeft(View, Name, 32);
  AddViewText(View, #9'State: ');
  if Active then
    AddViewLine(View, OnText)
  else
    AddViewLine(View, OffText);
end;

procedure ViewPmcMphy(var Device: TPmcDevice; var View: TViewText);
var
  Map: PPmcBitMap;
  Low: LongWord;
  High_: LongWord;
  Index: LongInt;
begin
  Map := Device.Pmcs[PmcIndexMain].Map^.MphyStatus;
  if Device.XramReadBit then
  begin
    AddViewText(View, ReadDeniedText);
    Exit;
  end;
  if not SendXramMessage(Device, LongWord(SptPmcMphyCoreStatus0) shl 16) then
    Exit;
  SleepMilliseconds(Device, 10);
  Low := ReadPmcRegister(Device, PmcIndexMain, SptPmcMfpmcOffset);
  if not SendXramMessage(Device, LongWord(SptPmcMphyCoreStatus1) shl 16) then
    Exit;
  SleepMilliseconds(Device, 10);
  High_ := ReadPmcRegister(Device, PmcIndexMain, SptPmcMfpmcOffset);
  Index := 0;
  while (Index < 8) and (Map[Index].Name <> nil) do
  begin
    AddGated(View, Map[Index].Name, (Map[Index].Mask and Low) <> 0, 'Not power gated', 'Power gated');
    Inc(Index);
  end;
  Index := 8;
  while Map[Index].Name <> nil do
  begin
    AddGated(View, Map[Index].Name, (Map[Index].Mask and High_) <> 0, 'Not power gated', 'Power gated');
    Inc(Index);
  end;
end;

procedure ViewPmcPll(var Device: TPmcDevice; var View: TViewText);
var
  Map: PPmcBitMap;
  Value: LongWord;
  Index: LongInt;
begin
  Map := Device.Pmcs[PmcIndexMain].Map^.PllStatus;
  if Device.XramReadBit then
  begin
    AddViewText(View, ReadDeniedText);
    Exit;
  end;
  if not SendXramMessage(Device, LongWord(SptPmcMphyCommonStatus0) shl 16) then
    Exit;
  { The PMC's MTPMC to MFPMC latency is about 10 ms. }
  SleepMilliseconds(Device, 10);
  Value := ReadPmcRegister(Device, PmcIndexMain, SptPmcMfpmcOffset);
  Index := 0;
  while Map[Index].Name <> nil do
  begin
    AddGated(View, Map[Index].Name, (Map[Index].Mask and Value) <> 0, 'Active', 'Idle');
    Inc(Index);
  end;
end;

procedure ViewPmcLtr(var Device: TPmcDevice; var View: TViewText);
var
  Pmc: LongInt;
  Map: PPmcRegisterMap;
  Entry: PPmcBitMap;
  Index: LongInt;
  LtrIndex: LongInt;
  Ignored: LongWord;
  Raw: LongWord;
  NonSnoop: QWord;
  Snoop: QWord;
begin
  LtrIndex := 0;
  for Pmc := 0 to MaximumPmcCount - 1 do
  begin
    if not Device.Pmcs[Pmc].Present then
      Continue;
    Map := Device.Pmcs[Pmc].Map;
    Ignored := ReadPmcRegister(Device, Pmc, Map^.LtrIgnoreOffset);
    Entry := Map^.LtrShowStatus;
    Index := 0;
    while Entry[Index].Name <> nil do
    begin
      Raw := ReadPmcRegister(Device, Pmc, Entry[Index].Mask);
      DecodePmcLtr(Raw, NonSnoop, Snoop);
      AddViewDecimal(View, LtrIndex);
      AddViewCharacter(View, #9);
      AddPmcPrefix(View, Pmc);
      AddViewLeft(View, Entry[Index].Name, 32);
      AddViewText(View, #9'LTR: RAW: 0x');
      AddViewHexLeft(View, Raw, 16);
      AddViewText(View, #9'Non-Snoop(ns): ');
      AddViewDecimalLeft(View, NonSnoop, 16);
      AddViewText(View, #9'Snoop(ns): ');
      AddViewDecimalLeft(View, Snoop, 16);
      AddViewText(View, #9'LTR_IGNORE: ');
      if (LongWord(Index) <= Map^.LtrIgnoreMaximum) and ((Ignored and (LongWord(1) shl Index)) <> 0) then
        AddViewLine(View, '1')
      else
        AddViewLine(View, '0');
      Inc(LtrIndex);
      Inc(Index);
    end;
  end;
end;

{ "PMC%d:%-30s %-30d\n" }
procedure AddNamedNumber(var View: TViewText; Pmc: LongInt; Name: PChar; Value: QWord);
begin
  AddPmcPrefix(View, Pmc);
  AddViewLeft(View, Name, 30);
  AddViewCharacter(View, ' ');
  AddViewDecimalLeft(View, Value, 30);
  AddViewCharacter(View, #10);
end;

procedure ViewPmcS0ixBlocker(var Device: TPmcDevice; var View: TViewText);
var
  Pmc: LongInt;
  Map: PPmcRegisterMap;
  MapIndex: LongInt;
  Entry: PPmcBitMap;
  Offset: LongWord;
begin
  for Pmc := 0 to MaximumPmcCount - 1 do
  begin
    if not Device.Pmcs[Pmc].Present then
      Continue;
    Map := Device.Pmcs[Pmc].Map;
    if Map^.S0ixBlockerMaps = nil then
      Continue;
    Offset := Map^.S0ixBlockerOffset;
    for MapIndex := 0 to MapLength(Map^.S0ixBlockerMaps) - 1 do
    begin
      Entry := Map^.S0ixBlockerMaps[MapIndex];
      while Entry^.Name <> nil do
      begin
        if Entry^.Block <> 0 then
        begin
          AddNamedNumber(View, Pmc, Entry^.Name, ReadPmcRegister(Device, Pmc, Offset));
          Offset := Offset + LongWord(Entry^.Block) * S0ixBlockSize;
        end;
        Inc(Entry);
      end;
    end;
  end;
end;

procedure ViewPmcPackageCState(var Device: TPmcDevice; var View: TViewText);
var
  Map: PPmcBitMap;
  Index: LongInt;
  Count: QWord;
begin
  Map := Device.Pmcs[PmcIndexMain].Map^.MsrStatus;
  if (Map = nil) or (Device.TscKilohertz = 0) then
    Exit;
  Index := 0;
  while Map[Index].Name <> nil do
  begin
    if ReadMsr(Device, Map[Index].Mask, Count) then
    begin
      Count := (Count * 1000) div Device.TscKilohertz;
      AddViewLeft(View, Map[Index].Name, 8);
      AddViewText(View, ' : ');
      AddViewDecimal(View, Count);
      AddViewCharacter(View, #10);
    end;
    Inc(Index);
  end;
end;

{ pmc_core_slps0_display, into View (the debugfs file and the log). }
procedure AddSlpS0Debug(var Device: TPmcDevice; var View: TViewText);
var
  Maps: PPPmcBitMap;
  Entry: PPmcBitMap;
  Offset: LongWord;
  Data: LongWord;
begin
  Maps := Device.Pmcs[PmcIndexMain].Map^.SlpS0DebugMaps;
  Offset := Device.Pmcs[PmcIndexMain].Map^.SlpS0DebugOffset;
  while Maps^ <> nil do
  begin
    Entry := Maps^;
    Data := ReadPmcRegister(Device, PmcIndexMain, Offset);
    Offset := Offset + 4;
    while Entry^.Name <> nil do
    begin
      AddViewText(View, 'SLP_S0_DBG: ');
      AddViewLeft(View, Entry^.Name, 32);
      AddViewText(View, #9'State: ');
      if (Data and Entry^.Mask) <> 0 then
        AddViewLine(View, 'Yes')
      else
        AddViewLine(View, 'No');
      Inc(Entry);
    end;
    Inc(Maps);
  end;
end;

procedure LatchSlpS0Debug(var Device: TPmcDevice; Reset: Boolean);
var
  Map: PPmcRegisterMap;
  Value: LongWord;
begin
  Map := Device.Pmcs[PmcIndexMain].Map;
  if not Reset and not Device.SlpS0DebugLatch then
    Exit;
  Value := ReadPmcRegister(Device, PmcIndexMain, Map^.SlpS0DebugOffset);
  if Reset then
    Value := Value and not CnpPmcLatchSlpS0Events
  else
    Value := Value or CnpPmcLatchSlpS0Events;
  WritePmcRegister(Device, PmcIndexMain, Map^.SlpS0DebugOffset, Value);
  Device.SlpS0DebugLatch := False;
end;

procedure ViewPmcSlpS0Debug(var Device: TPmcDevice; var View: TViewText);
begin
  LatchSlpS0Debug(Device, False);
  AddSlpS0Debug(Device, View);
  LatchSlpS0Debug(Device, True);
end;

procedure ViewPmcSlpS0DebugLatch(var Device: TPmcDevice; var View: TViewText);
begin
  if Device.SlpS0DebugLatch then
    AddViewLine(View, 'Y')
  else
    AddViewLine(View, 'N');
end;

procedure ViewPmcSubstateResidencies(var Device: TPmcDevice; var View: TViewText);
var
  Pmc: LongInt;
  Map: PPmcRegisterMap;
  Index: LongInt;
  Mode: Byte;
  Residency: QWord;
begin
  for Pmc := 0 to MaximumPmcCount - 1 do
  begin
    if not Device.Pmcs[Pmc].Present then
      Continue;
    Map := Device.Pmcs[Pmc].Map;
    AddViewText(View, 'pmc');
    AddViewDecimal(View, Pmc);
    AddViewCharacter(View, ' ');
    AddViewRight(View, 'Substate', 10);
    AddViewCharacter(View, ' ');
    AddViewRight(View, 'Residency', 15);
    AddViewCharacter(View, #10);
    for Index := 0 to Device.Pmcs[Pmc].LpmModeCount - 1 do
    begin
      Mode := Device.Pmcs[Pmc].LpmEnabledModes[Index];
      Residency := (QWord(Map^.LpmResidencyCounterStepX2) *
        ReadPmcRegister(Device, Pmc, Map^.LpmResidencyOffset + 4 * LongWord(Mode))) shr 1;
      AddViewRight(View, PmcLpmModes[Mode], 15);
      AddViewCharacter(View, ' ');
      AddViewDecimalRight(View, Residency, 15);
      AddViewCharacter(View, #10);
    end;
  end;
end;

{ pmc_core_lpm_display. }
procedure AddLpmDisplay(var Device: TPmcDevice; var View: TViewText; Pmc: LongInt; Offset: LongWord;
  Kind: PChar; Maps: PPPmcBitMap);
var
  Count: LongInt;
  Index: LongInt;
  Bit: LongInt;
  Value: LongWord;
  Values: array[0..31] of LongWord;
begin
  Count := MapLength(Maps);
  if Count > Length(Values) then
    Count := Length(Values);
  for Index := 0 to Count - 1 do
  begin
    Values[Index] := ReadPmcRegister(Device, Pmc, Offset);
    Offset := Offset + 4;
  end;
  for Index := 0 to Count - 1 do
  begin
    Value := Values[Index];
    AddViewText(View, #10'PMC');
    AddViewDecimal(View, Pmc);
    AddViewText(View, ':LPM_');
    AddViewText(View, Kind);
    AddViewCharacter(View, '_');
    AddViewDecimal(View, Index);
    AddViewText(View, ':'#9'0x');
    AddViewHex(View, Value);
    AddViewCharacter(View, #10);
    Bit := 0;
    while (Maps[Index][Bit].Name <> nil) and (Bit < 32) do
    begin
      AddPmcPrefix(View, Pmc);
      AddViewLeft(View, Maps[Index][Bit].Name, 30);
      AddViewCharacter(View, ' ');
      if (Value and Maps[Index][Bit].Mask) <> 0 then
        AddViewLeft(View, '1', 30)
      else
        AddViewLeft(View, '0', 30);
      AddViewCharacter(View, #10);
      Inc(Bit);
    end;
  end;
end;

procedure ViewSubstateRegisters(var Device: TPmcDevice; var View: TViewText; Live: Boolean);
var
  Pmc: LongInt;
  Map: PPmcRegisterMap;
begin
  for Pmc := 0 to MaximumPmcCount - 1 do
  begin
    if not Device.Pmcs[Pmc].Present then
      Continue;
    Map := Device.Pmcs[Pmc].Map;
    if Map^.LpmStatus = nil then
      Continue;
    if Live then
      AddLpmDisplay(Device, View, Pmc, Map^.LpmLiveStatusOffset, 'LIVE_STATUS', Map^.LpmStatus)
    else
      AddLpmDisplay(Device, View, Pmc, Map^.LpmStatusOffset, 'STATUS', Map^.LpmStatus);
  end;
end;

procedure ViewPmcSubstateStatus(var Device: TPmcDevice; var View: TViewText);
begin
  ViewSubstateRegisters(Device, View, False);
end;

procedure ViewPmcSubstateLiveStatus(var Device: TPmcDevice; var View: TViewText);
begin
  ViewSubstateRegisters(Device, View, True);
end;

procedure ViewPmcLpmLatchMode(var Device: TPmcDevice; var View: TViewText);
var
  Pmc: ^TPmcState;
  Register_: LongWord;
  C10: Boolean;
  Index: LongInt;
  Mode: Byte;
begin
  Pmc := @Device.Pmcs[PmcIndexMain];
  Register_ := ReadPmcRegister(Device, PmcIndexMain, Pmc^.Map^.LpmStatusLatchEnableOffset);
  if (Register_ and LpmStatusLatchMode) <> 0 then
  begin
    AddViewText(View, 'c10');
    C10 := False;
  end
  else
  begin
    AddViewText(View, '[c10]');
    C10 := True;
  end;
  for Index := 0 to Pmc^.LpmModeCount - 1 do
  begin
    Mode := Pmc^.LpmEnabledModes[Index];
    if ((Register_ and (LongWord(1) shl Mode)) <> 0) and not C10 then
    begin
      AddViewText(View, ' [');
      AddViewText(View, PmcLpmModes[Mode]);
      AddViewText(View, ']');
    end
    else
    begin
      AddViewCharacter(View, ' ');
      AddViewText(View, PmcLpmModes[Mode]);
    end;
  end;
  AddViewText(View, ' clear'#10);
end;

{ pmc_core_substate_req_header_show; Status: HEADER_STATUS. }
procedure AddRequirementHeader(var Device: TPmcDevice; var View: TViewText; Pmc: LongInt; Status: Boolean);
var
  Index: LongInt;
begin
  AddViewRight(View, 'Element', 40);
  AddViewText(View, ' |');
  for Index := 0 to Device.Pmcs[Pmc].LpmModeCount - 1 do
  begin
    AddViewCharacter(View, ' ');
    AddViewRight(View, PmcLpmModes[Device.Pmcs[Pmc].LpmEnabledModes[Index]], 9);
    AddViewText(View, ' |');
  end;
  if Status then
  begin
    AddViewCharacter(View, ' ');
    AddViewRight(View, 'Status', 9);
    AddViewText(View, ' | ');
    AddViewRight(View, 'Live Status', 11);
    AddViewText(View, ' |'#10);
  end
  else
  begin
    AddViewCharacter(View, ' ');
    AddViewRight(View, 'Value', 9);
    AddViewText(View, ' |'#10);
  end;
end;

procedure AddRequirementCell(var View: TViewText; Text: PChar; Width: LongWord);
begin
  AddViewCharacter(View, ' ');
  AddViewRight(View, Text, Width);
  AddViewText(View, ' |');
end;

procedure AddElementName(var View: TViewText; Pmc: LongInt; Name: PChar);
begin
  AddViewText(View, 'pmc');
  AddViewDecimal(View, Pmc);
  AddViewText(View, ': ');
  AddViewRight(View, Name, 34);
  AddViewText(View, ' |');
end;

procedure ViewPmcSubstateRequirements(var Device: TPmcDevice; var View: TViewText);
var
  Pmc: LongInt;
  Map: PPmcRegisterMap;
  MapCount: LongInt;
  MapIndex: LongInt;
  ModeIndex: LongInt;
  Mode: Byte;
  RequiredMask: LongWord;
  Status: LongWord;
  LiveStatus: LongWord;
  Entry: PPmcBitMap;
  Bit: LongInt;
  Mask: LongWord;
begin
  for Pmc := 0 to MaximumPmcCount - 1 do
  begin
    if not Device.Pmcs[Pmc].Present or not Device.Pmcs[Pmc].HasRequirements then
      Continue;
    Map := Device.Pmcs[Pmc].Map;
    MapCount := Map^.LpmMapCount;
    AddRequirementHeader(Device, View, Pmc, True);
    for MapIndex := 0 to MapCount - 1 do
    begin
      RequiredMask := 0;
      for ModeIndex := 0 to Device.Pmcs[Pmc].LpmModeCount - 1 do
      begin
        Mode := Device.Pmcs[Pmc].LpmEnabledModes[ModeIndex];
        RequiredMask := RequiredMask or Device.Pmcs[Pmc].Requirements[MapIndex + Mode * MapCount];
      end;
      Status := ReadPmcRegister(Device, Pmc, Map^.LpmStatusOffset + LongWord(MapIndex) * 4);
      LiveStatus := ReadPmcRegister(Device, Pmc, Map^.LpmLiveStatusOffset + LongWord(MapIndex) * 4);
      Entry := Map^.LpmStatus[MapIndex];
      Bit := 0;
      while (Entry[Bit].Name <> nil) and (Bit < 32) do
      begin
        Mask := Entry[Bit].Mask;
        if (Mask and RequiredMask) = 0 then
        begin
          Inc(Bit);
          Continue;
        end;
        AddElementName(View, Pmc, Entry[Bit].Name);
        for ModeIndex := 0 to Device.Pmcs[Pmc].LpmModeCount - 1 do
        begin
          Mode := Device.Pmcs[Pmc].LpmEnabledModes[ModeIndex];
          if (Device.Pmcs[Pmc].Requirements[MapIndex + Mode * MapCount] and Mask) <> 0 then
            AddRequirementCell(View, 'Required', 9)
          else
            AddRequirementCell(View, ' ', 9);
        end;
        if (Status and Mask) <> 0 then
          AddRequirementCell(View, 'Yes', 9)
        else
          AddRequirementCell(View, ' ', 9);
        if (LiveStatus and Mask) <> 0 then
          AddRequirementCell(View, 'Yes', 11)
        else
          AddRequirementCell(View, ' ', 11);
        AddViewCharacter(View, #10);
        Inc(Bit);
      end;
    end;
  end;
end;

procedure ViewPmcSubstateBlockerRequirements(var Device: TPmcDevice; var View: TViewText);
var
  Pmc: LongInt;
  Map: PPmcRegisterMap;
  MapIndex: LongInt;
  ModeIndex: LongInt;
  Entry: PPmcBitMap;
  Offset: LongWord;
  Requirement: LongInt;
  Counter: LongWord;
begin
  for Pmc := 0 to MaximumPmcCount - 1 do
  begin
    if not Device.Pmcs[Pmc].Present or not Device.Pmcs[Pmc].HasRequirements then
      Continue;
    Map := Device.Pmcs[Pmc].Map;
    if Map^.S0ixBlockerMaps = nil then
      Continue;
    Offset := Map^.S0ixBlockerOffset;
    Requirement := 0;
    AddRequirementHeader(Device, View, Pmc, False);
    for MapIndex := 0 to MapLength(Map^.S0ixBlockerMaps) - 1 do
    begin
      Entry := Map^.S0ixBlockerMaps[MapIndex];
      while Entry^.Name <> nil do
      begin
        if Entry^.Block = 0 then
        begin
          Inc(Entry);
          Continue;
        end;
        Counter := ReadPmcRegister(Device, Pmc, Offset);
        AddElementName(View, Pmc, Entry^.Name);
        for ModeIndex := 0 to Device.Pmcs[Pmc].LpmModeCount - 1 do
          if (Requirement < PmcRequirementCapacity) and ((Device.Pmcs[Pmc].Requirements[Requirement] and
              (LongWord(1) shl Device.Pmcs[Pmc].LpmEnabledModes[ModeIndex])) <> 0) then
            AddRequirementCell(View, 'Required', 9)
          else
            AddRequirementCell(View, ' ', 9);
        AddViewCharacter(View, ' ');
        AddViewDecimalRight(View, Counter, 9);
        AddViewText(View, ' |'#10);
        Offset := Offset + LongWord(Entry^.Block) * S0ixBlockSize;
        Inc(Requirement);
        Inc(Entry);
      end;
    end;
  end;
end;

procedure ViewPmcEtr3(var Device: TPmcDevice; var View: TViewText);
var
  Map: PPmcRegisterMap;
begin
  Map := Device.Pmcs[PmcIndexMain].Map;
  if Map^.Etr3Offset = 0 then
    Exit;
  AddViewText(View, '0x');
  AddViewHex(View, ReadPmcRegister(Device, PmcIndexMain, Map^.Etr3Offset) and (Etr3Cf9GlobalReset or Etr3Cf9Lock), 8);
end;

{ --- Writes ----------------------------------------------------------------------- }

function WriteLtr(var Device: TPmcDevice; Text: PChar; Count: LongWord; Ignore: Boolean): LongInt;
var
  Value: LongWord;
begin
  if not ParseNumber(Text, Count, 10, Value) then
    Exit(PmcErrorInvalid);
  Result := SendPmcLtrIgnore(Device, Value, Ignore);
  if Result = 0 then
    Result := Count;
end;

function WritePmcLtrIgnore(var Device: TPmcDevice; Text: PChar; Count: LongWord): LongInt;
begin
  Result := WriteLtr(Device, Text, Count, True);
end;

function WritePmcLtrRestore(var Device: TPmcDevice; Text: PChar; Count: LongWord): LongInt;
begin
  Result := WriteLtr(Device, Text, Count, False);
end;

function WritePmcLpmLatchMode(var Device: TPmcDevice; Text: PChar; Count: LongWord): LongInt;
var
  Pmc: ^TPmcState;
  Buffer: array[0..7] of Char;
  Index: LongInt;
  Mode: LongInt;
  Found: Boolean;
  Register_: LongWord;
begin
  Pmc := @Device.Pmcs[PmcIndexMain];
  if Count > SizeOf(Buffer) - 1 then
    Exit(PmcErrorInvalid);
  for Index := 0 to LongInt(Count) - 1 do
    Buffer[Index] := Text[Index];
  Buffer[Count] := #0;
  { sysfs_match_string over pmc_lpm_modes. }
  Mode := -1;
  Index := 0;
  while PmcLpmModes[Index] <> nil do
  begin
    if SysfsEquals(@Buffer[0], Count, PmcLpmModes[Index]) then
    begin
      Mode := Index;
      Break;
    end;
    Inc(Index);
  end;
  Found := False;
  for Index := 0 to Pmc^.LpmModeCount - 1 do
    if Pmc^.LpmEnabledModes[Index] = Mode then
      Found := True;
  if not Found or (Mode < 0) then
  begin
    if SysfsEquals(@Buffer[0], Count, 'clear') then
    begin
      Register_ := ReadPmcRegister(Device, PmcIndexMain, Pmc^.Map^.Etr3Offset);
      WritePmcRegister(Device, PmcIndexMain, Pmc^.Map^.Etr3Offset, Register_ or Etr3ClearLpmEvents);
      Exit(Count);
    end;
    if SysfsEquals(@Buffer[0], Count, 'c10') then
    begin
      Register_ := ReadPmcRegister(Device, PmcIndexMain, Pmc^.Map^.LpmStatusLatchEnableOffset);
      WritePmcRegister(Device, PmcIndexMain, Pmc^.Map^.LpmStatusLatchEnableOffset,
        Register_ and not LpmStatusLatchMode);
      Exit(Count);
    end;
    Exit(PmcErrorInvalid);
  end;
  { Latch on that mode alone. }
  WritePmcRegister(Device, PmcIndexMain, Pmc^.Map^.LpmStatusLatchEnableOffset,
    LpmStatusLatchMode or (LongWord(1) shl Mode));
  Result := Count;
end;

function WritePmcSlpS0DebugLatch(var Device: TPmcDevice; Text: PChar; Count: LongWord): LongInt;
begin
  { debugfs_create_bool (kstrtobool). }
  if Count = 0 then
    Exit(PmcErrorInvalid);
  case Text[0] of
    'y', 'Y', '1': Device.SlpS0DebugLatch := True;
    'n', 'N', '0': Device.SlpS0DebugLatch := False;
    'o', 'O':
      if Count >= 2 then
        case Text[1] of
          'n', 'N': Device.SlpS0DebugLatch := True;
          'f', 'F': Device.SlpS0DebugLatch := False;
        else
          Exit(PmcErrorInvalid);
        end
      else
        Exit(PmcErrorInvalid);
  else
    Exit(PmcErrorInvalid);
  end;
  Result := Count;
end;

function WritePmcEtr3(var Device: TPmcDevice; Text: PChar; Count: LongWord): LongInt;
var
  Value: LongWord;
begin
  if not ParseNumber(Text, Count, 16, Value) then
    Exit(PmcErrorInvalid);
  { Only the CF9 global reset bit may be written. }
  if Value <> Etr3Cf9GlobalReset then
    Exit(PmcErrorInvalid);
  Result := SetPmcEtr3(Device);
  if Result = 0 then
    Result := Count;
end;

function PmcHasView(var Device: TPmcDevice; Name: PChar; PsonEnabled: Boolean): Boolean;
var
  Map: PPmcRegisterMap;
begin
  Map := Device.Pmcs[PmcIndexMain].Map;
  if TextEquals(Name, 'pch_ip_power_gating_status') then
    Result := Map^.PfearStatus <> nil
  else if TextEquals(Name, 's0ix_blocker') then
    Result := Map^.S0ixBlockerMaps <> nil
  else if TextEquals(Name, 'pll_status') then
    Result := Map^.PllStatus <> nil
  else if TextEquals(Name, 'mphy_core_lanes_power_gating_status') then
    Result := Map^.MphyStatus <> nil
  else if TextEquals(Name, 'slp_s0_debug_status') or TextEquals(Name, 'slp_s0_dbg_latch') then
    Result := Map^.SlpS0DebugMaps <> nil
  else if TextEquals(Name, 'substate_residencies') then
    Result := Map^.LpmEnableOffset <> 0
  else if TextEquals(Name, 'substate_status_registers') or TextEquals(Name, 'substate_live_status_registers') or
    TextEquals(Name, 'lpm_latch_mode') then
    Result := Map^.LpmStatusOffset <> 0
  else if TextEquals(Name, 'substate_requirements') then
    Result := Device.Pmcs[PmcIndexMain].HasRequirements
  else if TextEquals(Name, 'pson_residency_usec') then
    Result := (Map^.PsonResidencyOffset <> 0) and PsonEnabled
  else if TextEquals(Name, 'etr3') then
    Result := Map^.Etr3Offset <> 0
  else
    Result := TextEquals(Name, 'slp_s0_residency_usec') or TextEquals(Name, 'ltr_ignore') or
      TextEquals(Name, 'ltr_restore') or TextEquals(Name, 'ltr_show') or TextEquals(Name, 'package_cstate_show');
end;

{ --- Suspend and resume ----------------------------------------------------------- }

function PmcSuspend(var Device: TPmcDevice; ViaFirmware: Boolean): Boolean;
var
  Index: LongInt;
begin
  { cnl_suspend: the GbE's LTR blocks PC10 with a cable in. }
  if (Device.Info <> nil) and Device.Info^.SuspendCannonLake then
    SendPmcLtrIgnore(Device, CannonLakeGbeLtrIndex, True);
  if Device.LtrIgnoreAllSuspend then
    PmcLtrIgnoreAll(Device);
  Result := True;
  if ViaFirmware then
    Exit;
  for Index := 0 to MsrMapCount - 1 do
    if not ReadMsr(Device, MsrMap[Index].Mask, Device.PackageCResidency[Index]) then
      Exit(False);
  Device.S0ixCounter := ReadPmcSlpS0Residency(Device);
end;

procedure PmcResume(var Device: TPmcDevice; ViaFirmware: Boolean; var Log: TViewText);
var
  Counter: QWord;
  Deepest: QWord;
  Current: QWord;
  Index: LongInt;
  Pmc: LongInt;
  Map: PPmcRegisterMap;
begin
  if Device.LtrIgnoreAllSuspend then
    PmcLtrRestoreAll(Device);
  { cnl_resume. }
  if (Device.Info <> nil) and Device.Info^.SuspendCannonLake then
    SendPmcLtrIgnore(Device, CannonLakeGbeLtrIndex, False);
  Device.LastS0ixKnown := False;
  if ViaFirmware then
    Exit;
  { pmc_core_is_s0ix_failed: pm_report_hw_sleep_time's 32 bits. }
  Counter := ReadPmcSlpS0Residency(Device);
  Device.LastS0ixKnown := True;
  Device.LastS0ixMicroseconds := LongWord(Counter - Device.S0ixCounter);
  Device.LastS0ixFailed := Counter = Device.S0ixCounter;
  if not Device.LastS0ixFailed or not Device.WarnOnS0ixFailures then
    Exit;
  { pmc_core_is_deepest_pkgc_failed. }
  if ReadMsr(Device, MsrMap[MsrMapCount - 1].Mask, Deepest) and
     (Deepest = Device.PackageCResidency[MsrMapCount - 1]) then
  begin
    AddViewText(Log, 'CPU did not enter ');
    AddViewText(Log, MsrMap[MsrMapCount - 1].Name);
    AddViewText(Log, '!!! (');
    AddViewText(Log, MsrMap[MsrMapCount - 1].Name);
    AddViewText(Log, ' cnt=0x');
    AddViewHex(Log, Device.PackageCResidency[MsrMapCount - 1]);
    AddViewText(Log, ')'#10);
    for Index := 0 to MsrMapCount - 1 do
      if ReadMsr(Device, MsrMap[Index].Mask, Current) then
      begin
        AddViewText(Log, 'Prev ');
        AddViewText(Log, MsrMap[Index].Name);
        AddViewText(Log, ' cnt = 0x');
        AddViewHex(Log, Device.PackageCResidency[Index]);
        AddViewText(Log, ', Current ');
        AddViewText(Log, MsrMap[Index].Name);
        AddViewText(Log, ' cnt = 0x');
        AddViewHex(Log, Current);
        AddViewCharacter(Log, #10);
      end;
    Exit;
  end;
  AddViewText(Log, 'CPU did not enter SLP_S0!!! (S0ix cnt=');
  AddViewDecimal(Log, Device.S0ixCounter);
  AddViewText(Log, ')'#10);
  Map := Device.Pmcs[PmcIndexMain].Map;
  if Map^.SlpS0DebugMaps <> nil then
    AddSlpS0Debug(Device, Log);
  { As the reference: each PMC's status maps from the primary's
    offset and maps. }
  for Pmc := 0 to MaximumPmcCount - 1 do
    if Device.Pmcs[Pmc].Present and (Device.Pmcs[Pmc].Map^.LpmStatus <> nil) then
      AddLpmDisplay(Device, Log, Pmc, Map^.LpmStatusOffset, 'STATUS', Map^.LpmStatus);
end;

end.
