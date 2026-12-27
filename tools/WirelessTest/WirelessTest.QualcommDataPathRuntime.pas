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
  QualcommWireless.DataPathTransmit against Linux's own run-time
  functions (WirelessTest.QualcommDpRuntimeTrace.inc,
  qualcomm_dp_trace.py): the TCL data command of each hal_tx_info, the
  completion's status of each WBM release entry, the peer map's address
  and the PPDU stats request byte for byte. Then a modelled WCN6855: a
  QoS data frame sent (the TCL entry, the frame without its QoS
  control), its completion from TQM and from the firmware, the slots
  exhausted and given back, the shadow timer and the HTT peer messages.
}
unit WirelessTest.QualcommDataPathRuntime;

{$mode objfpc}{$H+}
{$pointermath on}

interface

procedure TestQualcommDataPathRuntime;

implementation

uses
  SysUtils,
  TestChecks,
  QualcommWireless.HardwareTables,
  QualcommWireless.HalDefinitions,
  QualcommWireless.Hal,
  QualcommWireless.DataPath,
  QualcommWireless.DataPathTransmit,
  QualcommWireless.DataPathReceive,
  QualcommWireless.ReceiveQueues;

{$I WirelessTest.QualcommDpRuntimeTrace.inc}

var
  HttText: string;
  NextBus: QWord;
  Clock: QWord;
  DoneCount, AckedCount, RoomCount, PeerChanges: Integer;
  LastRssi: LongInt;
  ShadowWrites: Integer;

function Hex(Data: PByte; Count: Integer): string;
var
  Index: Integer;
begin
  Result := '';
  for Index := 0 to Count - 1 do
    Result := Result + LowerCase(IntToHex(Data[Index], 2));
end;

function LinuxResult(const Name: string): string;
var
  Index: Integer;
begin
  for Index := 0 to High(Ath11kRuntimeResults) do
    if Copy(Ath11kRuntimeResults[Index], 1, Length(Name) + 1) = Name + ' ' then
      Exit(Copy(Ath11kRuntimeResults[Index], Length(Name) + 2, MaxInt));
  Exit('(missing)');
end;

function ModelRead(Context: Pointer; Offset: LongWord): LongWord;
begin
  Result := 0;
end;

procedure ModelWrite(Context: Pointer; Offset, Value: LongWord);
begin
  Inc(ShadowWrites);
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
  BusAddress := NextBus;
  Inc(NextBus, $800);
end;

procedure ModelFreeReceiveBuffer(Context: Pointer; Data: PByte; BusAddress: QWord);
begin
  FreeMem(Data);
end;

function ModelHttSend(Context: Pointer; Data: PByte; Length: LongWord): Integer;
begin
  HttText := HttText + 'h2:' + Hex(Data, Length) + ' ';
  Result := 0;
end;

function ModelLock(Context: Pointer): LongWord;
begin
  Result := 7;
end;

procedure ModelUnlock(Context: Pointer; Previous: LongWord);
begin
end;

function ModelMilliseconds(Context: Pointer): QWord;
begin
  Result := Clock;
end;

procedure ModelRoom(Context: Pointer);
begin
  Inc(RoomCount);
end;

procedure ModelDone(Context: Pointer; Acked: Boolean; AckRssi: LongInt);
begin
  Inc(DoneCount);
  if Acked then
    Inc(AckedCount);
  LastRssi := AckRssi;
end;

procedure ModelReport(Context: Pointer; Text: PChar; Value: Int64);
begin
end;

procedure ModelPeers(Context: Pointer);
begin
  Inc(PeerChanges);
end;

procedure CompareLinux;
var
  Index: Integer;
  Info: TAth11kTransmitInfo;
  Command: array[0..SizeOf(THalTclDataCmd) - 1] of Byte;
  Release: THalWbmReleaseRing;
  Status: TAth11kTransmitStatus;
  Address: array[0..5] of Byte;
  Dp: TAth11kDataPath;
  Parameters: TAth11kHardwareParameters;
  Text: string;
