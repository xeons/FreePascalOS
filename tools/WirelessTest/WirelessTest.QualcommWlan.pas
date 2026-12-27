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
  QualcommWireless.Hal,
  QualcommWireless.CopyEngine,
  QualcommWireless.Htc,
  QualcommWireless.Wmi;

{$I WirelessTest.QualcommWlanLayouts.inc}
{$I WirelessTest.QualcommHalTrace.inc}
{$I WirelessTest.QualcommWmiTrace.inc}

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

{ --- Copy engines and HTC against a modelled chip ------------------------------- }

var
  Engines: TAth11kCopyEngines;
  Htc: TAth11kHtc;
  ModelHal: TAth11kHal;
  Clock: QWord;
  Received: string;
  ReceivedPipe: Integer;
  Pending: array of Byte;

function ModelMemory(Context: Pointer; Size: PtrUInt): Pointer;
begin
  Result := AllocMem(Size);
end;

procedure ModelFreeMemory(Context: Pointer; Memory: Pointer);
begin
  FreeMem(Memory);
end;

procedure ModelReceive(Context: Pointer; Pipe: Integer; Handler: LongWord; Data: PByte; Length: LongWord);
begin
  ReceivedPipe := Pipe;
  if Handler = Ath11kCopyEngineHandlerHtcRxCompletionHandler then
    Ath11kHtcReceive(Htc, Data, Length)
  else
    Received := Received + 'other ';
end;

