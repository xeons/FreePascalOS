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
  The VBT parser (Drivers.IntelVbt) against a VBT made here with every
  block it reads, laid out as Linux's intel_vbt_defs.h describes them: an
  Alder Lake-P laptop's eDP panel on port A, HDMI on port B and a Type-C
  DisplayPort with Thunderbolt on TC1, panel type 2. Then every shorter
  cut of it and random bytes, which must parse without reading past the
  data (the test runs with range checks) and never claim more than is
  there; and a real VBT, if one is in tools/IntelGpuTest/data/vbt.bin
  (hwreport saves the machine's as vbt-*.bin).
}
unit VbtTests;

{$mode objfpc}

interface

procedure RunVbtTests;

implementation

uses
  SysUtils,
  Classes,
  Drivers.IntelVbt,
  IntelTestSupport;

const
  ChildBytes = 40;
  RealVbtPath = 'tools/IntelGpuTest/data/vbt.bin';

type
  TVbtBuilder = record
    Data: array of Byte;
    Length: LongInt;
  end;

procedure PutByte(var Builder: TVbtBuilder; Value: Byte);
begin
  if Builder.Length >= System.Length(Builder.Data) then
    SetLength(Builder.Data, System.Length(Builder.Data) * 2 + 256);
  Builder.Data[Builder.Length] := Value;
  Inc(Builder.Length);
end;

procedure PutWord(var Builder: TVbtBuilder; Value: Word);
begin
  PutByte(Builder, Value and $FF);
  PutByte(Builder, Value shr 8);
end;

procedure PutLongWord(var Builder: TVbtBuilder; Value: LongWord);
begin
  PutWord(Builder, Value and $FFFF);
  PutWord(Builder, Value shr 16);
end;

procedure PutText(var Builder: TVbtBuilder; const Text: string; Size: LongInt);
var
  Index: LongInt;
begin
  for Index := 1 to Size do
    if Index <= System.Length(Text) then
      PutByte(Builder, Ord(Text[Index]))
    else
      PutByte(Builder, 0);
end;

procedure SetWord(var Builder: TVbtBuilder; Offset: LongInt; Value: Word);
begin
  Builder.Data[Offset] := Value and $FF;
  Builder.Data[Offset + 1] := Value shr 8;
end;

{ A child device of ChildBytes. }
procedure PutChild(var Builder: TVbtBuilder; Handle, DeviceType: Word; DvoPort, DdcPin, AuxChannel, TypeCFlags,
  LinkRateCode: Byte);
var
  Child: array[0..ChildBytes - 1] of Byte;
  Index: LongInt;
begin
  FillChar(Child, SizeOf(Child), 0);
  Child[0] := Handle and $FF;
  Child[1] := Handle shr 8;
  Child[2] := DeviceType and $FF;
  Child[3] := DeviceType shr 8;
  Child[16] := DvoPort;
  Child[19] := DdcPin;
  Child[23] := 0;
  Child[25] := AuxChannel;
  Child[33] := TypeCFlags;
  Child[38] := LinkRateCode;
  for Index := 0 to ChildBytes - 1 do
    PutByte(Builder, Child[Index]);
end;

{ Starts a block: its id and a size filled in by EndBlock. }
function BeginBlock(var Builder: TVbtBuilder; Id: Byte): LongInt;
begin
  PutByte(Builder, Id);
  Result := Builder.Length;
  PutWord(Builder, 0);
end;

procedure EndBlock(var Builder: TVbtBuilder; SizeOffset: LongInt);
begin
  SetWord(Builder, SizeOffset, Builder.Length - SizeOffset - 2);
end;

procedure BuildVbt(out Builder: TVbtBuilder);
const
  BdbStart = 48;
var
  Block: LongInt;
  Index: LongInt;
