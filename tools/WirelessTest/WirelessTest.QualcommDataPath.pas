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
  QualcommWireless.DataPath against Linux's own data path set-up
  (WirelessTest.QualcommDpTrace.inc, qualcomm_dp_trace.py): for
  WCN6855, QCA6390 and QCN9074, ath11k_dp_alloc, the REO destination
  rings, ath11k_dp_pdev_alloc and an RX ring selection message, every
  register access, HTT message and ring compared.
}
unit WirelessTest.QualcommDataPath;

{$mode objfpc}{$H+}
{$pointermath on}

interface

procedure TestQualcommDataPath;

implementation

uses
  SysUtils,
  TestChecks,
  QualcommWireless.HardwareTables,
  QualcommWireless.HalDefinitions,
  QualcommWireless.Hal,
  QualcommWireless.DataPath;

{$I WirelessTest.QualcommDpTrace.inc}

var
  Trace: string;
  NextBus: QWord;
  NextReceiveBus: QWord;

procedure Say(const Text: string);
begin
  Trace := Trace + Text;
end;

function Hex(Value: QWord): string;
begin
  Result := LowerCase(IntToHex(Value, 1));
end;

function ModelRead(Context: Pointer; Offset: LongWord): LongWord;
begin
  Say('r' + Hex(Offset) + ' ');
  Result := $A5A50000 or (Offset and $FFFF);
end;

procedure ModelWrite(Context: Pointer; Offset, Value: LongWord);
begin
  Say('w' + Hex(Offset) + '=' + Hex(Value) + ' ');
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

function ModelMemory(Context: Pointer; Size: PtrUInt): Pointer;
begin
  Result := AllocMem(Size);
end;

procedure ModelFreeMemory(Context: Pointer; Memory: Pointer);
begin
  FreeMem(Memory);
end;

function ModelReceiveBuffer(Context: Pointer; out BusAddress: QWord): PByte;
begin
  Result := AllocMem(DpRxBufferSize);
  BusAddress := NextReceiveBus;
  Inc(NextReceiveBus, $800);
end;

procedure ModelFreeReceiveBuffer(Context: Pointer; Data: PByte; BusAddress: QWord);
begin
  FreeMem(Data);
end;

function ModelHttSend(Context: Pointer; Data: PByte; Length: LongWord): Integer;
var
  Index: LongWord;
  Text: string;
begin
  { The HTT endpoint the trace gives (ab->dp.eid). }
  Text := 'h2:';
  if Length > 0 then
    for Index := 0 to Length - 1 do
      Text := Text + LowerCase(IntToHex(Data[Index], 2));
  Say(Text + ' ');
  Result := 0;
end;

function Fnv(Data: PByte; Count: LongWord): LongWord;
var
  Index: LongWord;
begin
  Result := 2166136261;
  if Count > 0 then
    for Index := 0 to Count - 1 do
    begin
      Result := Result xor Data[Index];
      Result := LongWord(QWord(Result) * 16777619);
    end;
end;

procedure SayRing(const Name: string; const Ring: TAth11kDpRing);
begin
  if Ring.Memory = nil then
  begin
    Say('k' + Name + '- ');
    Exit;
  end;
  Say('k' + Name + ',' + Hex(Ring.Size) + ',' + IntToStr(Ring.RingId) + ',' + Hex(Ring.Bus) + ',' +
    Hex(Fnv(PByte(Ring.Memory), Ring.Size - (HalRingBaseAlign - 1))) + ' ');
end;

procedure SayState(var Dp: TAth11kDataPath);
var
  Index, Mac: Integer;
  Pdev: PAth11kDpPdev;
begin
  SayRing('idle', Dp.WbmIdleRing);
  SayRing('rel', Dp.WbmDescriptorRelease);
  SayRing('tclc', Dp.TclCommand);
  SayRing('tcls', Dp.TclStatus);
  for Index := 0 to Integer(Dp.HalParameters^.TransmitRingCount) - 1 do
  begin
    SayRing('tx' + IntToStr(Index), Dp.Transmit[Index].DataRing);
    SayRing('comp' + IntToStr(Index), Dp.Transmit[Index].CompletionRing);
  end;
  SayRing('reinj', Dp.ReoReinject);
  SayRing('rxrel', Dp.ReceiveRelease);
  SayRing('exc', Dp.ReoException);
  SayRing('reoc', Dp.ReoCommand);
  SayRing('reos', Dp.ReoStatus);
  for Index := 0 to DpReoDstRingMax - 1 do
    SayRing('dst' + IntToStr(Index), Dp.ReoDestination[Index]);
  for Mac := 0 to Dp.RadioCount - 1 do
  begin
    Pdev := @Dp.Pdevs[Mac];
    SayRing('refill', Pdev^.Refill.Ring);
    for Index := 0 to Integer(Dp.Parameters^.RxdmaPerPdev) - 1 do
    begin
      SayRing('mac' + IntToStr(Index), Pdev^.MacBuffer[Index]);
      SayRing('err' + IntToStr(Index), Pdev^.ErrorDestination[Index]);
      SayRing('stat' + IntToStr(Index), Pdev^.MonitorStatus[Index].Ring);
    end;
    SayRing('monb', Pdev^.MonitorBuffer.Ring);
    SayRing('mond', Pdev^.MonitorDestination);
    SayRing('mondesc', Pdev^.MonitorDescriptor);
    Say('cookie' + Hex(Pdev^.MonitorLastBufferCookie) + ' ');
  end;
  Say('wrp' + Hex(Fnv(PByte(Dp.Hal^.Wrp), HalSrngNumLmacRings * 4)) + ' rdp' +
    Hex(Fnv(PByte(Dp.Hal^.Rdp), HalSrngRingIdMax * 4)) + ' ');
