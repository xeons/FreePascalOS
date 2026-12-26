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
  ath11k after firmware ready against Linux: every record of
  QualcommWireless.HalDefinitions and QualcommWireless.WmiDefinitions
  (made by make-qualcomm-wlan.py) against gcc's sizes and offsets for
  Linux's headers (WirelessTest.QualcommWlanLayouts.inc); the HAL
  (QualcommWireless.Hal) through the scenario Linux's own hal.c, compiled
  on the host, ran (WirelessTest.QualcommHalTrace.inc): every register
  write, ring id, free count, entry and descriptor alike.
}
unit WirelessTest.QualcommWlan;

{$mode objfpc}{$H+}

interface

procedure TestQualcommWlan;

implementation

uses
  SysUtils,
  TestChecks,
  QualcommWireless.HardwareTables,
  QualcommWireless.HalDefinitions,
  QualcommWireless.WmiDefinitions,
  QualcommWireless.Hal;

{$I WirelessTest.QualcommWlanLayouts.inc}
{$I WirelessTest.QualcommHalTrace.inc}

var
  Trace: string;
  NextBus: QWord;
  Rings: array[0..15, 0..4095] of LongWord;

procedure Say(const Text: string);
begin
  Trace := Trace + Text;
end;

function ModelRead(Context: Pointer; Offset: LongWord): LongWord;
begin
  Say('r' + LowerCase(IntToHex(Offset, 1)) + ' ');
  Result := $A5A50000 or (Offset and $FFFF);
end;

procedure ModelWrite(Context: Pointer; Offset, Value: LongWord);
begin
  Say('w' + LowerCase(IntToHex(Offset, 1)) + '=' + LowerCase(IntToHex(Value, 1)) + ' ');
end;

function ModelAllocate(Context: Pointer; Size: PtrUInt; out BusAddress: QWord): Pointer;
begin
  Result := AllocMem(Size);
  BusAddress := NextBus;
  Inc(NextBus, (Size + $FFF) and not QWord($FFF));
end;

procedure ModelFree(Context: Pointer; Memory: Pointer; Size: PtrUInt; BusAddress: QWord);
begin
  FreeMem(Memory);
end;

function EntryIndex(const Srng: TAth11kSrng; Entry: PLongWord): Integer;
begin
  if Entry = nil then
    Result := -1
  else
    Result := (PtrUInt(Entry) - PtrUInt(Srng.RingBase)) div 4;
end;

procedure RingAccess(var Hal: TAth11kHal);
var
  Source, Destination, Lmac: PAth11kSrng;
  Entry: PLongWord;
  Index: Integer;
begin
  Source := @Hal.Srngs[Ath11kHalRingId(Hal, HalCeSrc, 0, 0)];
  Destination := @Hal.Srngs[Ath11kHalRingId(Hal, HalReoDst, 0, 0)];
  Lmac := @Hal.Srngs[Ath11kHalRingId(Hal, HalRxdmaBuf, 0, 1)];
  Ath11kHalAccessBegin(Hal, Source^);
  Say('f' + IntToStr(Ath11kHalSourceFree(Source^, False)) + ' ');
  for Index := 0 to 16 do
  begin
    Entry := Ath11kHalSourceNextEntry(Source^);
    Say('e' + IntToStr(EntryIndex(Source^, Entry)) + ' ');
    if Entry <> nil then
      Ath11kHalCopyEngineSourceSet(Entry, QWord($123456789A) + LongWord(Index), 100 + Index, Index, Index and 1);
  end;
  Ath11kHalAccessEnd(Hal, Source^);
  Source^.SharedPointer^ := 5 * Source^.EntrySize;
  Ath11kHalAccessBegin(Hal, Source^);
  Say('f' + IntToStr(Ath11kHalSourceFree(Source^, True)) + ' ');
  for Index := 0 to 6 do
    Say('p' + IntToStr(EntryIndex(Source^, Ath11kHalSourceReapNext(Source^))) + ' ');
  for Index := 0 to 6 do
    Say('g' + IntToStr(EntryIndex(Source^, Ath11kHalSourceNextReaped(Source^))) + ' ');
  Ath11kHalAccessEnd(Hal, Source^);
  Say('h' + LowerCase(IntToHex(Source^.HeadPointer, 1)) + ' ');
  for Index := 0 to 16 * 4 - 1 do
    Say(LowerCase(IntToHex(Source^.RingBase[Index], 1)) + ',');
  Destination^.SharedPointer^ := 3 * Destination^.EntrySize;
  Ath11kHalAccessBegin(Hal, Destination^);
  Say('f' + IntToStr(Ath11kHalDestinationFree(Destination^, False)) + ' ');
  for Index := 0 to 3 do
    Say('e' + IntToStr(EntryIndex(Destination^, Ath11kHalDestinationNextEntry(Destination^))) + ' ');
  Ath11kHalAccessEnd(Hal, Destination^);
  Ath11kHalAccessBegin(Hal, Lmac^);
  for Index := 0 to 2 do
    Ath11kHalSourceNextEntry(Lmac^);
  Ath11kHalAccessEnd(Hal, Lmac^);
  Say('l' + LowerCase(IntToHex(Hal.Wrp[Lmac^.RingId - HalSrngRingIdLmac1IdStart], 1)) + ',' +
    LowerCase(IntToHex(Ath11kHalHeadPointerBus(Hal, Lmac^), 1)) + ',' +
    LowerCase(IntToHex(Ath11kHalTailPointerBus(Hal, Lmac^), 1)) + ' ');