begin
  for Index := 0 to High(Ath11kRuntimeTransmitInfos) do
  begin
    FillChar(Info, SizeOf(Info), 0);
    FillChar(Command, SizeOf(Command), $CC);
    Info.MetadataFlags := Ath11kRuntimeTransmitInfos[Index, 0];
    Info.RingId := Ath11kRuntimeTransmitInfos[Index, 1];
    Info.DescriptorId := Ath11kRuntimeTransmitInfos[Index, 2];
    Info.DescriptorType := Ath11kRuntimeTransmitInfos[Index, 3];
    Info.EncapsulationType := Ath11kRuntimeTransmitInfos[Index, 4];
    Info.BusAddress := Ath11kRuntimeTransmitInfos[Index, 5];
    Info.DataLength := Ath11kRuntimeTransmitInfos[Index, 6];
    Info.PacketOffset := Ath11kRuntimeTransmitInfos[Index, 7];
    Info.EncryptionType := Ath11kRuntimeTransmitInfos[Index, 8];
    Info.Flags0 := Ath11kRuntimeTransmitInfos[Index, 9];
    Info.Flags1 := Ath11kRuntimeTransmitInfos[Index, 10];
    Info.AddressSearchFlags := Ath11kRuntimeTransmitInfos[Index, 11];
    Info.BssAstHash := Ath11kRuntimeTransmitInfos[Index, 12];
    Info.BssAstIndex := Ath11kRuntimeTransmitInfos[Index, 13];
    Info.Tid := Ath11kRuntimeTransmitInfos[Index, 14];
    Info.SearchType := Ath11kRuntimeTransmitInfos[Index, 15];
    Info.LmacId := Ath11kRuntimeTransmitInfos[Index, 16];
    Info.DscpTidTableIndex := Ath11kRuntimeTransmitInfos[Index, 17];
    Info.ReturnBufferManager := Ath11kRuntimeTransmitInfos[Index, 18];
    Ath11kHalTransmitCommandSetup(PHalTclDataCmd(@Command[0]), Info);
    Check(Hex(@Command[0], SizeOf(Command)) = LinuxResult('tcl' + IntToStr(Index)),
      'ath11k dp tx: TCL data command ' + IntToStr(Index) + ' as ath11k_hal_tx_cmd_desc_setup writes it');
  end;
  for Index := 0 to High(Ath11kRuntimeTransmitStatuses) do
  begin
    Move(Ath11kRuntimeTransmitStatuses[Index, 0], Release, SizeOf(Release));
    FillChar(Status, SizeOf(Status), 0);
    Ath11kDpTransmitStatusParse(Release, Status);
    Text := Format('%d %d %d %u %u %d %d %d %u %u', [Status.ReleaseSource, Status.Status, Status.AckRssi,
      Status.Flags, Status.PpduId, Status.TryCount, Status.Tid, Status.PeerId, Status.RateStats,
      FieldGet(BufferAddrInfo1SwCookie, Release.BufAddrInfo.Info1)]);
    Check(Text = LinuxResult('status' + IntToStr(Index)),
      'ath11k dp tx: completion ' + IntToStr(Index) + ' parsed as ath11k_dp_tx_status_parse does (' + Text + ')');
  end;
  for Index := 0 to High(Ath11kRuntimePeerMaps) do
  begin
    Ath11kDpMacAddress(Ath11kRuntimePeerMaps[Index, 0], Ath11kRuntimePeerMaps[Index, 1], Address);
    Check(Hex(@Address[0], 6) = LinuxResult('mac' + IntToStr(Index)),
      'ath11k dp: peer map address ' + IntToStr(Index) + ' as ath11k_dp_get_mac_addr makes it');
  end;
  for Index := 0 to High(Ath11kRuntimePpduRequests) do
  begin
    FillChar(Dp, SizeOf(Dp), 0);
    FillChar(Parameters, SizeOf(Parameters), 0);
    Parameters.RxdmaPerPdev := Ath11kRuntimePpduRequests[Index, 1];
    Dp.Parameters := @Parameters;
    Dp.Platform.HttSend := @ModelHttSend;
    HttText := '';
    Text := IntToStr(Ath11kDpPpduStatsRequest(Dp, Ath11kRuntimePpduRequests[Index, 0],
      Ath11kRuntimePpduRequests[Index, 2])) + ' ' + HttText;
    Check(Trim(Text) = LinuxResult('ppdu' + IntToStr(Index)),
      'ath11k dp: PPDU stats request ' + IntToStr(Index) + ' as ath11k_dp_tx_htt_h2t_ppdu_stats_req sends it');
  end;