begin
  Builder.Length := 0;
  SetLength(Builder.Data, 1024);
  { $VBT header: signature, version, header size, VBT size (later),
    checksum, reserved, BDB offset, the add-in offsets. }
  PutText(Builder, '$VBT ALDERLAKE-P', 20);
  PutWord(Builder, 100);
  PutWord(Builder, BdbStart);
  PutWord(Builder, 0);
  PutByte(Builder, 0);
  PutByte(Builder, 0);
  PutLongWord(Builder, BdbStart);
  for Index := 1 to 4 do
    PutLongWord(Builder, 0);
  while Builder.Length < BdbStart do
    PutByte(Builder, 0);
  { BDB header: signature, version 245, header size, BDB size (later). }
  PutText(Builder, 'BIOS_DATA_BLOCK ', 16);
  PutWord(Builder, 245);
  PutWord(Builder, 22);
  PutWord(Builder, 0);
  { An unknown block first, to be skipped. }
  Block := BeginBlock(Builder, 1);
  for Index := 1 to 7 do
    PutByte(Builder, $AA);
  EndBlock(Builder, Block);
  { General definitions: the children. }
  Block := BeginBlock(Builder, 2);
  PutByte(Builder, 0);
  PutByte(Builder, 0);
  PutByte(Builder, 0);
  PutByte(Builder, 0);
  PutByte(Builder, ChildBytes);
  PutChild(Builder, $0008, $78C6, 10, 0, $40, 0, 0);
  PutChild(Builder, $0200, $60D2, 1, 2, $10, 0, 0);
  PutChild(Builder, $0400, $68C6, 13, 9, $60, $03, 4);
  { An empty slot. }
  PutChild(Builder, 0, 0, 0, 0, 0, 0, 0);
  EndBlock(Builder, Block);
  { LFP options: panel type 2. }
  Block := BeginBlock(Builder, 40);
  PutByte(Builder, 2);
  PutByte(Builder, $FF);
  for Index := 1 to 20 do
    PutByte(Builder, 0);
  EndBlock(Builder, Block);
  { eDP: 16 power sequences, entry 2 the panel's. }
  Block := BeginBlock(Builder, 27);
  for Index := 0 to 15 do
    if Index = 2 then
    begin
      PutWord(Builder, 2000);
      PutWord(Builder, 500);
      PutWord(Builder, 2001);
      PutWord(Builder, 501);
      PutWord(Builder, 5000);
    end
    else
    begin
      PutWord(Builder, 1);
      PutWord(Builder, 1);
      PutWord(Builder, 1);
      PutWord(Builder, 1);
      PutWord(Builder, 1);
    end;
  EndBlock(Builder, Block);
  { LFP backlight: entries of 6 bytes. }
  Block := BeginBlock(Builder, 43);
  PutByte(Builder, 6);
  for Index := 0 to 15 do
  begin
    if Index = 2 then
      PutByte(Builder, $04)
    else
      PutByte(Builder, 0);
    if Index = 2 then
      PutWord(Builder, 200)
    else
      PutWord(Builder, 1000);
    PutByte(Builder, 10);
    PutByte(Builder, 0);
    PutByte(Builder, 0);
  end;
  EndBlock(Builder, Block);
  { Generic DTDs: entries of 28 bytes, entry 2 the panel's 144 Hz mode. }
  Block := BeginBlock(Builder, 58);
  PutWord(Builder, 28);
  for Index := 0 to 15 do
  begin
    if Index = 2 then
      PutLongWord(Builder, 368140)
    else
      PutLongWord(Builder, 0);
    PutWord(Builder, 1920);
    PutWord(Builder, 182);
    PutWord(Builder, 48);
    PutWord(Builder, 32);
    PutWord(Builder, 1080);
    PutWord(Builder, 136);
    PutWord(Builder, 10);
    PutWord(Builder, 5);
    PutWord(Builder, 382);
    PutWord(Builder, 215);
    PutByte(Builder, $80);
    PutByte(Builder, 0);
    PutByte(Builder, 0);
    PutByte(Builder, 0);
  end;
  EndBlock(Builder, Block);
  SetWord(Builder, 24, Builder.Length);
  SetWord(Builder, BdbStart + 20, Builder.Length - BdbStart);
end;

procedure CheckBuiltVbt(const Vbt: TIntelVbt);
begin
  Check(Vbt.Valid, 'the made-up VBT is valid');
  CheckNumber(Vbt.Version, 245, 'its BDB version');
  CheckNumber(Vbt.ChildCount, 3, 'its outputs (the empty slot skipped)');
  Check(Vbt.Children[0].IsEdp and (Vbt.Children[0].Port = 0) and (Vbt.Children[0].AuxChannel = $40),
    'output 1: eDP on port A, AUX A');
  Check(Vbt.Children[1].IsHdmi and not Vbt.Children[1].IsDisplayPort and (Vbt.Children[1].Port = 1) and
    (Vbt.Children[1].DdcPin = 2), 'output 2: HDMI on port B, DDC pin 2');
  Check(Vbt.Children[2].IsDisplayPort and not Vbt.Children[2].IsEdp and Vbt.Children[2].IsTypeC and
    Vbt.Children[2].IsThunderbolt, 'output 3: Type-C DisplayPort with Thunderbolt');
  CheckNumber(Vbt.Children[2].Port, 3, 'DVO port F is TC1 (port index 3) on display 13');
  CheckNumber(Vbt.Children[2].MaximumLinkRate, 810000, 'output 3''s HBR3 limit (BDB 230+ code 4)');
  Check(not Vbt.Children[0].LaneReversal, 'no lane reversal');
end;

procedure RunVbtTests;
var
  Builder: TVbtBuilder;
  Vbt: TIntelVbt;
  Cut: LongInt;
  Round: LongInt;
  Index: LongInt;
  Noise: array of Byte;
  OpRegion: array of Byte;
  Stream: TFileStream;
  RealVbt: array of Byte;
begin
  BuildVbt(Builder);
  ParseIntelVbt(@Builder.Data[0], Builder.Length, 13, Vbt);
  CheckBuiltVbt(Vbt);
  CheckNumber(Vbt.PanelType, 2, 'the panel type');
  Check(Vbt.PowerSequence.Valid and (Vbt.PowerSequence.PowerUpToAux = 2000) and
    (Vbt.PowerSequence.BacklightOnDelay = 500) and (Vbt.PowerSequence.BacklightOffDelay = 2001) and
    (Vbt.PowerSequence.PowerDownDelay = 501) and (Vbt.PowerSequence.PowerCycleDelay = 5000),
    'the panel''s power sequence (entry 2)');
  Check(Vbt.Backlight.Valid and Vbt.Backlight.ActiveLow and (Vbt.Backlight.PwmFrequencyHertz = 200) and
    (Vbt.Backlight.MinimumBrightness = 10), 'the panel''s backlight');
  Check(Vbt.PanelTimings.Valid and (Vbt.PanelTimings.ClockKilohertz = 368140) and
    (Vbt.PanelTimings.HorizontalActive = 1920) and (Vbt.PanelTimings.VerticalBlank = 136) and
    (Vbt.PanelTimings.WidthMillimetres = 382) and Vbt.PanelTimings.PositiveHorizontalSync and
    not Vbt.PanelTimings.PositiveVerticalSync, 'the panel''s timings');
  ParseIntelVbt(@Builder.Data[0], Builder.Length, 12, Vbt);
  CheckNumber(Vbt.Children[2].Port, 5, 'DVO port F is port F on display 12');
  { Every cut: never more children than fit, never a crash. }
  for Cut := 0 to Builder.Length - 1 do
  begin
    ParseIntelVbt(@Builder.Data[0], Cut, 13, Vbt);
    if Vbt.ChildCount > 3 then
      Check(False, 'a VBT cut at ' + IntToStr(Cut) + ' claims ' + IntToStr(Vbt.ChildCount) + ' outputs');
  end;
  Check(True, 'every cut of the VBT parses');
  { Noise after a valid header. }
  RandSeed := 1234;
  SetLength(Noise, Builder.Length);
  for Round := 1 to 2000 do
  begin
    Move(Builder.Data[0], Noise[0], 70);
    for Index := 70 to Builder.Length - 1 do
      Noise[Index] := Random(256);
    ParseIntelVbt(@Noise[0], Builder.Length, 13, Vbt);
    if Vbt.ChildCount > MaximumVbtChildren then
      Check(False, 'noise made too many outputs');
  end;
  Check(True, 'random blocks parse');
  { Found in an OpRegion: mailbox 4 and after the 8 KiB. }
  SetLength(OpRegion, 8192 + Builder.Length);
  FillChar(OpRegion[0], System.Length(OpRegion), 0);
  Move(Builder.Data[0], OpRegion[$400], Builder.Length);
  CheckNumber(FindVbtInOpRegion(@OpRegion[0], System.Length(OpRegion)), $400, 'the VBT in mailbox 4');
  FillChar(OpRegion[0], System.Length(OpRegion), 0);
  Move(Builder.Data[0], OpRegion[$2000], Builder.Length);
  CheckNumber(FindVbtInOpRegion(@OpRegion[0], System.Length(OpRegion)), $2000, 'the separate VBT');
  FillChar(OpRegion[0], System.Length(OpRegion), 0);
  Check(FindVbtInOpRegion(@OpRegion[0], System.Length(OpRegion)) < 0, 'no VBT');
  if FileExists(RealVbtPath) then
  begin
    Stream := TFileStream.Create(RealVbtPath, fmOpenRead);
    SetLength(RealVbt, Stream.Size);
    Stream.ReadBuffer(RealVbt[0], Stream.Size);
    Stream.Free;
    ParseIntelVbt(@RealVbt[0], System.Length(RealVbt), 13, Vbt);
    Check(Vbt.Valid and (Vbt.ChildCount > 0), 'the real VBT has outputs');
    WriteLn('intel-gpu-test: ', RealVbtPath, ': BDB ', Vbt.Version, ', ', Vbt.ChildCount, ' outputs, panel type ',
      Vbt.PanelType);
  end;
end;

end.
