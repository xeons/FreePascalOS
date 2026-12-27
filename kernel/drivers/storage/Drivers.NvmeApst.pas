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
  NVMe autonomous power state transitions (APST; migration phase 4a,
  docs/architecture/driver-framework-runtime-power.md), as Linux 7.3.7's
  nvme_configure_apst (drivers/nvme/host/core.c) builds the table: the
  controller drops by itself into a non-operational power state after
  an idle time, so a laptop's SSD sleeps between requests without the
  driver suspending it. Linux has no runtime suspend for NVMe; this is
  what it does instead, and all this driver does.

  The table (Set Features 0Ch, 32 entries of 64 bits): walking from the
  deepest state (NPSS) up, a state that is non-operational (flags bit
  1), whose exit latency is within the maximum (default_ps_max_latency_us,
  100000 us) and not the deepest when NO_DEEPEST_PS is quirked, becomes
  the target of the shallower states: with the default tolerances the
  deepest one whose entry plus exit latency is within 100000 us gets
  2000 ms of idle, then the deepest within 15000 us gets 100 ms
  (nvme_apst_get_transition_time: apst_primary_timeout_ms 100,
  apst_primary_latency_tol_us 15000, apst_secondary_timeout_ms 2000,
  apst_secondary_latency_tol_us 100000). Entry: target state << 3,
  idle milliseconds << 8.

  Quirks, from Linux: NO_APST for the Toshiba THNSF5256GPUK and the
  Kioxia KCD6XVUL6T40 (core_quirks), the Samsung 960 EVO (144d:a804) on
  two ASUS boards and every drive on the Lenovo LXKT-ZXEG-N6
  (check_vendor_combination_bug); NO_DEEPEST_PS for the PCI IDs of
  nvme_id_table that carry it, the Samsung Portable SSD X5, and
  144d:a802 on the Dell XPS 15 9550 and Precision 5510.

  Options: nvme.ps-max-latency-us=N (Linux's
  nvme_core.default_ps_max_latency_us; 0 turns APST off).
}
unit Drivers.NvmeApst;

{$mode objfpc}

interface

const
  NvmeMaximumPowerStates = 32;
  { Identify Controller offsets (struct nvme_id_ctrl). }
  NvmeIdentifyVendorOffset = 0;
  NvmeIdentifyModelOffset = 24;
  NvmeIdentifyModelLength = 40;
  NvmeIdentifyPowerStateCountOffset = 263;
  NvmeIdentifyApstSupportOffset = 265;
  NvmeIdentifyPowerStatesOffset = 2048;
  NvmeIdentifyPowerStateBytes = 32;
  { NVME_FEAT_AUTO_PST. }
  NvmeFeatureAutonomousPowerStates = $0C;
  NvmeApstTableBytes = NvmeMaximumPowerStates * 8;

  NvmeQuirkNoApst = $1;
  NvmeQuirkNoDeepestState = $2;

