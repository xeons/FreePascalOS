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

  The table layouts and their meaning follow Linux's
  drivers/gpu/drm/i915/display/intel_vbt_defs.h and intel_bios.c:

  Copyright 2006-2016 Intel Corporation

  Permission is hereby granted, free of charge, to any person obtaining a
  copy of this software and associated documentation files (the "Software"),
  to deal in the Software without restriction, including without limitation
  the rights to use, copy, modify, merge, publish, distribute, sublicense,
  and/or sell copies of the Software, and to permit persons to whom the
  Software is furnished to do so, subject to the following conditions:

  The above copyright notice and this permission notice (including the next
  paragraph) shall be included in all copies or substantial portions of the
  Software.

  THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
  IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
  FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT.  IN NO EVENT SHALL
  THE AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
  LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING
  FROM, OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS
  IN THE SOFTWARE.
}

{
  The Video BIOS Table (VBT) of an Intel GPU, which the firmware keeps in
  the OpRegion (docs/architecture/intel-graphics.md, "Bring-up order"): a "$VBT" header, a
  "BIOS_DATA_BLOCK" header and blocks of an id byte and a 16-bit size.
  What the driver reads:

    block 2  (general definitions)  the child devices: each output's
             DDI port, kind (eDP, DisplayPort, HDMI), AUX channel, DDC
             pin, Type-C and Thunderbolt
    block 40 (LFP options)          which of the 16 panel entries this
             machine's panel is
    block 27 (eDP)                  the panel's power sequencing delays
    block 43 (LFP backlight)        its PWM frequency and polarity
    block 58 (generic DTD)          its timings

  Every length is checked against the data; a table that does not hold
  together is refused, never read past. Pure: tested on the host.
}
unit Drivers.IntelVbt;

{$mode objfpc}

interface

const
  MaximumVbtChildren = 16;
  NoVbtPanel = -1;
  NoVbtPort = -1;