end;

{ A completion entry the chip writes on the WBM ring of TCL ring 0. }
procedure PostCompletion(var Dp: TAth11kDataPath; const Release: THalWbmReleaseRing);
var
  Srng: PAth11kSrng;
  Head: LongWord;
begin
  Srng := @Dp.Hal^.Srngs[Dp.Transmit[0].CompletionRing.RingId];
  Head := Srng^.SharedPointer^;
  Move(Release, Srng^.RingBase[Head], SizeOf(Release));
  Inc(Head, Srng^.EntrySize);
  if Head = Srng^.RingSize then
    Head := 0;
  Srng^.SharedPointer^ := Head;
end;

procedure ModelledTransmit;
var
  Hal: TAth11kHal;
  HalPlatform: TAth11kHalPlatform;
  Platform: TAth11kDpPlatform;
  TransmitPlatform: TAth11kDpTransmitPlatform;
  Dp: TAth11kDataPath;
  Transmit: ^TAth11kDpTransmit;
  Vdev: TAth11kDpVdev;
  Parameters: PAth11kHardwareParameters;
  Tables: ^TAth11kParameterTables;
  Frame: array[0..63] of Byte;
  Entry: PLongWord;
  Command: PHalTclDataCmd;
  Srng: PAth11kSrng;
  Release: THalWbmReleaseRing;
  Index, Sent: Integer;
  Message: array[0..3] of LongWord;
  Peer: PAth11kPeer;
  Address: array[0..5] of Byte = ($00, $11, $22, $33, $44, $55);
  Deadline: QWord;