{ The chip completes a receive on Pipe: the posted buffer gets Data, the
  status ring an entry with its length, rdp the status ring's head. }
procedure ChipReceive(Pipe: Integer; const Data: array of Byte);
var
  Status, Destination: PAth11kSrng;
  Entry: PHalCeSrngDstStatusDesc;
  Ring: PAth11kCopyEngineRing;
begin
  Ring := Engines.Pipes[Pipe].Destination;
  Destination := @ModelHal.Srngs[Ring^.HalRingId];
  Status := @ModelHal.Srngs[Engines.Pipes[Pipe].Status^.HalRingId];
  Move(Data[0], (Ring^.Buffers + Ring^.SoftwareIndex * Ring^.BufferSize)^, Length(Data));
  Entry := PHalCeSrngDstStatusDesc(Status^.RingBase + Status^.SharedPointer^);
  Entry^.Flags := FieldPrepare(HalCeDstStatusDescFlagsLen, Length(Data));
  Status^.SharedPointer^ := (Status^.SharedPointer^ + Status^.EntrySize) mod Status^.RingSize;
  if Destination = nil then
    Exit;
end;

function HtcSendToEngine(Context: Pointer; Pipe: Integer; Data: PByte; Length: LongWord; TransferId: Word): Integer;
var
  Index: Integer;
begin
  Result := Ath11kCopyEngineSend(Engines, Pipe, Data, Length, TransferId);
  Received := Received + 'send' + IntToStr(Pipe) + ':';
  for Index := 0 to Integer(Length) - 1 do
    Received := Received + LowerCase(IntToHex(Data[Index], 2));
  Received := Received + ' ';
end;

procedure HtcPump(Context: Pointer; Milliseconds: LongWord);
begin
  Inc(Clock, Milliseconds);
  if Length(Pending) > 0 then
  begin
    ChipReceive(2, Pending);
    SetLength(Pending, 0);
  end;
  Ath11kCopyEngineServiceAll(Engines);
end;

function HtcClock(Context: Pointer): QWord;
begin
  Result := Clock;
end;

procedure QueueControl(const Words: array of LongWord);
var
  Index: Integer;
begin
  SetLength(Pending, 4 * Length(Words));
  for Index := 0 to High(Words) do
    Move(Words[Index], Pending[4 * Index], 4);
end;

procedure TestCopyEnginesAndHtc;
var
  Platform: TAth11kHalPlatform;
  EnginePlatform: TAth11kCopyEnginePlatform;
  HtcPlatform: TAth11kHtcPlatform;
  Tables: ^TAth11kParameterTables;
  Request: TAth11kHtcConnectRequest;
  Response: TAth11kHtcConnectResponse;
  Source: PAth11kSrng;
  Payload: array[0..3] of Byte = (1, 2, 3, 4);
  Expected, Index: Integer;
begin
  FillChar(Platform, SizeOf(Platform), 0);
  Platform.ReadRegister := @ModelRead;
  Platform.WriteRegister := @ModelWrite;
  Platform.AllocateDma := @ModelAllocate;
  Platform.FreeDma := @ModelFree;
  NextBus := $40000000;
  { wcn6855 hw2.0: entry 5 of core.c's ath11k_hw_params. }
  Tables := @Ath11kParameterTableIndexes[5];
  Check(Ath11kHalInitialize(ModelHal, Platform, Ath11kHardwareParameterTable[5].RegisterTable, True) = 0,
    'ath11k ce: the HAL of wcn6855');
  FillChar(EnginePlatform, SizeOf(EnginePlatform), 0);
  EnginePlatform.AllocateDma := @ModelAllocate;
  EnginePlatform.FreeDma := @ModelFree;
  EnginePlatform.AllocateMemory := @ModelMemory;
  EnginePlatform.FreeMemory := @ModelFreeMemory;
  EnginePlatform.Receive := @ModelReceive;
  Check(Ath11kCopyEngineAllocatePipes(Engines, EnginePlatform, @ModelHal,
    Ath11kCopyEngineAttributeTables[Tables^.HostCopyEngineTable], Ath11kHardwareParameterTable[5].CopyEngineCount,
    Ath11kHardwareParameterTable[5].CreditFlow) = 0, 'ath11k ce: the pipes of ath11k_host_ce_config_qca6390');
  Check((Engines.Pipes[4].Source^.Entries = 2048) and (Engines.Pipes[1].Destination^.Entries = 512) and
    (Engines.Pipes[0].Destination = nil), 'ath11k ce: ring sizes rounded as roundup_pow_of_two does');
  Ath11kCopyEngineSetMessageInterrupt(Engines, $FEE00000, 3, 1);
  Ath11kCopyEngineShadowConfiguration(Engines);
  { ath11k_hal_srng_shadow_config's rings (every ring of the generated
    configuration but the copy engines' and LMAC rings), then a source
    ring per CE with source entries, a destination and a status ring per
    CE with destination entries. }
  Expected := 0;
  for Index := 0 to HalMaxRingTypes - 1 do
    if not (Index in [HalCeSrc, HalCeDst, HalCeDstStatus]) and not ModelHal.Configuration[Index].LmacRing then
      Inc(Expected, ModelHal.Configuration[Index].MaximumRings);
  for Index := 0 to Engines.Count - 1 do
  begin
    if Engines.Attributes[Index].SourceEntries > 0 then
      Inc(Expected);
    if Engines.Attributes[Index].DestinationEntries > 0 then
      Inc(Expected, 2);
  end;
  Check(ModelHal.ShadowRegisterCount = Expected, 'ath11k ce: shadow registers of the rings and the copy ' +
    'engines (' + IntToStr(ModelHal.ShadowRegisterCount) + ')');
  Check(Ath11kCopyEngineInitializePipes(Engines) = 0, 'ath11k ce: ath11k_ce_init_pipes');
  Check(Engines.Pipes[1].ReceiveBuffersNeeded = 510, 'ath11k ce: a destination ring wants nentries - 2 buffers');
  Check(Ath11kCopyEnginePostReceiveBuffers(Engines) = 0, 'ath11k ce: receive buffers posted');
  Check((Engines.Pipes[1].ReceiveBuffersNeeded = 0) and (ModelHal.Srngs[Engines.Pipes[1].Destination^.HalRingId].
    HeadPointer = 510 * 2), 'ath11k ce: 510 destination descriptors given to the chip');
  Check(Ath11kHalMaximumEntries(ModelHal, HalCeSrc) > 0, 'ath11k ce: source rings have a maximum');
  { HTC over the copy engines. }
  FillChar(HtcPlatform, SizeOf(HtcPlatform), 0);
  HtcPlatform.Send := @HtcSendToEngine;
  HtcPlatform.Pump := @HtcPump;
  HtcPlatform.Milliseconds := @HtcClock;
  Received := '';
  Check(Ath11kHtcInitialize(Htc, HtcPlatform, True, True, Ath11kServicePipeTables[Tables^.ServiceMapTable],
    Ath11kHardwareParameterTable[5].ServiceMapLength, WmiHostHwModeMax, Ath11kHardwareParameterTable[5].MaximumRadios) = 0,
    'ath11k htc: the control endpoint');
  Check((Htc.Endpoints[0].UplinkPipe = 0) and (Htc.Endpoints[0].DownlinkPipe = 2), 'ath11k htc: the control ' +
    'service on pipes 0 and 2 (ath11k_target_service_to_ce_map_wlan_qca6390)');
  { The ready message: header (endpoint 0, 8 bytes), credits 2 of 1792 bytes. }
  QueueControl([$00080000, 0, $00020001, $00000700]);
  Check(Ath11kHtcWaitTarget(Htc) = 0, 'ath11k htc: the ready message');
  Check((Htc.TotalTransmitCredits = 1) and (Htc.TargetCreditSize = $700) and
    (Htc.ServiceAllocations[0].ServiceId = Ath11kHtcSvcIdWmiControl) and (Htc.ServiceAllocations[0].CreditAllocation = 0),
    'ath11k htc: one credit with shadow registers, divided by the three radios (as Linux does)');
  { Connect WMI: the response gives endpoint 1, 1024 bytes. }
  QueueControl([$000C0000, 0, Ath11kHtcSvcIdWmiControl shl 16 or Ath11kHtcMsgConnectServiceRespId, $04000100, 0]);
  FillChar(Request, SizeOf(Request), 0);
  Request.ServiceId := Ath11kHtcSvcIdWmiControl;
  Received := '';
  Check(Ath11kHtcConnectService(Htc, Request, Response) = 0, 'ath11k htc: WMI connected');
  { Header: endpoint 0, no credit flag (the control endpoint has no credit
    flow), payload 8; the message: CONNECT_SERVICE, service $100, flags 0
    (an allocation of no credits, credit flow kept for WMI). }
  Check(Received = 'send0:00000800000000000200000100000000 ', 'ath11k htc: the connect message as htc.c builds it (' +
    Received + ')');
  Check((Response.EndpointId = 1) and (Htc.Endpoints[1].UplinkPipe = 3) and (Htc.Endpoints[1].DownlinkPipe = 2) and
    Htc.Endpoints[1].TransmitCreditFlow and (Htc.Endpoints[1].MaximumMessageLength = 1024),
    'ath11k htc: WMI on endpoint 1, pipes 3 and 2, with credit flow');
  Check(Ath11kHtcSend(Htc, 1, @Payload[0], 4) = Ath11kHtcErrorTryAgain, 'ath11k htc: no credits, no send');
  { Endpoint 1, trailer present, payload 12: four bytes, then a trailer of
    8 (struct ath11k_htc_record_hdr, 4 bytes: CREDITS of 4; the report:
    endpoint 1, 2 credits). }
  QueueControl([$000C0001 or (Ath11kHtcFlagTrailerPresent shl 8), 8, $DDCCBBAA, $00000401, $00000201]);
  HtcPump(nil, 1);
  Check(Htc.Endpoints[1].TransmitCredits = 2, 'ath11k htc: the trailer''s credit report (' +
    IntToStr(Htc.Endpoints[1].TransmitCredits) + ' credits, pipe ' + IntToStr(ReceivedPipe) + ')');
  Received := '';
  Check(Ath11kHtcSend(Htc, 1, @Payload[0], 4) = 0, 'ath11k htc: a credit, a send');
  Check((Received = 'send3:010104000000000001020304 ') and (Htc.Endpoints[1].TransmitCredits = 1),
    'ath11k htc: the header with NEED_CREDIT_UPDATE and sequence 0, one credit used (' + Received + ')');
  Source := @ModelHal.Srngs[Engines.Pipes[3].Source^.HalRingId];
  Check(Source^.HeadPointer = Source^.EntrySize, 'ath11k ce: the send took one source descriptor');
  Check(Ath11kHtcStart(Htc) = 0, 'ath11k htc: setup complete sent');
  Ath11kCopyEngineFreePipes(Engines);
  Ath11kHalRelease(ModelHal);
end;


{ --- WMI against Linux's wmi.c ---------------------------------------------------- }

var
  WmiTrace: string;
  WmiClock: QWord;

function Hex(Value: LongWord): string;
begin
  Result := LowerCase(IntToHex(Value, 1));
end;

function Hex2(Value: Byte): string;
begin
  Result := LowerCase(IntToHex(Value, 2));
end;

function WmiSendCapture(Context: Pointer; Pipe: Integer; Data: PByte; Length: LongWord; TransferId: Word): Integer;
var
  Index: Integer;
begin
  { ath11k_htc_send's skb: what follows the HTC header. }
  WmiTrace := WmiTrace + 'e' + IntToStr(TransferId) + ':';
  for Index := SizeOf(TAth11kHtcHdr) to Integer(Length) - 1 do
    WmiTrace := WmiTrace + Hex2(Data[Index]);
  WmiTrace := WmiTrace + ' ';
  Result := 0;
end;

procedure WmiPump(Context: Pointer; Milliseconds: LongWord);
begin
  Inc(WmiClock, Milliseconds);
end;

function WmiMilliseconds(Context: Pointer): QWord;
begin
  Result := WmiClock;
end;

function HexBytes(const Text: string): TBytes;
var
  Index: Integer;
begin
  Result := nil;
  SetLength(Result, Length(Text) div 2);
  for Index := 0 to High(Result) do
    Result[Index] := StrToInt('$' + Copy(Text, 2 * Index + 1, 2));
end;

{ The state the C program prints (qualcomm_wmi_trace.py's state()). }
function WmiState(const Wmi: TAth11kWmi): string;
var
  Index, Band, Field: Integer;
  Words: PLongWord;
begin
  Result := 'caps';
  Words := @Wmi.TargetCapabilities;
  for Index := 0 to SizeOf(Wmi.TargetCapabilities) div 4 - 1 do
    Result := Result + ',' + Hex(Words[Index]);
  Result := Result + ' svc';
  for Index := 0 to WmiMaxExt2Service div 32 - 1 do
    Result := Result + ',' + Hex(Wmi.ServiceMap[Index]);
  Result := Result + ' mode' + IntToStr(Wmi.PreferredHardwareMode) + ' radios' + IntToStr(Wmi.RadioCount);
  for Index := 0 to MaxRadios - 1 do
    with Wmi.Pdevs[Index] do
    begin
      Result := Result + ' pdev' + IntToStr(PdevId) + ',' + Hex(SupportedBands) + ',' + Hex(AmpduDensity) + ',' +
        Hex(VhtCapabilities) + ',' + Hex(VhtMcs) + ',' + Hex(HeMcs) + ',' + Hex(TransmitChainMask) + ',' +
        Hex(ReceiveChainMask) + ',' + Hex(TransmitChainMaskShift) + ',' + Hex(ReceiveChainMaskShift);
      for Band := 0 to NumNl80211Bands - 1 do
      begin
        Result := Result + ';' + Hex(Bands[Band].PhyId) + ',' + Hex(Bands[Band].MaximumBandwidth) + ',' +
          Hex(Bands[Band].HtCapabilities) + ',' + Hex(Bands[Band].HeCapabilities[0]) + ',' +
          Hex(Bands[Band].HeCapabilities[1]) + ',' + Hex(Bands[Band].HeMcs);
        for Field := 0 to PsocHostMaxPhySize - 1 do
          Result := Result + ',' + Hex(Bands[Band].HePhyCapabilities[Field]);
        Words := @Bands[Band].HePpeThresholds;
        for Field := 0 to SizeOf(TAth11kPpeThreshold) div 4 - 1 do
          Result := Result + ',' + Hex(Words[Field]);
      end;
      Result := Result + ';' + IntToStr(Ord(NssRatioEnabled)) + ',' + Hex(NssRatioInfo) + ',';
      for Field := 0 to 5 do
        Result := Result + Hex2(MacAddress[Field]);
    end;
  Result := Result + ' targets' + IntToStr(Wmi.TargetPdevCount);
  for Index := 0 to Wmi.TargetPdevCount - 1 do
    Result := Result + ',' + Hex(Wmi.TargetPdevIds[Index].PdevId) + '/' + Hex(Wmi.TargetPdevIds[Index].SupportedBands);
  Result := Result + ' reg';
  for Index := 0 to MaxRadios - 1 do
  begin
    Words := @Wmi.HalRegisterCapabilities[Index];
    for Field := 0 to SizeOf(TAth11kHalRegCapabilitiesExt) div 4 - 1 do
      Result := Result + ',' + Hex(Words[Field]);
  end;
  Result := Result + ' db' + IntToStr(Wmi.DirectBufferCount);
  for Index := 0 to Wmi.DirectBufferCount - 1 do
    with Wmi.DirectBuffers[Index] do
      Result := Result + ',' + Hex(Id) + '/' + Hex(PdevId) + '/' + Hex(MinimumElements) + '/' +
        Hex(MinimumBufferSize) + '/' + Hex(MinimumBufferAlignment);
  Result := Result + ' mac';
  for Field := 0 to 5 do
    Result := Result + Hex2(Wmi.MacAddress[Field]);
  Result := Result + ',' + IntToStr(Ord(Wmi.PdevsMacAddressValid)) + ',' + Hex(Wmi.PacketLogChecksum) + ' ready' +
    IntToStr(Ord(Wmi.ServiceReady)) + ',' + IntToStr(Ord(Wmi.UnifiedReady)) + ' ';
end;

procedure TestWmiScenario(const Scenario: TAth11kWmiTraceScenario);
var
  Htc: ^TAth11kHtc;
  Wmi: ^TAth11kWmi;
  Platform: TAth11kWmiPlatform;
  Index: Integer;
  Event: TBytes;
  At: Integer;
begin
  New(Htc);
  New(Wmi);
  FillChar(Htc^, SizeOf(Htc^), 0);
  Htc^.Platform.Send := @WmiSendCapture;
  Htc^.Platform.Pump := @WmiPump;
  Htc^.Platform.Milliseconds := @WmiMilliseconds;
  Htc^.CreditFlow := Scenario.CreditFlow;
  Htc^.Endpoints[1].UplinkPipe := 3;
  Htc^.WmiEndpointCount := 1;
  FillChar(Platform, SizeOf(Platform), 0);
  Ath11kWmiAttach(Wmi^, Platform, Htc, Scenario.CreditFlow, Scenario.SinglePdevOnly, Scenario.RxdmaPerPdev,
    Scenario.MaximumRadios);
  Wmi^.Endpoints[0] := 1;
  { ath11k_wmi_attach's mode, which ath11k_htc_init's endpoint count
    follows. }
  if Scenario.SinglePdevOnly and (Scenario.RxdmaPerPdev > 1) then
    Check(Wmi^.PreferredHardwareMode = WmiHostHwModeSingle, 'ath11k wmi ' + Scenario.Name +
      ': attach prefers the single mode')
  else
    Check(Wmi^.PreferredHardwareMode = WmiHostHwModeMax, 'ath11k wmi ' + Scenario.Name + ': attach prefers none');
  for Index := 0 to High(Scenario.Events) do
  begin
    Event := HexBytes(Scenario.Events[Index].Data);
    SetLength(Event, Length(Event) + SizeOf(TWmiCmdHdr));
    Move(Event[0], Event[SizeOf(TWmiCmdHdr)], Length(Event) - SizeOf(TWmiCmdHdr));
    PWmiCmdHdr(@Event[0])^.CmdId := Scenario.Events[Index].Id;
    Ath11kWmiReceive(Wmi^, @Event[0], Length(Event));
    Check(Wmi^.LastError = 0, 'ath11k wmi ' + Scenario.Name + ': event ' + IntToStr(Scenario.Events[Index].Id) +
      ' parsed');
  end;
  WmiTrace := WmiState(Wmi^);
  Check(Ath11kWmiCommandInit(Wmi^, Scenario.InitOperation, Scenario.VdevCount, Scenario.PeerCount) = 0,
    'ath11k wmi ' + Scenario.Name + ': init command sent');
  Check(Ath11kWmiSetHardwareMode(Wmi^, WmiHostHwModeDbs) = 0, 'ath11k wmi ' + Scenario.Name + ': set hw mode sent');
  At := 1;
  while (At <= Length(WmiTrace)) and (At <= Length(Scenario.Trace)) and (WmiTrace[At] = Scenario.Trace[At]) do
    Inc(At);
  Check(WmiTrace = Scenario.Trace, 'ath11k wmi ' + Scenario.Name + ': the state and commands are Linux''s' +
    ' (first difference at ' + IntToStr(At) + ': ' + Copy(WmiTrace, At - 40, 120) + ' / Linux ' +
    Copy(Scenario.Trace, At - 40, 120) + ')');
  Dispose(Wmi);
  Dispose(Htc);
end;

procedure TestWmiTlv;
var
  Data: array[0..15] of LongWord;
  Table: array[0..WmiTagMax - 1] of Pointer;
begin
  FillChar(Data, SizeOf(Data), 0);
  { A TLV shorter than wmi.c's policy wants for its tag is refused. }
  Data[0] := Ath11kWmiTlvHeader(WmiTagServiceReadyEvent, 8);
  Check(Ath11kWmiTlvParse(@Data[0], 12, @Table[0]) = Ath11kWmiErrorInvalid,
    'ath11k wmi: a service ready TLV shorter than its policy is refused');
  Data[0] := Ath11kWmiTlvHeader(WmiTagArrayUint32, 8);
  Data[3] := Ath11kWmiTlvHeader(WmiTagArrayStruct, 0);
  Check((Ath11kWmiTlvParse(@Data[0], 16, @Table[0]) = 0) and (Table[WmiTagArrayUint32] = @Data[1]) and
    (Table[WmiTagArrayStruct] = @Data[4]), 'ath11k wmi: the TLVs found by tag');
  { ath11k_wmi_tlv_iter_parse overwrites: the last TLV of a tag is kept. }
  Data[3] := Ath11kWmiTlvHeader(WmiTagArrayUint32, 0);
  Check((Ath11kWmiTlvParse(@Data[0], 16, @Table[0]) = 0) and (Table[WmiTagArrayUint32] = @Data[4]),
    'ath11k wmi: the last TLV of a tag is the one kept, as Linux''s tb[tag] = ptr');
  Check(Ath11kWmiTlvParse(@Data[0], 14, @Table[0]) = Ath11kWmiErrorInvalid,
    'ath11k wmi: a TLV header cut short is refused');
  Check(Ath11kWmiTlvParse(@Data[0], 10, @Table[0]) = Ath11kWmiErrorInvalid,
    'ath11k wmi: a TLV longer than the event is refused');
end;

procedure TestQualcommWlan;
var
  Index: Integer;
begin
  CheckAth11kWlanLayouts;
  for Index := 0 to High(Ath11kHalTraceScenarios) do
    TestHalScenario(Ath11kHalTraceScenarios[Index]);
  TestCopyEnginesAndHtc;
  TestWmiTlv;
  for Index := 0 to High(Ath11kWmiTraceScenarios) do
    TestWmiScenario(Ath11kWmiTraceScenarios[Index]);
end;

end.