end;

procedure RunScenario(const Scenario: TAth11kDpTraceScenario);
var
  Hal: TAth11kHal;
  HalPlatform: TAth11kHalPlatform;
  Platform: TAth11kDpPlatform;
  Dp: TAth11kDataPath;
  Parameters: PAth11kHardwareParameters;
  Tables: ^TAth11kParameterTables;
  Filter: THttRxRingTlvFilter;
  Index: Integer;
begin
  Parameters := nil;
  Tables := nil;
  for Index := 0 to Ath11kHardwareParameterCount - 1 do
    if Ath11kHardwareParameterTable[Index].Name = Scenario.ParameterName then
    begin
      Parameters := @Ath11kHardwareParameterTable[Index];
      Tables := @Ath11kParameterTableIndexes[Index];
    end;
  Check(Parameters <> nil, 'ath11k dp: ' + Scenario.Name + ' has hardware parameters');
  if Parameters = nil then
    Exit;
  Check(Tables^.Operations = Scenario.Operations, 'ath11k dp: ' + Scenario.Name + ' runs the hw_ops Linux''s does');
  Trace := '';
  NextBus := $40000000;
  NextReceiveBus := $100000000;
  FillChar(HalPlatform, SizeOf(HalPlatform), 0);
  HalPlatform.ReadRegister := @ModelRead;
  HalPlatform.WriteRegister := @ModelWrite;
  HalPlatform.AllocateDma := @ModelAllocate;
  HalPlatform.FreeDma := @ModelFree;
  Check(Ath11kHalInitialize(Hal, HalPlatform, Parameters^.RegisterTable, Parameters^.SupportsShadowRegisters) = 0,
    'ath11k dp: ' + Scenario.Name + ' hal initialized');
  if Parameters^.SupportsShadowRegisters then
    Ath11kHalShadowConfiguration(Hal);
  FillChar(Platform, SizeOf(Platform), 0);
  Platform.AllocateDma := @ModelAllocate;
  Platform.FreeDma := @ModelFree;
  Platform.AllocateMemory := @ModelMemory;
  Platform.FreeMemory := @ModelFreeMemory;
  Platform.AllocateReceiveBuffer := @ModelReceiveBuffer;
  Platform.FreeReceiveBuffer := @ModelFreeReceiveBuffer;
  Platform.HttSend := @ModelHttSend;
  Ath11kDpInitialize(Dp, Platform, @Hal, Parameters, Tables^, Scenario.MsiVectors, Ath11kDpTraceMsiStart,
    Ath11kDpTraceMsiAddress);
  Say('alloc' + IntToStr(Ath11kDpAllocate(Dp)) + ' ');
  Say('reo' + IntToStr(Ath11kDpPdevReoSetup(Dp)) + ' ');
  Say('pdev' + IntToStr(Ath11kDpPdevAllocate(Dp, 1)) + ' ');
  Filter.RxFilter := Ath11kDpTraceFilter[0];
  Filter.PktFilterFlags0 := Ath11kDpTraceFilter[1];
  Filter.PktFilterFlags1 := Ath11kDpTraceFilter[2];
  Filter.PktFilterFlags2 := Ath11kDpTraceFilter[3];
  Filter.PktFilterFlags3 := Ath11kDpTraceFilter[4];
  Say('filter' + IntToStr(Ath11kDpHttRxFilterSetup(Dp, Dp.Pdevs[0].MonitorStatus[0].Ring.RingId, 0,
    HalRxdmaMonitorStatus, DpRxdmaRefillRingSize, Filter)) + ' ');
  SayState(Dp);
  Check(Trace = Scenario.Trace, 'ath11k dp: ' + Scenario.Name + ' data path set up as Linux''s dp.c, dp_rx.c, ' +
    'dp_tx.c, hal_tx.c and hw.c do (' + IntToStr(Length(Trace)) + ' characters of trace)');
  if Trace <> Scenario.Trace then
    for Index := 1 to Length(Trace) do
      if (Index > Length(Scenario.Trace)) or (Trace[Index] <> Scenario.Trace[Index]) then
      begin
        WriteLn('  first difference at ', Index, ': ', Copy(Trace, Index - 60, 160));
        WriteLn('  Linux:                ', Copy(Scenario.Trace, Index - 60, 160));
        Break;
      end;
  Ath11kDpPdevFree(Dp);
  Ath11kDpPdevReoCleanup(Dp);
  Ath11kDpFree(Dp);
  Ath11kHalRelease(Hal);
end;

procedure TestQualcommDataPath;
var
  Index: Integer;
begin
  for Index := 0 to High(Ath11kDpTraceScenarios) do
    RunScenario(Ath11kDpTraceScenarios[Index]);
end;

end.