begin
  Parameters := nil;
  Tables := nil;
  for Index := 0 to Ath11kHardwareParameterCount - 1 do
    if Ath11kHardwareParameterTable[Index].Name = 'wcn6855 hw2.0' then
    begin
      Parameters := @Ath11kHardwareParameterTable[Index];
      Tables := @Ath11kParameterTableIndexes[Index];
    end;
  if Parameters = nil then
  begin
    Check(False, 'ath11k dp tx: WCN6855 has hardware parameters');
    Exit;
  end;
  NextBus := $40000000;
  FillChar(HalPlatform, SizeOf(HalPlatform), 0);
  HalPlatform.ReadRegister := @ModelRead;
  HalPlatform.WriteRegister := @ModelWrite;
  HalPlatform.AllocateDma := @ModelAllocate;
  HalPlatform.FreeDma := @ModelFree;
  Ath11kHalInitialize(Hal, HalPlatform, Parameters^.RegisterTable, Parameters^.SupportsShadowRegisters);
  Ath11kHalShadowConfiguration(Hal);
  FillChar(Platform, SizeOf(Platform), 0);
  Platform.AllocateDma := @ModelAllocate;
  Platform.FreeDma := @ModelFree;
  Platform.AllocateMemory := @ModelMemory;
  Platform.FreeMemory := @ModelFreeMemory;
  Platform.AllocateReceiveBuffer := @ModelReceiveBuffer;
  Platform.FreeReceiveBuffer := @ModelFreeReceiveBuffer;
  Platform.HttSend := @ModelHttSend;
  Ath11kDpInitialize(Dp, Platform, @Hal, Parameters, Tables^, 1, $21, $FEE01000);
  Check(Ath11kDpAllocate(Dp) = 0, 'ath11k dp tx: the data path allocated');
  New(Transmit);
  FillChar(TransmitPlatform, SizeOf(TransmitPlatform), 0);
  TransmitPlatform.Lock := @ModelLock;
  TransmitPlatform.Unlock := @ModelUnlock;
  TransmitPlatform.Milliseconds := @ModelMilliseconds;
  TransmitPlatform.RoomAgain := @ModelRoom;
  TransmitPlatform.TransmitDone := @ModelDone;
  TransmitPlatform.Report := @ModelReport;
  TransmitPlatform.PeersChanged := @ModelPeers;
  Check(Ath11kDpTransmitInitialize(Transmit^, TransmitPlatform, @Dp) = 0, 'ath11k dp tx: the slots allocated');
  FillChar(Vdev, SizeOf(Vdev), 0);
  Ath11kDpVdevTransmitAttach(Vdev, 0, 0, 0, 0, Parameters^.HttPeerMapV2);
  Check(Vdev.TclMetadata = FieldPrepare(HttTclMetaDataType, 1), 'ath11k dp tx: vdev 0''s TCL metadata as ' +
    'ath11k_dp_vdev_tx_attach makes it');
  Check((Vdev.AddressSearchFlags = HalTxAddryEn) and (Vdev.SearchType = HalTxAddrSearchDefault),
    'ath11k dp tx: a station''s address search without HTT peer map v2');
  Vdev.AstHash := $12;
  Vdev.AstIndex := $345;
  { A QoS data frame to the access point, TID 5, with an LLC header. }
  FillChar(Frame, SizeOf(Frame), 0);
  Frame[0] := $88;
  Frame[1] := $01;
  for Index := 0 to 5 do
    Frame[4 + Index] := Address[Index];
  Frame[24] := 5;
  Frame[26] := $AA;
  Frame[27] := $AA;
  Frame[28] := $03;
  for Index := 32 to 63 do
    Frame[Index] := Index;
  Clock := 1000;
  Check(Ath11kDpTransmit(Transmit^, Vdev, @Frame[0], 64, 0, 2) = 0, 'ath11k dp tx: a QoS data frame enqueued');
  Srng := @Hal.Srngs[Dp.Transmit[0].DataRing.RingId];
  Entry := Srng^.RingBase;
  Command := PHalTclDataCmd(PByte(Entry) + SizeOf(THalTlvHdr));
  Check(FieldGet(HalTclDataCmdInfo1DataLen, Command^.Info1) = 62, 'ath11k dp tx: the length without the QoS ' +
    'control (ath11k_dp_tx_encap_nwifi)');
  Check(FieldGet(HalTclDataCmdInfo2Tid, Command^.Info2) = 5, 'ath11k dp tx: the frame''s TID');
  Check((Command^.Info2 and HalTclDataCmdInfo2TidOverwrite) <> 0, 'ath11k dp tx: TID_OVERWRITE set');
  Check(FieldGet(HalTclDataCmdInfo0EncapType, Command^.Info0) = HalTclEncapTypeNativeWifi,
    'ath11k dp tx: native Wi-Fi encapsulation');
  Check(FieldGet(HalTclDataCmdInfo3SearchIndex, Command^.Info3) = $345, 'ath11k dp tx: the AST index');
  Check(FieldGet(HalTclDataCmdInfo3CacheSetNum, Command^.Info3) = 2, 'ath11k dp tx: the AST hash''s cache set');
  Check(FieldGet(BufferAddrInfo1SwCookie, Command^.BufAddrInfo.Info1) = FieldPrepare(DpTxDescIdPoolId, 2),
    'ath11k dp tx: the descriptor id of slot 0, pool 2');
  Check(FieldGet(BufferAddrInfo1RetBufMgr, Command^.BufAddrInfo.Info1) =
    Dp.TclToWbm[0].ReturnBufferManager, 'ath11k dp tx: the ring''s return buffer manager');
  Check(Command^.BufAddrInfo.Info0 = LongWord(Transmit^.Slots[0, 0].Bus), 'ath11k dp tx: the slot''s bus address');
  Check((Transmit^.Slots[0, 0].Data[0] = $08) and (Transmit^.Slots[0, 0].Data[24] = $AA) and
    (Transmit^.Slots[0, 0].Data[61] = 63), 'ath11k dp tx: the copy without QoS control, the QoS subtype bit cleared');
  Check(Transmit^.Timers[0].Started and (Transmit^.Timers[0].Deadline = 1000 + Ath11kShadowDpTimerInterval),
    'ath11k dp tx: the shadow timer started (ath11k_dp_shadow_start_timer)');
  { The timer's handler: no TX during the interval, so the head pointer
    goes out and the timer stops. }
  ShadowWrites := 0;
  Clock := 1010;
  Deadline := Ath11kDpShadowTimers(Transmit^, Clock);
  Check(Deadline = 1020, 'ath11k dp tx: the shadow timer still armed before its time');
  Clock := 1020;
  Ath11kDpShadowTimers(Transmit^, Clock);
  Check(not Transmit^.Timers[0].Started and (ShadowWrites = 1), 'ath11k dp tx: the shadow head pointer written ' +
    'when nothing went out in the interval');
  { The TQM completion: acked, RSSI -80. }
  FillChar(Release, SizeOf(Release), 0);
  Release.BufAddrInfo.Info1 := FieldPrepare(BufferAddrInfo1SwCookie, Command^.BufAddrInfo.Info1 shr 11);
  Release.Info0 := FieldPrepare(HalWbmReleaseInfo0RelSrcModule, HalWbmRelSrcModuleTqm);
  Release.Info2 := FieldPrepare(HalWbmReleaseInfo2AckFrameRssi, $B0);
  PostCompletion(Dp, Release);
  DoneCount := 0;
  AckedCount := 0;
  Ath11kDpTransmitCompletion(Transmit^, 0);
  Check((DoneCount = 1) and (AckedCount = 1) and (LastRssi = -80) and not Transmit^.Slots[0, 0].InUse and
    (Transmit^.Pending = 0), 'ath11k dp tx: the TQM completion acked, its slot given back');
  { Every slot taken: the next frame finds no room, a completion gives
    room again. }
  Sent := 0;
  for Index := 0 to Ath11kDpTransmitBuffers - 1 do
    if Ath11kDpTransmit(Transmit^, Vdev, @Frame[0], 64, 0, 0) = 0 then
      Inc(Sent);
  Check(Sent = Ath11kDpTransmitBuffers, 'ath11k dp tx: every slot taken (' + IntToStr(Sent) + ')');
  Check(Ath11kDpTransmit(Transmit^, Vdev, @Frame[0], 64, 0, 0) < 0, 'ath11k dp tx: no room past the last slot');
  { A firmware completion of slot 3 (HTT status OK). }
  FillChar(Release, SizeOf(Release), 0);
  Release.BufAddrInfo.Info1 := FieldPrepare(BufferAddrInfo1SwCookie, FieldPrepare(DpTxDescIdMsduId, 3));
  Release.Info0 := FieldPrepare(HalWbmReleaseInfo0RelSrcModule, HalWbmRelSrcModuleFw) or
    FieldPrepare(HttTxWbmCompInfo0Status, HalWbmRelHttTxCompStatusOk);
  PostCompletion(Dp, Release);
  DoneCount := 0;
  RoomCount := 0;
  Ath11kDpTransmitCompletion(Transmit^, 0);
  Check((DoneCount = 1) and (RoomCount = 1) and not Transmit^.Slots[0, 3].InUse,
    'ath11k dp tx: the firmware''s HTT completion gives the slot back and room again');
  { The HTT peer messages: map, a second map of the same peer, unmap. }
  Message[0] := FieldPrepare(HttT2hMsgType, HttT2hMsgTypePeerMap) or FieldPrepare(HttT2hPeerMapInfoVdevId, 0) or
    FieldPrepare(HttT2hPeerMapInfoPeerId, 7);
  Message[1] := $33221100;
  Message[2] := FieldPrepare(HttT2hPeerMapInfo1MacAddrH16, $5544) or FieldPrepare(HttT2hPeerMapInfo1HwPeerId, 9);
  Message[3] := 0;
  PeerChanges := 0;
  Check(Ath11kDpHttPeerMessage(Transmit^, HttT2hMsgTypePeerMap, @Message[0], 16), 'ath11k dp: peer map handled');
  Ath11kDpHttPeerMessage(Transmit^, HttT2hMsgTypePeerMap, @Message[0], 16);
  Peer := Ath11kPeerFind(Transmit^, 0, Address);
  Check((Peer <> nil) and (Peer^.PeerId = 7) and (Peer^.AstHash = 0) and (Peer^.HardwarePeerId = 0) and
    (Peer^.SecurityType = HalEncryptTypeOpen) and (PeerChanges = 1),
    'ath11k dp: the peer mapped once (ath11k_peer_map_event), v1 without AST hash');
  Message[0] := FieldPrepare(HttT2hMsgType, HttT2hMsgTypePeerUnmap) or FieldPrepare(HttT2hPeerUnmapInfoPeerId, 7);
  Ath11kDpHttPeerMessage(Transmit^, HttT2hMsgTypePeerUnmap, @Message[0], 12);
  Check((Ath11kPeerFindById(Transmit^, 7) = nil) and (PeerChanges = 2), 'ath11k dp: the peer unmapped');
  Check(not Ath11kDpHttPeerMessage(Transmit^, HttT2hMsgTypePpduStatsInd, @Message[0], 12),
    'ath11k dp: other HTT messages are not the peer list''s');
  Ath11kDpTransmitFree(Transmit^);
  Dispose(Transmit);
  Ath11kDpFree(Dp);
  Ath11kHalRelease(Hal);