end;

procedure TestHalScenario(const Scenario: TAth11kHalTraceScenario);
var
  Hal: TAth11kHal;
  Platform: TAth11kHalPlatform;
  Parameters: TAth11kSrngParameters;
  Table, Index, Ring: Integer;
begin
  Table := -1;
  for Index := 0 to Ath11kRegisterTableCount - 1 do
    if Ath11kRegisterTableNames[Index] = Scenario.RegisterTable then
      Table := Index;
  Trace := '';
  NextBus := $40000000;
  FillChar(Rings, SizeOf(Rings), 0);
  FillChar(Platform, SizeOf(Platform), 0);
  Platform.ReadRegister := @ModelRead;
  Platform.WriteRegister := @ModelWrite;
  Platform.AllocateDma := @ModelAllocate;
  Platform.FreeDma := @ModelFree;
  Check(Ath11kHalInitialize(Hal, Platform, Table, Scenario.Shadow) = 0, 'ath11k hal: ' + Scenario.RegisterTable +
    ' initialized');
  if Scenario.Shadow then
  begin
    Ath11kHalShadowConfiguration(Hal);
    Ath11kHalUpdateShadowConfiguration(Hal, HalCeSrc, 0);
    Ath11kHalUpdateShadowConfiguration(Hal, HalCeDst, 1);
    Ath11kHalUpdateShadowConfiguration(Hal, HalCeDstStatus, 1);
    for Index := 0 to Hal.ShadowRegisterCount - 1 do
      Say('s' + LowerCase(IntToHex(Hal.ShadowRegisterAddress[Index], 1)) + ' ');
  end;
  for Index := 0 to High(Ath11kHalTraceRings) do
  begin
    FillChar(Parameters, SizeOf(Parameters), 0);
    Parameters.RingBase := @Rings[Index, 0];
    Parameters.RingBaseBus := $80000000 + QWord(Index) * $10000;
    Parameters.EntryCount := Ath11kHalTraceRings[Index].Entries;
    Parameters.Flags := Ath11kHalTraceRings[Index].Flags;
    Parameters.MsiAddress := Ath11kHalTraceRings[Index].MsiAddress;
    Parameters.MsiData := Ath11kHalTraceRings[Index].MsiData;
    Parameters.LowThreshold := Ath11kHalTraceRings[Index].LowThreshold;
    Parameters.MaximumBufferLength := Ath11kHalTraceRings[Index].MaximumBufferLength;
    Parameters.InterruptBatchThreshold := 1;
    Parameters.InterruptTimerThreshold := 8;
    Ring := Ath11kHalSrngSetup(Hal, Ath11kHalTraceRings[Index].RingType, Ath11kHalTraceRings[Index].RingNumber,
      Ath11kHalTraceRings[Index].MacId, Parameters);
    Say('id' + IntToStr(Ring) + ' ');
  end;
  RingAccess(Hal);
  Check(Trace = Scenario.Trace, 'ath11k hal: ' + Scenario.RegisterTable + ' rings set up and moved as Linux''s hal.c ' +
    'does (' + IntToStr(Length(Trace)) + ' characters of trace)');
  if Trace <> Scenario.Trace then
    for Index := 1 to Length(Trace) do
      if (Index > Length(Scenario.Trace)) or (Trace[Index] <> Scenario.Trace[Index]) then
      begin
        WriteLn('  first difference at ', Index, ': ', Copy(Trace, Index - 40, 120));
        WriteLn('  Linux:                ', Copy(Scenario.Trace, Index - 40, 120));
        Break;
      end;
  Ath11kHalRelease(Hal);
end;

procedure TestQualcommWlan;
var
  Index: Integer;
begin
  CheckAth11kWlanLayouts;
  for Index := 0 to High(Ath11kHalTraceScenarios) do
    TestHalScenario(Ath11kHalTraceScenarios[Index]);
end;

end.