type
  TIntelVbtChild = record
    Handle: Word;
    DeviceType: Word;
    { The VBT's own port number (DVO_PORT_*), and the DDI port it is
      (port A = 0; Linux's enum port), NoVbtPort if none. }
    DvoPort: Byte;
    Port: LongInt;
    DdcPin: Byte;
    AuxChannel: Byte;
    IsEdp: Boolean;
    IsDisplayPort: Boolean;
    IsHdmi: Boolean;
    IsTypeC: Boolean;
    IsThunderbolt: Boolean;
    LaneReversal: Boolean;
    { The hotplug line is inverted (hpd_invert, BDB 196 on; Broxton and
      Gemini Lake honour it). }
    HotplugInverted: Boolean;
    { The HDMI voltage swing entry (hdmi_level_shifter_value, BDB 158
      on), -1 for the platform's default. }
    HdmiLevelShift: LongInt;
    { The highest DP link rate the board allows (0: no limit), in Linux's
      units (10 kbit/s per lane: 162000 is RBR, 810000 HBR3). }
    MaximumLinkRate: LongWord;
  end;

  { The panel's power sequencing, in 100 microsecond units (Linux's
    struct edp_power_seq). }
  TIntelPanelPowerSequence = record
    Valid: Boolean;
    PowerUpToAux: Word;
    BacklightOnDelay: Word;
    BacklightOffDelay: Word;
    PowerDownDelay: Word;
    PowerCycleDelay: Word;
  end;

  TIntelPanelTimings = record
    Valid: Boolean;
    ClockKilohertz: LongWord;
    HorizontalActive: Word;
    HorizontalBlank: Word;
    HorizontalFrontPorch: Word;
    HorizontalSync: Word;
    VerticalActive: Word;
    VerticalBlank: Word;
    VerticalFrontPorch: Word;
    VerticalSync: Word;
    WidthMillimetres: Word;
    HeightMillimetres: Word;
    PositiveHorizontalSync: Boolean;
    PositiveVerticalSync: Boolean;
  end;

  TIntelBacklight = record
    Valid: Boolean;
    PwmFrequencyHertz: Word;
    ActiveLow: Boolean;
    MinimumBrightness: Byte;
  end;

  TIntelVbt = record
    Valid: Boolean;
    { The BDB version (the blocks' layouts depend on it). }
    Version: Word;
    ChildCount: LongInt;
    Children: array[0..MaximumVbtChildren - 1] of TIntelVbtChild;
    { The panel entry (0..15) or NoVbtPanel. }
    PanelType: LongInt;
    PowerSequence: TIntelPanelPowerSequence;
    { The eDP panel wants the low voltage swing table
      (edp_vswing_preemph's nibble for the panel is 0, BDB 173 on). }
    EdpLowSwing: Boolean;
    Backlight: TIntelBacklight;
    PanelTimings: TIntelPanelTimings;
    { The panel type said "match the EDID's product" (0FFh), which this
      parser does not do: entry 0 is used, as Linux's fallback. }
    PanelTypeFromProductId: Boolean;
  end;

  PIntelVbtChild = ^TIntelVbtChild;

{ Parses the VBT at Data (Size bytes); Vbt.Valid says whether its headers
  hold together. DisplayVersion picks the port numbering (13 moved the
  Type-C ports). }
procedure ParseIntelVbt(Data: PByte; Size: LongWord; DisplayVersion: LongInt; out Vbt: TIntelVbt);
{ Where a "$VBT" header starts in an OpRegion read with its separate VBT
  after it (Io.GraphicsOpRegion), or -1. }
function FindVbtInOpRegion(Data: PByte; Size: LongWord): LongInt;
{ The child whose DDI port is Port, or nil. }
function FindVbtChildOfPort(var Vbt: TIntelVbt; Port: LongInt): PIntelVbtChild;
{ The DVO port's name for the log ("DP-B", "HDMI-A"...). }
function DvoPortName(DvoPort: Byte): PChar;

const
  { DEVICE_TYPE_* bits. }
  VbtDeviceInternalConnector = $1000;
  VbtDeviceNotHdmi = $0800;
  VbtDeviceTmdsDvi = $0010;
  VbtDeviceDisplayPort = $0004;

  { DVO_PORT_* values. }
  DvoPortHdmiA = 0;
  DvoPortHdmiB = 1;
  DvoPortHdmiC = 2;
  DvoPortHdmiD = 3;
  DvoPortDpB = 7;
  DvoPortDpC = 8;
  DvoPortDpD = 9;
  DvoPortDpA = 10;
  DvoPortDpE = 11;
  DvoPortHdmiE = 12;
  DvoPortDpF = 13;
  DvoPortHdmiF = 14;
  DvoPortDpG = 15;
  DvoPortHdmiG = 16;
  DvoPortDpH = 17;
  DvoPortHdmiH = 18;
  DvoPortDpI = 19;
  DvoPortHdmiI = 20;

implementation

uses
  Runtime.Memory;

const
  VbtSignature = '$VBT';
  BdbSignature = 'BIOS_DATA_BLOCK';
  VbtHeaderBytes = 32;
  BdbHeaderBytes = 22;

  BlockGeneralDefinitions = 2;
  BlockEdp = 27;
  BlockLfpOptions = 40;
  BlockLfpBacklight = 43;
  BlockMipiSequence = 53;
  BlockGenericDtd = 58;

  GeneralDefinitionsHeaderBytes = 5;
  { The child device fields this parser reads, and the smallest child
    that has them (BDB 155's 33 bytes; Type-C needs 34). }
  ChildHandle = 0;
  ChildDeviceType = 2;
  ChildDvoPort = 16;
  ChildDdcPin = 19;
  ChildFlags0 = 23;
  ChildHdmiLevelShift = 7;
  { struct bdb_edp: 16 power sequences, color_depth, 16 fast link
    parameters, sdrrs_msa_timing_delay, edp_s3d_feature,
    edp_t3_optimization, then edp_vswing_preemph (64 bits). }
  EdpVswingPreemphasisOffset = 204;
  ChildAuxChannel = 25;
  ChildTypeCFlags = 33;
  ChildMaximumLinkRate = 38;
  ChildMinimumBytes = 26;

  EdpPowerSequenceBytes = 10;
  GenericDtdEntryBytes = 28;
  BacklightEntryMinimumBytes = 6;
  PanelTypes = 16;
  PanelTypeProductId = $FF;

  { Display 12's ports: DVO ports A..I are DDI ports A..I. Display 13
    (Alder Lake-P): DVO D and E are the combo ports D and E, which sit
    after the four Type-C ports (Linux's xelpd_port_mapping). }
  PortA = 0;
  PortB = 1;
  PortC = 2;
  PortD = 3;
  PortTypeC1 = 3;
  PortXelpdD = 7;
  PortXelpdE = 8;

  { The child's DP maximum link rate codes (BDB 216+), as Linux's link
    rates. }
  LinkRates: array[0..7] of LongWord = (810000, 540000, 270000, 162000, 810000, 810000, 810000, 810000);
  LinkRatesBdb230: array[0..7] of LongWord = (0, 162000, 270000, 540000, 810000, 1000000, 1350000, 2000000);

function ReadWord(Data: PByte): Word;
begin
  Result := Word(Data[0]) or (Word(Data[1]) shl 8);
end;

function ReadLongWord(Data: PByte): LongWord;
begin
  Result := LongWord(Data[0]) or (LongWord(Data[1]) shl 8) or (LongWord(Data[2]) shl 16) or
    (LongWord(Data[3]) shl 24);
end;

function ReadQWord(Data: PByte): QWord;
begin
  Result := QWord(ReadLongWord(Data)) or (QWord(ReadLongWord(Data + 4)) shl 32);
end;

function StartsWith(Data: PByte; Text: PChar): Boolean;
var
  Index: LongInt;
begin
  Index := 0;
  while Text[Index] <> #0 do
  begin
    if Data[Index] <> Byte(Text[Index]) then
      Exit(False);
    Inc(Index);
  end;
  Result := True;
end;

function FindVbtInOpRegion(Data: PByte; Size: LongWord): LongInt;
const
  { Mailbox 4 (the VBT of OpRegion 1.x and of most 2.x) and the
    separate VBT Io.GraphicsOpRegion puts after the 8 KiB. }
  Candidates: array[0..1] of LongWord = ($400, $2000);
var
  Index: LongInt;
begin
  for Index := Low(Candidates) to High(Candidates) do
    if (Candidates[Index] + VbtHeaderBytes <= Size) and StartsWith(Data + Candidates[Index], VbtSignature) then
      Exit(Candidates[Index]);
  Result := -1;
end;

function DvoPortToPort(DvoPort: Byte; DisplayVersion: LongInt): LongInt;
begin
  case DvoPort of
    DvoPortHdmiA, DvoPortDpA: Result := PortA;
    DvoPortHdmiB, DvoPortDpB: Result := PortB;
    DvoPortHdmiC, DvoPortDpC: Result := PortC;
    DvoPortHdmiD, DvoPortDpD:
      if DisplayVersion >= 13 then
        Result := PortXelpdD
      else
        Result := PortD;
    DvoPortHdmiE, DvoPortDpE:
      if DisplayVersion >= 13 then
        Result := PortXelpdE
      else
        Result := PortD + 1;
    DvoPortHdmiF, DvoPortDpF:
      if DisplayVersion >= 13 then
        Result := PortTypeC1
      else
        Result := PortD + 2;
    DvoPortHdmiG, DvoPortDpG:
      if DisplayVersion >= 13 then
        Result := PortTypeC1 + 1
      else
        Result := PortD + 3;
    DvoPortHdmiH, DvoPortDpH:
      if DisplayVersion >= 13 then
        Result := PortTypeC1 + 2
      else
        Result := PortD + 4;
    DvoPortHdmiI, DvoPortDpI:
      if DisplayVersion >= 13 then
        Result := PortTypeC1 + 3
      else
        Result := PortD + 5;
  else
    Result := NoVbtPort;
  end;
end;

function DvoPortName(DvoPort: Byte): PChar;
begin
  case DvoPort of
    DvoPortHdmiA: Result := 'HDMI-A';
    DvoPortHdmiB: Result := 'HDMI-B';
    DvoPortHdmiC: Result := 'HDMI-C';
    DvoPortHdmiD: Result := 'HDMI-D';
    DvoPortHdmiE: Result := 'HDMI-E';
    DvoPortHdmiF: Result := 'HDMI-F';
    DvoPortHdmiG: Result := 'HDMI-G';
    DvoPortHdmiH: Result := 'HDMI-H';
    DvoPortHdmiI: Result := 'HDMI-I';
    DvoPortDpA: Result := 'DP-A';
    DvoPortDpB: Result := 'DP-B';
    DvoPortDpC: Result := 'DP-C';
    DvoPortDpD: Result := 'DP-D';
    DvoPortDpE: Result := 'DP-E';
    DvoPortDpF: Result := 'DP-F';
    DvoPortDpG: Result := 'DP-G';
    DvoPortDpH: Result := 'DP-H';
    DvoPortDpI: Result := 'DP-I';
  else
    Result := 'other';
  end;
end;

{ The data of block Id and its size, or nil. Bdb is the BDB header,
  BdbSize the bytes it says it has (checked against the data by the
  caller). }
function FindBlock(Bdb: PByte; BdbSize: LongWord; Id: Byte; out BlockSize: LongWord): PByte;
var
  Index: LongWord;
  CurrentId: Byte;
  CurrentSize: LongWord;
begin
  Result := nil;
  BlockSize := 0;
  Index := ReadWord(Bdb + 18);
  while Index + 3 < BdbSize do
  begin
    CurrentId := Bdb[Index];
    CurrentSize := ReadWord(Bdb + Index + 1);
    if (CurrentId = BlockMipiSequence) and (Index + 8 <= BdbSize) and (Bdb[Index + 3] >= 3) then
      CurrentSize := ReadLongWord(Bdb + Index + 4);
    Index := Index + 3;
    if (CurrentSize > BdbSize) or (Index + CurrentSize > BdbSize) then
      Exit;
    if CurrentId = Id then
    begin
      BlockSize := CurrentSize;
      Exit(Bdb + Index);
    end;
    Index := Index + CurrentSize;
  end;
end;

procedure ParseChild(Child: PByte; ChildSize: LongWord; Version: Word; DisplayVersion: LongInt;
  out Parsed: TIntelVbtChild);
var
  RateCode: LongWord;
begin
  ZeroMemory(@Parsed, SizeOf(Parsed));
  Parsed.Handle := ReadWord(Child + ChildHandle);
  Parsed.DeviceType := ReadWord(Child + ChildDeviceType);
  Parsed.DvoPort := Child[ChildDvoPort];
  Parsed.Port := DvoPortToPort(Parsed.DvoPort, DisplayVersion);
  Parsed.DdcPin := Child[ChildDdcPin];
  Parsed.AuxChannel := Child[ChildAuxChannel];
  Parsed.LaneReversal := (Version >= 184) and ((Child[ChildFlags0] and $02) <> 0);
  Parsed.HotplugInverted := (Version >= 196) and ((Child[ChildFlags0] and $10) <> 0);
  Parsed.HdmiLevelShift := -1;
  if Version >= 158 then
    Parsed.HdmiLevelShift := Child[ChildHdmiLevelShift] and $1F;
  Parsed.IsDisplayPort := (Parsed.DeviceType and VbtDeviceDisplayPort) <> 0;
  Parsed.IsEdp := Parsed.IsDisplayPort and ((Parsed.DeviceType and VbtDeviceInternalConnector) <> 0);
  Parsed.IsHdmi := ((Parsed.DeviceType and VbtDeviceTmdsDvi) <> 0) and
    ((Parsed.DeviceType and VbtDeviceNotHdmi) = 0);
  if (Version >= 195) and (ChildSize > ChildTypeCFlags) then
    Parsed.IsTypeC := (Child[ChildTypeCFlags] and $01) <> 0;
  if (Version >= 209) and (ChildSize > ChildTypeCFlags) then
    Parsed.IsThunderbolt := (Child[ChildTypeCFlags] and $02) <> 0;
  if (Version >= 216) and (ChildSize > ChildMaximumLinkRate) then
  begin
    RateCode := Child[ChildMaximumLinkRate] and $07;
    if Version >= 230 then
      Parsed.MaximumLinkRate := LinkRatesBdb230[RateCode]
    else
      Parsed.MaximumLinkRate := LinkRates[RateCode];
  end;
end;

procedure ParseChildren(var Vbt: TIntelVbt; Block: PByte; BlockSize: LongWord; DisplayVersion: LongInt);
var
  ChildSize: LongWord;
  Offset: LongWord;
  Child: TIntelVbtChild;
begin
  if (Block = nil) or (BlockSize < GeneralDefinitionsHeaderBytes) then
    Exit;
  ChildSize := Block[4];
  if ChildSize < ChildMinimumBytes then
    Exit;
  Offset := GeneralDefinitionsHeaderBytes;
  while (Offset + ChildSize <= BlockSize) and (Vbt.ChildCount < MaximumVbtChildren) do
  begin
    ParseChild(Block + Offset, ChildSize, Vbt.Version, DisplayVersion, Child);
    { Empty slots have no device type. }
    if Child.DeviceType <> 0 then
    begin
      Vbt.Children[Vbt.ChildCount] := Child;
      Inc(Vbt.ChildCount);
    end;
    Offset := Offset + ChildSize;
  end;
end;

procedure ParsePanelType(var Vbt: TIntelVbt; Block: PByte; BlockSize: LongWord);
begin
  Vbt.PanelType := NoVbtPanel;
  if (Block = nil) or (BlockSize < 1) then
    Exit;
  if Block[0] < PanelTypes then
    Vbt.PanelType := Block[0]
  else if Block[0] = PanelTypeProductId then
  begin
    Vbt.PanelTypeFromProductId := True;
    Vbt.PanelType := 0;
  end;
end;

procedure ParsePowerSequence(var Vbt: TIntelVbt; Block: PByte; BlockSize: LongWord);
var
  Entry: PByte;
begin
  if (Block = nil) or (Vbt.PanelType = NoVbtPanel) or
     (LongWord(Vbt.PanelType + 1) * EdpPowerSequenceBytes > BlockSize) then
    Exit;
  Entry := Block + LongWord(Vbt.PanelType) * EdpPowerSequenceBytes;
  Vbt.PowerSequence.PowerUpToAux := ReadWord(Entry);
  Vbt.PowerSequence.BacklightOnDelay := ReadWord(Entry + 2);
  Vbt.PowerSequence.BacklightOffDelay := ReadWord(Entry + 4);
  Vbt.PowerSequence.PowerDownDelay := ReadWord(Entry + 6);
  Vbt.PowerSequence.PowerCycleDelay := ReadWord(Entry + 8);
  Vbt.PowerSequence.Valid := True;
  if (Vbt.Version >= 173) and (EdpVswingPreemphasisOffset + 8 <= BlockSize) then
    Vbt.EdpLowSwing := ((ReadQWord(Block + EdpVswingPreemphasisOffset) shr (LongWord(Vbt.PanelType) * 4)) and $F) = 0;
end;

procedure ParseBacklight(var Vbt: TIntelVbt; Block: PByte; BlockSize: LongWord);
var
  EntrySize: LongWord;
  Entry: PByte;
begin
  if (Block = nil) or (BlockSize < 1) or (Vbt.PanelType = NoVbtPanel) then
    Exit;
  EntrySize := Block[0];
  if (EntrySize < BacklightEntryMinimumBytes) or (1 + LongWord(Vbt.PanelType + 1) * EntrySize > BlockSize) then
    Exit;
  Entry := Block + 1 + LongWord(Vbt.PanelType) * EntrySize;
  Vbt.Backlight.ActiveLow := (Entry[0] and $04) <> 0;
  Vbt.Backlight.PwmFrequencyHertz := ReadWord(Entry + 1);
  Vbt.Backlight.MinimumBrightness := Entry[3];
  Vbt.Backlight.Valid := True;
end;

procedure ParseGenericDtd(var Vbt: TIntelVbt; Block: PByte; BlockSize: LongWord);
var
  EntrySize: LongWord;
  Entry: PByte;
  Timings: ^TIntelPanelTimings;
begin
  if (Block = nil) or (BlockSize < 2) or (Vbt.PanelType = NoVbtPanel) then
    Exit;
  EntrySize := ReadWord(Block);
  if (EntrySize < GenericDtdEntryBytes) or (2 + LongWord(Vbt.PanelType + 1) * EntrySize > BlockSize) then
    Exit;
  Entry := Block + 2 + LongWord(Vbt.PanelType) * EntrySize;
  Timings := @Vbt.PanelTimings;
  Timings^.ClockKilohertz := ReadLongWord(Entry);
  Timings^.HorizontalActive := ReadWord(Entry + 4);
  Timings^.HorizontalBlank := ReadWord(Entry + 6);
  Timings^.HorizontalFrontPorch := ReadWord(Entry + 8);
  Timings^.HorizontalSync := ReadWord(Entry + 10);
  Timings^.VerticalActive := ReadWord(Entry + 12);
  Timings^.VerticalBlank := ReadWord(Entry + 14);
  Timings^.VerticalFrontPorch := ReadWord(Entry + 16);
  Timings^.VerticalSync := ReadWord(Entry + 18);
  Timings^.WidthMillimetres := ReadWord(Entry + 20);
  Timings^.HeightMillimetres := ReadWord(Entry + 22);
  Timings^.PositiveVerticalSync := (Entry[24] and $40) <> 0;
  Timings^.PositiveHorizontalSync := (Entry[24] and $80) <> 0;
  Timings^.Valid := (Timings^.ClockKilohertz <> 0) and (Timings^.HorizontalActive <> 0) and
    (Timings^.VerticalActive <> 0);
end;

procedure ParseIntelVbt(Data: PByte; Size: LongWord; DisplayVersion: LongInt; out Vbt: TIntelVbt);
var
  VbtSize: LongWord;
  BdbOffset: LongWord;
  Bdb: PByte;
  BdbSize: LongWord;
  Block: PByte;
  BlockSize: LongWord;
begin
  ZeroMemory(@Vbt, SizeOf(Vbt));
  Vbt.PanelType := NoVbtPanel;
  if (Data = nil) or (Size < VbtHeaderBytes) or not StartsWith(Data, VbtSignature) then
    Exit;
  VbtSize := ReadWord(Data + 24);
  if VbtSize > Size then
    VbtSize := Size;
  BdbOffset := ReadLongWord(Data + 28);
  if (BdbOffset > VbtSize) or (VbtSize - BdbOffset < BdbHeaderBytes) then
    Exit;
  Bdb := Data + BdbOffset;
  if not StartsWith(Bdb, BdbSignature) then
    Exit;
  Vbt.Version := ReadWord(Bdb + 16);
  BdbSize := ReadWord(Bdb + 20);
  if BdbSize > VbtSize - BdbOffset then
    BdbSize := VbtSize - BdbOffset;
  if ReadWord(Bdb + 18) > BdbSize then
    Exit;
  Vbt.Valid := True;
  Block := FindBlock(Bdb, BdbSize, BlockGeneralDefinitions, BlockSize);
  ParseChildren(Vbt, Block, BlockSize, DisplayVersion);
  Block := FindBlock(Bdb, BdbSize, BlockLfpOptions, BlockSize);
  ParsePanelType(Vbt, Block, BlockSize);
  Block := FindBlock(Bdb, BdbSize, BlockEdp, BlockSize);
  ParsePowerSequence(Vbt, Block, BlockSize);
  Block := FindBlock(Bdb, BdbSize, BlockLfpBacklight, BlockSize);
  ParseBacklight(Vbt, Block, BlockSize);
  if Vbt.Version >= 229 then
  begin
    Block := FindBlock(Bdb, BdbSize, BlockGenericDtd, BlockSize);
    ParseGenericDtd(Vbt, Block, BlockSize);
  end;
end;

function FindVbtChildOfPort(var Vbt: TIntelVbt; Port: LongInt): PIntelVbtChild;
var
  Index: LongInt;
begin
  for Index := 0 to Vbt.ChildCount - 1 do
    if Vbt.Children[Index].Port = Port then
      Exit(@Vbt.Children[Index]);
  Result := nil;
end;

end.