end;

{ ath11k_dp_rx_h_undecap_nwifi: a unicast QoS MSDU the chip decrypted
  (IV stripped) gets the received header back with the A-MSDU bit off;
  a group frame keeps its CCMP header; a middle A-MSDU subframe gets a
  rebuilt QoS header. }
procedure Undecap;
var
  Work: array[0..255] of Byte;
  Received: array[0..63] of Byte;
  Data: PByte;
  Length: LongWord;
  Index: Integer;
begin
  Check((Ath11kIeee80211HeaderLength($0088) = 26) and (Ath11kIeee80211HeaderLength($0388) = 32) and
    (Ath11kIeee80211HeaderLength($8088) = 30) and (Ath11kIeee80211HeaderLength($0008) = 24) and
    (Ath11kIeee80211HeaderLength($0308) = 30), 'ath11k dp rx: ieee80211_hdrlen of data frames');
  Check((Ath11kDpCryptoParameterLength(HalEncryptTypeCcmp128) = 8) and
    (Ath11kDpCryptoMicLength(HalEncryptTypeCcmp256) = 16) and (Ath11kDpCryptoIcvLength(HalEncryptTypeTkipMic) = 4) and
    (Ath11kDpCryptoParameterLength(HalEncryptTypeOpen) = 0), 'ath11k dp rx: the crypto lengths');
  { The received header: QoS data from the DS (addr1 us, addr2 BSSID,
    addr3 SA), QoS control TID 3 with the A-MSDU bit, then a CCMP header. }
  FillChar(Received, SizeOf(Received), 0);
  Received[0] := $88;
  Received[1] := $42;
  for Index := 4 to 21 do
    Received[Index] := Index;
  Received[24] := $83;
  for Index := 26 to 33 do
    Received[Index] := $E0 + Index - 26;
  { The chip's native Wi-Fi header (no QoS) with its own DA and SA. }
  FillChar(Work, SizeOf(Work), 0);
  Data := @Work[128];
  Data[0] := $08;
  Data[1] := $02;
  for Index := 0 to 5 do
  begin
    Data[4 + Index] := $D0 + Index;
    Data[16 + Index] := $50 + Index;
  end;
  Data[24] := $AA;
  Data[25] := $BB;
  Length := 26;
  Ath11kDpUndecapNativeWifi(Data, Length, @Received[0], True, 3, False, HalEncryptTypeCcmp128, True);
  Check((Length = 28) and (Data = @Work[128 - 2]) and (Data[0] = $88) and (Data[24] = $03) and (Data[4] = $D0) and
    (Data[16] = $50) and (Data[10] = 10) and (Data[26] = $AA), 'ath11k dp rx: the first MSDU with the received ' +
    'header, its DA and SA, the A-MSDU bit off, no IV');
  Received[24] := $83;
  Data := @Work[128];
  Data[0] := $08;
  Data[1] := $02;
  Data[24] := $AA;
  Length := 26;
  Ath11kDpUndecapNativeWifi(Data, Length, @Received[0], True, 3, False, HalEncryptTypeCcmp128, False);
  Check((Length = 36) and (Data[26] = $E0) and (Data[33] = $E7) and (Data[34] = $AA),
    'ath11k dp rx: a group frame keeps its CCMP header');
  Data := @Work[128];
  FillChar(Work, SizeOf(Work), 0);
  Data[0] := $08;
  Data[1] := $02;
  Data[24] := $AA;
  Length := 26;
  Ath11kDpUndecapNativeWifi(Data, Length, @Received[0], False, 5, False, HalEncryptTypeOpen, True);
  Check((Length = 28) and (Data[0] = $88) and (Data[24] = 5) and (Data[25] = 0) and (Data[26] = $AA),
    'ath11k dp rx: a middle subframe with a rebuilt QoS header');
end;

{ ath11k_hal_reo_qdesc_size and ath11k_hal_reo_qdesc_setup against
  Linux's compiled ones. }
procedure CompareQueues;
var
  Index: Integer;
  Queue: array[0..1023] of Byte;
  Size: LongWord;
  Tid: Byte;
begin
  for Index := 0 to High(Ath11kRuntimeQueues) do
  begin
    Tid := Ath11kRuntimeQueues[Index, 0];
    if Tid = HalDescReoNonQosTid then
      Size := Ath11kHalReoQueueDescriptorSize(Ath11kRuntimeQueues[Index, 1], Tid)
    else
      Size := Ath11kHalReoQueueDescriptorSize(DpBaWinSzMax, Tid);
    FillChar(Queue, SizeOf(Queue), $CC);
    Ath11kHalReoQueueDescriptorSetup(@Queue[0], Tid, Ath11kRuntimeQueues[Index, 1], Ath11kRuntimeQueues[Index, 2],
      Ath11kRuntimeQueues[Index, 3]);
    Check(IntToStr(Size) + ' ' + Hex(@Queue[0], Size) = LinuxResult('queue' + IntToStr(Index)),
      'ath11k dp rx: REO queue descriptor ' + IntToStr(Index) + ' (TID ' + IntToStr(Tid) + ') as ' +
      'ath11k_hal_reo_qdesc_setup writes it');
  end;
end;

procedure TestQualcommDataPathRuntime;
begin
  CompareLinux;
  CompareQueues;
  ModelledTransmit;
  Undecap;
end;

end.