type
  TNvmePowerState = record
    Flags: Byte;
    EntryLatency: LongWord;
    ExitLatency: LongWord;
  end;

  TNvmeApstFacts = record
    { The PCI function's, for the ID quirks. }
    PciVendor: Word;
    PciDevice: Word;
    { Identify's. }
    Vendor: Word;
    Model: array[0..NvmeIdentifyModelLength] of Char;
    PowerStateCount: Byte;
    ApstSupported: Boolean;
    States: array[0..NvmeMaximumPowerStates - 1] of TNvmePowerState;
    Quirks: LongWord;
  end;

  TNvmeApstPlan = record
    { Set Features' dword 11: APST enabled. }
    Enable: Boolean;
    { Nothing to send (no APST, or NPSS out of range). }
    Skip: Boolean;
    Table: array[0..NvmeMaximumPowerStates - 1] of QWord;
    DeepestTarget: LongInt;
    LongestLatency: QWord;
  end;

{ The facts from Identify Controller's data (4096 bytes) and the PCI
  identity; the quirks found (the DMI ones with the board's strings). }
procedure ReadNvmeApstFacts(Identify: PByte; PciVendor, PciDevice: Word; out Facts: TNvmeApstFacts);
{ The table as nvme_configure_apst builds it with MaximumLatency
  (ps_max_latency_us; 0 turns it off). }
procedure PlanNvmeApst(constref Facts: TNvmeApstFacts; MaximumLatency: QWord; out Plan: TNvmeApstPlan);
{ nvme.ps-max-latency-us= or Linux's default. }
function NvmeMaximumLatencyOption: QWord;

implementation

uses
  Abi.SystemCalls,
  Runtime.Text,
  Runtime.Memory,
  Kernel.Options,
  Firmware.SmbiosStrings,
  Firmware.ReportTables;

const
  DefaultMaximumLatencyMicroseconds = 100000;
  PrimaryTimeoutMilliseconds = 100;
  PrimaryLatencyToleranceMicroseconds = 15000;
  SecondaryTimeoutMilliseconds = 2000;
  SecondaryLatencyToleranceMicroseconds = 100000;
  { NVME_PS_FLAGS_NON_OP_STATE. }
  NonOperationalState = $2;
  SmbiosTypeSystem = 1;
  NoIndex = High(LongWord);

type
  TIdQuirk = record
    Vendor: Word;
    Device: Word;
  end;

const
  { nvme_id_table's NVME_QUIRK_NO_DEEPEST_PS entries. }
  NoDeepestStateIds: array[0..9] of TIdQuirk = (
    (Vendor: $8086; Device: $F1A5),  { Intel 600P/P3100 }
    (Vendor: $126F; Device: $1001),  { Silicon Motion generic }
    (Vendor: $126F; Device: $2262),  { Silicon Motion generic }
    (Vendor: $15B7; Device: $5009),  { Sandisk SN550 }
    (Vendor: $1CC1; Device: $8201),  { ADATA SX8200PNP 512GB }
    (Vendor: $2646; Device: $2262),  { KINGSTON SKC2000 }
    (Vendor: $2646; Device: $2263),  { KINGSTON A2000 }
    (Vendor: $1E49; Device: $0021),  { ZHITAI TiPro5000 }
    (Vendor: $1E49; Device: $0041),  { ZHITAI TiPro7000 }
    (Vendor: $025E; Device: $F1AC)); { SOLIDIGM P44 pro }

{ string_matches: the space padded Model is Match, the rest spaces. }
function ModelIs(constref Facts: TNvmeApstFacts; Match: PChar): Boolean;
var
  Index: LongInt;
begin
  Index := 0;
  while Match[Index] <> #0 do
  begin
    if (Index >= NvmeIdentifyModelLength) or (Facts.Model[Index] <> Match[Index]) then
      Exit(False);
    Inc(Index);
  end;
  while Index < NvmeIdentifyModelLength do
  begin
    if Facts.Model[Index] <> ' ' then
      Exit(False);
    Inc(Index);
  end;
  Result := True;
end;

{ dmi_match: the field is Text exactly. }
function SmbiosFieldIs(StructureType: Byte; Offset: Integer; Text: PChar): Boolean;
var
  Header: TAbiSmbiosTables;
  Table: PByte;
  Value: array[0..63] of Char;
begin
  Result := False;
  Table := ReportedSmbiosTable(Header);
  if Table = nil then
    Exit;
  Value[0] := #0;
  if not FindSmbiosString(Table, Header.TableLength, StructureType, Offset, @Value[0], SizeOf(Value)) then
    Exit;
  Result := TextIsEqual(@Value[0], Text);
end;

function BoardVendorIs(Text: PChar): Boolean;
begin
  Result := SmbiosFieldIs(SmbiosTypeBoard, 4, Text);
end;

function BoardNameIs(Text: PChar): Boolean;
begin
  Result := SmbiosFieldIs(SmbiosTypeBoard, 5, Text);
end;

function FindQuirks(constref Facts: TNvmeApstFacts): LongWord;
var
  Index: LongInt;
begin
  Result := 0;
  for Index := Low(NoDeepestStateIds) to High(NoDeepestStateIds) do
    if (NoDeepestStateIds[Index].Vendor = Facts.PciVendor) and (NoDeepestStateIds[Index].Device = Facts.PciDevice) then
      Result := Result or NvmeQuirkNoDeepestState;
  { core_quirks (Identify's vendor and model). }
  if (Facts.Vendor = $1179) and ModelIs(Facts, 'THNSF5256GPUK TOSHIBA') then
    Result := Result or NvmeQuirkNoApst;
  if (Facts.Vendor = $1E0F) and ModelIs(Facts, 'KCD6XVUL6T40') then
    Result := Result or NvmeQuirkNoApst;
  if (Facts.Vendor = $144D) and ModelIs(Facts, 'Samsung Portable SSD X5') then
    Result := Result or NvmeQuirkNoDeepestState;
  { check_vendor_combination_bug. }
  if (Facts.PciVendor = $144D) and (Facts.PciDevice = $A802) then
  begin
    { System vendor and product name: SMBIOS type 1, offsets 4 and 5. }
    if SmbiosFieldIs(SmbiosTypeSystem, 4, 'Dell Inc.') and
       (SmbiosFieldIs(SmbiosTypeSystem, 5, 'XPS 15 9550') or SmbiosFieldIs(SmbiosTypeSystem, 5, 'Precision 5510')) then
      Result := Result or NvmeQuirkNoDeepestState;
  end
  else if (Facts.PciVendor = $144D) and (Facts.PciDevice = $A804) then
  begin
    if BoardVendorIs('ASUSTeK COMPUTER INC.') and (BoardNameIs('PRIME B350M-A') or BoardNameIs('PRIME Z370-A')) then
      Result := Result or NvmeQuirkNoApst;
  end;
  if BoardNameIs('LXKT-ZXEG-N6') then
    Result := Result or NvmeQuirkNoApst;
end;

procedure ReadNvmeApstFacts(Identify: PByte; PciVendor, PciDevice: Word; out Facts: TNvmeApstFacts);
var
  Index: LongInt;
  Entry: PByte;
begin
  Facts.PciVendor := PciVendor;
  Facts.PciDevice := PciDevice;
  Facts.Vendor := PWord(Identify + NvmeIdentifyVendorOffset)^;
  for Index := 0 to NvmeIdentifyModelLength - 1 do
    Facts.Model[Index] := Char(Identify[NvmeIdentifyModelOffset + Index]);
  Facts.Model[NvmeIdentifyModelLength] := #0;
  Facts.PowerStateCount := Identify[NvmeIdentifyPowerStateCountOffset];
  Facts.ApstSupported := Identify[NvmeIdentifyApstSupportOffset] <> 0;
  for Index := 0 to NvmeMaximumPowerStates - 1 do
  begin
    Entry := Identify + NvmeIdentifyPowerStatesOffset + Index * NvmeIdentifyPowerStateBytes;
    Facts.States[Index].Flags := Entry[3];
    Facts.States[Index].EntryLatency := PLongWord(Entry + 4)^;
    Facts.States[Index].ExitLatency := PLongWord(Entry + 8)^;
  end;
  Facts.Quirks := FindQuirks(Facts);
end;

{ nvme_apst_get_transition_time. }
function TransitionTime(TotalLatency: QWord; out Milliseconds: QWord; var LastIndex: LongWord): Boolean;
begin
  Milliseconds := 0;
  if TotalLatency <= PrimaryLatencyToleranceMicroseconds then
  begin
    if LastIndex = 1 then
      Exit(False);
    LastIndex := 1;
    Milliseconds := PrimaryTimeoutMilliseconds;
    Exit(True);
  end;
  if (SecondaryTimeoutMilliseconds <> 0) and (TotalLatency <= SecondaryLatencyToleranceMicroseconds) then
  begin
    if LastIndex <= 2 then
      Exit(False);
    LastIndex := 2;
    Milliseconds := SecondaryTimeoutMilliseconds;
    Exit(True);
  end;
  Result := False;
end;

procedure PlanNvmeApst(constref Facts: TNvmeApstFacts; MaximumLatency: QWord; out Plan: TNvmeApstPlan);
var
  State: LongInt;
  Target: QWord;
  ExitLatency: QWord;
  TotalLatency: QWord;
  Milliseconds: QWord;
  LastIndex: LongWord;
  Enabled: Boolean;
begin
  ZeroMemory(@Plan, SizeOf(Plan));
  Plan.DeepestTarget := -1;
  { No APST, or NPSS invalid: nothing is sent. }
  if not Facts.ApstSupported or (Facts.PowerStateCount > 31) then
  begin
    Plan.Skip := True;
    Exit;
  end;
  { apst_enabled: APSTA unless quirked off. }
  Enabled := (Facts.Quirks and NvmeQuirkNoApst) = 0;
  if not Enabled or (MaximumLatency = 0) then
    Exit;
  Target := 0;
  LastIndex := NoIndex;
  for State := Facts.PowerStateCount downto 0 do
  begin
    if Target <> 0 then
      Plan.Table[State] := Target;
    if (State = Facts.PowerStateCount) and ((Facts.Quirks and NvmeQuirkNoDeepestState) <> 0) then
      Continue;
    if (Facts.States[State].Flags and NonOperationalState) = 0 then
      Continue;
    ExitLatency := Facts.States[State].ExitLatency;
    if ExitLatency > MaximumLatency then
      Continue;
    TotalLatency := ExitLatency + Facts.States[State].EntryLatency;
    if not TransitionTime(TotalLatency, Milliseconds, LastIndex) then
      Continue;
    Target := (QWord(State) shl 3) or (Milliseconds shl 8);
    if Plan.DeepestTarget = -1 then
      Plan.DeepestTarget := State;
    if TotalLatency > Plan.LongestLatency then
      Plan.LongestLatency := TotalLatency;
  end;
  Plan.Enable := True;
end;

function NvmeMaximumLatencyOption: QWord;
begin
  if not GetKernelOptionNumber('nvme.ps-max-latency-us', Result) then
    Result := DefaultMaximumLatencyMicroseconds;
  { min(default_ps_max_latency_us, S32_MAX). }
  if Result > High(LongInt) then
    Result := High(LongInt);
end;

end.
