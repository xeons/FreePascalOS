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
  ath11k's firmware conversation (QualcommWireless.Qmi): the board names
  of __ath11k_core_create_board_name, the board-2.bin search in
  linux-firmware's WCN6855 file, and the whole exchange with a modelled
  WCN6855 firmware on the far side of the router: HELLO, the server,
  indication register, host capability, the memory request (first a
  large block refused and asked again, as QCA6390 and WCN6855 firmware
  do), memory ready, target capability, the regulatory database and the
  board data in 6144-byte segments, M3, firmware ready.
}
unit WirelessTest.QualcommQmiFlow;

{$mode objfpc}{$H+}

interface


procedure TestQualcommQmiFlow(const FirmwareFolder: string);

implementation

uses
  SysUtils,
  Classes,
  TestChecks,
  Qualcomm.QmiEncoding,
  Qualcomm.Qrtr,
  QualcommWireless.HardwareTables,
  QualcommWireless.Hardware,
  QualcommWireless.QmiMessages,
  QualcommWireless.HalDefinitions,
  QualcommWireless.Qmi;

const
  ModelNode = 7;
  ModelPort = 1;
  ModelBoardName = 'bus=pci,vendor=17cb,device=1103,subsystem-vendor=17aa,subsystem-device=9309,' +
    'qmi-chip-id=2,qmi-board-id=255';

type
  TFirmwareModel = record
    WlanConfiguration: TQmiWlanfwWlanCfgReqMsgV01;
    WlanMode: LongWord;
    WlanIni: Byte;
    Inbox: array of TBytes;
    Requests: TStringList;
    HelloSeen: Boolean;
    MemoryRequests: Integer;
    BoardSegments, RegdbSegments: Integer;
    BoardBytes, RegdbBytes: Int64;
    BoardFirstBytes: TBytes;
    LastMemorySegments: Integer;
    LastMemoryAddress: QWord;
    M3Address: QWord;
    M3Size: LongWord;
    HostCapNmModem: Integer;
    Files: TStringList;
    Clock: QWord;
    Allocations: Integer;
    RefuseLarge: Boolean;
  end;

var
  Model: TFirmwareModel;
  Qmi: TAth11kQmi;
  BoardFile, RegdbFile: TBytes;
  Reports: TStringList;

function Header(PacketType, SourceNode, SourcePort, DestinationNode, DestinationPort: LongWord;
  const Payload: TBytes): TBytes;
var
  Item: TQrtrHeaderV1;
begin
  Result := nil;
  QrtrBuildHeader(Item, PacketType, SourceNode, SourcePort, DestinationNode, DestinationPort, Length(Payload), False);
  SetLength(Result, SizeOf(Item) + ((Length(Payload) + 3) and not 3));
  FillChar(Result[0], Length(Result), 0);
  Move(Item, Result[0], SizeOf(Item));
  if Length(Payload) > 0 then
    Move(Payload[0], Result[SizeOf(Item)], Length(Payload));
end;

procedure Queue(const Packet: TBytes);
begin
  SetLength(Model.Inbox, Length(Model.Inbox) + 1);
  Model.Inbox[High(Model.Inbox)] := Packet;
end;

procedure SendQmi(MessageType, MessageId, TransactionId: LongWord; Elements: PQmiElementInfo; Message: Pointer);
var
  Buffer: array[0..8191] of Byte;
  Length: Integer;
  Payload: TBytes;
begin
  Payload := nil;
  Length := QmiEncodeMessage(MessageType, MessageId, TransactionId, Elements, Message, @Buffer[0], SizeOf(Buffer));
  if Length < 0 then
    raise Exception.Create('model encode ' + IntToStr(Length));
  PQmiHeader(@Buffer[0])^.MessageType := MessageType;
  SetLength(Payload, Length);
  Move(Buffer[0], Payload[0], Length);
  Queue(Header(QrtrTypeData, ModelNode, ModelPort, QrtrLocalNode, QrtrFirstEphemeralPort, Payload));
end;

procedure Respond(MessageId, TransactionId: LongWord; Result: Word = 0; Error: Word = 0);
var
  Response: TQmiWlanfwHostCapRespMsgV01;
begin
  Response.Resp.Result := Result;
  Response.Resp.Error := Error;
  SendQmi(QmiResponse, MessageId, TransactionId, @QmiWlanfwHostCapRespMsgV01Elements[0], @Response);
end;

procedure Indicate(MessageId: LongWord; Elements: PQmiElementInfo; Message: Pointer);
begin
  SendQmi(QmiIndication, MessageId, 0, Elements, Message);
end;

procedure RequestMemory(Large: Boolean);
var
  Message: TQmiWlanfwRequestMemIndMsgV01;
begin
  FillChar(Message, SizeOf(Message), 0);
  if Large then
  begin
    Message.MemSegLen := 1;
    Message.MemSeg[0].Size := $400000;
    Message.MemSeg[0].Kind := QmiWlanfwMemTypeDdrV01;
  end
  else
  begin
    Message.MemSegLen := 3;
    Message.MemSeg[0].Size := $80000;
    Message.MemSeg[0].Kind := QmiWlanfwMemTypeDdrV01;
    Message.MemSeg[1].Size := $80000;
    Message.MemSeg[1].Kind := QmiWlanfwMemTypeDdrV01;
    Message.MemSeg[2].Size := $20000;
    Message.MemSeg[2].Kind := QmiWlanfwMemTypeDdrV01 + 3;
  end;
  Indicate(QmiWlfwRequestMemIndV01, @QmiWlanfwRequestMemIndMsgV01Elements[0], @Message);
end;

procedure ModelHandle(const Data: PByte; Length: LongWord);
var
  Ini: TQmiWlanfwWlanIniReqMsgV01;
  Mode: TQmiWlanfwWlanModeReqMsgV01;
  Packet: PQrtrHeaderV1;
  Control: TQrtrControlPacket;
  Payload: TBytes;
  QmiHeader: PQmiHeader;
  HostCap: TQmiWlanfwHostCapReqMsgV01;
  Respond2: TQmiWlanfwRespondMemReqMsgV01;
  Capability: TQmiWlanfwCapRespMsgV01;
  Bdf: TQmiWlanfwBdfDownloadReqMsgV01;
  M3: TQmiWlanfwM3InfoReqMsgV01;
  Empty: TQmiWlanfwFwReadyIndMsgV01;
  Body: PByte;
begin
  Payload := nil;
  Packet := PQrtrHeaderV1(Data);
  if Packet^.PacketType = QrtrTypeHello then
  begin
    Model.HelloSeen := True;
    FillChar(Control, SizeOf(Control), 0);
    Control.Command := QrtrTypeHello;
    SetLength(Payload, SizeOf(Control));
    Move(Control, Payload[0], SizeOf(Control));
    Queue(Header(QrtrTypeHello, ModelNode, QrtrPortControl, QrtrLocalNode, QrtrPortControl, Payload));
    Control.Command := QrtrTypeNewServer;
    Control.Service := QmiServiceWlanFirmware;
    Control.Instance := 1 or (1 shl 8);
    Control.Node := ModelNode;
    Control.Port := ModelPort;
    Move(Control, Payload[0], SizeOf(Control));
    Queue(Header(QrtrTypeNewServer, ModelNode, QrtrPortControl, QrtrNodeBroadcast, QrtrPortControl, Payload));
    Exit;
  end;
  if Packet^.PacketType <> QrtrTypeData then
    Exit;
  if Packet^.ConfirmReceive <> 0 then
  begin
    { qrtr_send_resume_tx: the receiver's own address as the client. }
    FillChar(Control, SizeOf(Control), 0);
    Control.Command := QrtrTypeResumeTransmit;
    Control.ClientNode := ModelNode;
    Control.ClientPort := ModelPort;
    SetLength(Payload, SizeOf(Control));
    Move(Control, Payload[0], SizeOf(Control));
    Queue(Header(QrtrTypeResumeTransmit, ModelNode, ModelPort, QrtrLocalNode, QrtrFirstEphemeralPort, Payload));
  end;
  Body := Data + SizeOf(TQrtrHeaderV1);
  QmiHeader := PQmiHeader(Body);
  Model.Requests.Add(IntToHex(QmiHeader^.MessageId, 2));
  case QmiHeader^.MessageId of
    QmiWlanfwIndRegisterReqV01:
      Respond(QmiHeader^.MessageId, QmiHeader^.TransactionId);
    QmiWlanfwHostCapReqV01:
      begin
        FillChar(HostCap, SizeOf(HostCap), 0);
        QmiDecodeMessage(Body, Packet^.Size, @QmiWlanfwHostCapReqMsgV01Elements[0], @HostCap);
        Model.HostCapNmModem := HostCap.NmModem;
        Respond(QmiHeader^.MessageId, QmiHeader^.TransactionId);
        RequestMemory(True);
      end;
    QmiWlanfwRespondMemReqV01:
      begin
        FillChar(Respond2, SizeOf(Respond2), 0);
        QmiDecodeMessage(Body, Packet^.Size, @QmiWlanfwRespondMemReqMsgV01Elements[0], @Respond2);
        Inc(Model.MemoryRequests);
        Model.LastMemorySegments := Respond2.MemSegLen;
        if Respond2.MemSegLen = 0 then
        begin
          { The large block was refused: fail and ask in smaller ones. }
          Respond(QmiHeader^.MessageId, QmiHeader^.TransactionId, 1, 0);
          RequestMemory(False);
        end
        else
        begin
          Model.LastMemoryAddress := Respond2.MemSeg[1].Addr;
          Respond(QmiHeader^.MessageId, QmiHeader^.TransactionId);
          FillChar(Empty, SizeOf(Empty), 0);
          Indicate(QmiWlfwFwMemReadyIndV01, @QmiWlanfwMemReadyIndMsgV01Elements[0], @Empty);
        end;
      end;
    QmiWlanfwCapReqV01:
      begin
        FillChar(Capability, SizeOf(Capability), 0);
        Capability.ChipInfoValid := 1;
        Capability.ChipInfo.ChipId := 2;
        Capability.ChipInfo.ChipFamily := 4;
        Capability.BoardInfoValid := 1;
        Capability.BoardInfo.BoardId := 255;
        Capability.SocInfoValid := 1;
        Capability.SocInfo.SocId := $400C0210;
        Capability.FwVersionInfoValid := 1;
        Capability.FwVersionInfo.FwVersion := $110CFFFF;
        StrPCopy(@Capability.FwVersionInfo.FwBuildTimestamp[0], '2024-01-01 00:00');
        Capability.FwBuildIdValid := 1;
        StrPCopy(@Capability.FwBuildId[0], 'QC_IMAGE_VERSION_STRING=WLAN.HSP.1.1-03125');
        SendQmi(QmiResponse, QmiWlanfwCapRespV01, QmiHeader^.TransactionId, @QmiWlanfwCapRespMsgV01Elements[0],
          @Capability);
      end;
    QmiWlanfwBdfDownloadReqV01:
      begin
        FillChar(Bdf, SizeOf(Bdf), 0);
        QmiDecodeMessage(Body, Packet^.Size, @QmiWlanfwBdfDownloadReqMsgV01Elements[0], @Bdf);
        if Bdf.BdfType = Ath11kQmiBdfTypeRegdb then
        begin
          Inc(Model.RegdbSegments);
          Inc(Model.RegdbBytes, Bdf.DataLen);
        end
        else
        begin
          if Model.BoardSegments = 0 then
          begin
            SetLength(Model.BoardFirstBytes, 4);
            Move(Bdf.Data[0], Model.BoardFirstBytes[0], 4);
          end;
          Inc(Model.BoardSegments);
          Inc(Model.BoardBytes, Bdf.DataLen);
        end;
        Respond(QmiHeader^.MessageId, QmiHeader^.TransactionId);
      end;
    QmiWlanfwWlanIniReqV01:
      begin
        FillChar(Ini, SizeOf(Ini), 0);
        QmiDecodeMessage(Body, Packet^.Size, @QmiWlanfwWlanIniReqMsgV01Elements[0], @Ini);
        Model.WlanIni := Ini.Enablefwlog;
        Respond(QmiHeader^.MessageId, QmiHeader^.TransactionId);
      end;
    QmiWlanfwWlanCfgReqV01:
      begin
        FillChar(Model.WlanConfiguration, SizeOf(Model.WlanConfiguration), 0);
        QmiDecodeMessage(Body, Packet^.Size, @QmiWlanfwWlanCfgReqMsgV01Elements[0], @Model.WlanConfiguration);
        Respond(QmiHeader^.MessageId, QmiHeader^.TransactionId);
      end;
    QmiWlanfwWlanModeReqV01:
      begin
        FillChar(Mode, SizeOf(Mode), 0);
        QmiDecodeMessage(Body, Packet^.Size, @QmiWlanfwWlanModeReqMsgV01Elements[0], @Mode);
        Model.WlanMode := Mode.Mode;
        Respond(QmiHeader^.MessageId, QmiHeader^.TransactionId);
      end;
    QmiWlanfwM3InfoReqV01:
      begin
        FillChar(M3, SizeOf(M3), 0);
        QmiDecodeMessage(Body, Packet^.Size, @QmiWlanfwM3InfoReqMsgV01Elements[0], @M3);
        Model.M3Address := M3.Addr;
        Model.M3Size := M3.Size;
        Respond(QmiHeader^.MessageId, QmiHeader^.TransactionId);
        FillChar(Empty, SizeOf(Empty), 0);
        Indicate(QmiWlfwFwReadyIndV01, @QmiWlanfwFwReadyIndMsgV01Elements[0], @Empty);
      end;
  end;
end;

function PlatformTransmit(Context: Pointer; Data: PByte; Length: LongWord): Integer;
begin
  ModelHandle(Data, Length);
  Result := 0;
end;

procedure PlatformPump(Context: Pointer; Milliseconds: LongWord);
var
  Packets: array of TBytes;
  Index: Integer;
begin
  Inc(Model.Clock, Milliseconds);
  Packets := Model.Inbox;
  Model.Inbox := nil;
  for Index := 0 to High(Packets) do
    Ath11kQmiReceive(Qmi, @Packets[Index][0], Length(Packets[Index]));
end;

function PlatformMilliseconds(Context: Pointer): QWord;
begin
  Result := Model.Clock;
end;

function PlatformAllocate(Context: Pointer; Size: PtrUInt; out BusAddress: QWord): Pointer;
begin
  if Model.RefuseLarge and (Size > $100000) then
  begin
    BusAddress := 0;
    Exit(nil);
  end;
  Inc(Model.Allocations);
  Result := AllocMem(Size);
  BusAddress := $80000000 + QWord(Model.Allocations) * $1000000;
end;

procedure PlatformFree(Context: Pointer; Memory: Pointer; Size: PtrUInt; BusAddress: QWord);
begin
  Dec(Model.Allocations);
  FreeMem(Memory);
end;

function PlatformLoad(Context: Pointer; Path: PChar; out Data: PByte; out Size: PtrUInt): Boolean;
var
  Source: TBytes;
begin
  Model.Files.Add(StrPas(Path));
  Data := nil;
  Size := 0;
  if StrPas(Path) = 'ath11k/WCN6855/hw2.1/board-2.bin' then
    Source := BoardFile
  else if StrPas(Path) = 'ath11k/WCN6855/hw2.1/m3.bin' then
    Source := TBytes(TextBytes('M3 image'))
  else
    Exit(False);
  if Length(Source) = 0 then
    Exit(False);
  Size := Length(Source);
  Data := GetMem(Size);
  Move(Source[0], Data^, Size);
  Result := True;
end;

procedure PlatformRelease(Context: Pointer; Data: PByte; Size: PtrUInt);
begin
  FreeMem(Data);
end;

procedure PlatformReport(Context: Pointer; Text: PChar; Value: Int64);
begin
  if Value = -1 then
    Reports.Add(StrPas(Text))
  else
    Reports.Add(StrPas(Text) + ' ' + IntToHex(Value, 1));
end;

function ReadFileBytes(const Path: string): TBytes;
var
  Stream: TFileStream;
begin
  Result := nil;
  if not FileExists(Path) then
    Exit;
  Stream := TFileStream.Create(Path, fmOpenRead);
  try
    SetLength(Result, Stream.Size);
    if Stream.Size > 0 then
      Stream.ReadBuffer(Result[0], Stream.Size);
  finally
    Stream.Free;
  end;
end;

procedure TestBoardNames;
var
  Name: array[0..Ath11kBoardNameSize - 1] of Char;
  Item: TAth11kQmi;
begin
  FillChar(Item, SizeOf(Item), 0);
  Item.Vendor := $17CB;
  Item.Device := $1103;
  Item.SubsystemVendor := $17AA;
  Item.SubsystemDevice := $9309;
  Item.Target.ChipId := 2;
  Item.Target.BoardId := 255;
  Item.BdfSearch := Ath11kBdfSearchBusAndBoard;
  Ath11kBoardName(Item, @Name[0], SizeOf(Name), True, Ath11kBdfNameFull);
  Check(StrPas(@Name[0]) = ModelBoardName, 'ath11k qmi flow: the WCN6855 board name');
  StrPCopy(@Item.Target.BoardDataExtension[0], 'h_p943c');
  Ath11kBoardName(Item, @Name[0], SizeOf(Name), True, Ath11kBdfNameFull);
  Check(StrPas(@Name[0]) = ModelBoardName + ',variant=h_p943c', 'ath11k qmi flow: the board name with a variant');
  Ath11kBoardName(Item, @Name[0], SizeOf(Name), False, Ath11kBdfNameChipId);
  Check(StrPas(@Name[0]) = 'bus=pci,qmi-chip-id=2', 'ath11k qmi flow: the chip id board name');
  Ath11kBoardName(Item, @Name[0], SizeOf(Name), False, Ath11kBdfNameBusName);
  Check(StrPas(@Name[0]) = 'bus=pci', 'ath11k qmi flow: the bus board name');
  Item.BdfSearch := Ath11kBdfSearchDefault;
  Item.Target.ChipId := 0;
  Item.Target.BoardId := 101;
  Ath11kBoardName(Item, @Name[0], SizeOf(Name), True, Ath11kBdfNameFull);
  Check(StrPas(@Name[0]) = 'bus=pci,qmi-chip-id=0,qmi-board-id=101,variant=h_p943c',
    'ath11k qmi flow: the QCA6390 board name');
end;

procedure TestBoardFile;
var
  Found: PByte;
  FoundLength: PtrUInt;
begin
  if Length(BoardFile) = 0 then
  begin
    WriteLn('skip ath11k qmi flow: no WCN6855 board-2.bin');
    Exit;
  end;
  Check((Ath11kFindBoardData(@BoardFile[0], Length(BoardFile), ModelBoardName, Ath11kBoardIeBoard,
    Ath11kBoardIeName, Ath11kBoardIeData, Found, FoundLength) = 0) and (FoundLength > 0) and (Found[0] = $7F) and
    (Found[1] = Ord('E')), 'ath11k qmi flow: linux-firmware''s WCN6855 board-2.bin has the board, an ELF');
  Check((Ath11kFindBoardData(@BoardFile[0], Length(BoardFile), 'bus=pci', Ath11kBoardIeRegdb, Ath11kBoardIeName,
    Ath11kBoardIeData, Found, FoundLength) = 0) and (FoundLength > 0),
    'ath11k qmi flow: board-2.bin has the default regulatory database');
  Check(Ath11kFindBoardData(@BoardFile[0], Length(BoardFile), 'bus=pci,qmi-chip-id=99', Ath11kBoardIeBoard,
    Ath11kBoardIeName, Ath11kBoardIeData, Found, FoundLength) = Ath11kErrorNoData,
    'ath11k qmi flow: an unknown board is not found');
  Check(Ath11kFindBoardData(@BoardFile[1], Length(BoardFile) - 1, ModelBoardName, Ath11kBoardIeBoard,
    Ath11kBoardIeName, Ath11kBoardIeData, Found, FoundLength) = Ath11kErrorInvalid,
    'ath11k qmi flow: a bad magic is refused');
end;

procedure TestConversation;
var
  Platform: TAth11kQmiPlatform;
  Step: Integer;
  Tables: ^TAth11kParameterTables;
  Shadow: array[0..39] of LongWord;
  Same: Boolean;
  BoardRequests: string;
  Found: PByte;
  FoundLength: PtrUInt;
begin
  if Length(BoardFile) = 0 then
    Exit;
  Model := Default(TFirmwareModel);
  Model.Requests := TStringList.Create;
  Model.Files := TStringList.Create;
  Model.RefuseLarge := True;
  Platform := Default(TAth11kQmiPlatform);
  Platform.Pump := @PlatformPump;
  Platform.Milliseconds := @PlatformMilliseconds;
  Platform.AllocateDma := @PlatformAllocate;
  Platform.FreeDma := @PlatformFree;
  Platform.LoadFirmware := @PlatformLoad;
  Platform.ReleaseFirmware := @PlatformRelease;
  Platform.Report := @PlatformReport;
  Platform.Transmit := @PlatformTransmit;
  Check(Ath11kQmiInitialize(Qmi, Platform, Ath11kFindParameters(Ath11kHardwareWcn6855Hw21), $17CB, $1103, $17AA,
    $9309) = 0, 'ath11k qmi flow: the service initialized');
  Check(Model.Files[0] = 'ath11k/WCN6855/hw2.1/firmware-2.bin', 'ath11k qmi flow: firmware-2.bin looked for first');
  Check(QrtrSayHello(Qmi.Router) = 0, 'ath11k qmi flow: HELLO sent');
  for Step := 1 to 50 do
  begin
    PlatformPump(nil, 1);
    Ath11kQmiProcessEvents(Qmi);
    if Qmi.FirmwareReady or Qmi.Failed then
      Break;
  end;
  Check(not Qmi.Failed, 'ath11k qmi flow: no step failed (' + IntToStr(Qmi.LastError) + ')');
  Check(Qmi.FirmwareReady, 'ath11k qmi flow: firmware ready');
  BoardRequests := '';
  for Step := 1 to Model.RegdbSegments + Model.BoardSegments do
    BoardRequests := BoardRequests + '25,';
  Check(Model.Requests.CommaText = '20,34,36,36,24,' + BoardRequests + '3C' ,
    'ath11k qmi flow: the requests in Linux''s order (' + Model.Requests.CommaText + ')');
  Check(Model.HostCapNmModem = HostCstateBit or SleepClockSelectInternalBit or PlatformCapabilityPcieGlobalReset or
    PlatformCapabilityPciePmeD3Cold, 'ath11k qmi flow: host capability''s nm_modem bits');
  Check((Model.MemoryRequests = 2) and (Model.LastMemorySegments = 3) and (Model.LastMemoryAddress <> 0),
    'ath11k qmi flow: the large block refused, the small ones given');
  Ath11kFindBoardData(@BoardFile[0], Length(BoardFile), 'bus=pci', Ath11kBoardIeRegdb, Ath11kBoardIeName,
    Ath11kBoardIeData, Found, FoundLength);
  Check((Model.RegdbSegments = Integer((FoundLength + 6143) div 6144)) and (Model.RegdbBytes = FoundLength),
    'ath11k qmi flow: the regulatory database from board-2.bin''s default ("bus=pci")');
  Ath11kFindBoardData(@BoardFile[0], Length(BoardFile), ModelBoardName, Ath11kBoardIeBoard, Ath11kBoardIeName,
    Ath11kBoardIeData, Found, FoundLength);
  if FoundLength > $40000 then
    FoundLength := $40000;
  Check((Model.BoardBytes = FoundLength) and (Model.BoardSegments = Integer((FoundLength + 6143) div 6144)) and
    (Model.BoardFirstBytes[0] = $7F), 'ath11k qmi flow: the board data in 6144-byte segments (' +
    IntToStr(Model.BoardSegments) + ')');
  Check((Model.M3Size = 8) and (Model.M3Address <> 0), 'ath11k qmi flow: M3 given by address and size');
  Check(Reports.IndexOf('ath11k: chip_id 2') >= 0, 'ath11k qmi flow: the chip id reported');
  Check(Reports.IndexOf('WLAN.HSP.1.1-03125') >= 0, 'ath11k qmi flow: the build id without its prefix');
  { ath11k_core_start_firmware: wcn6855 hw2.1's tables (entry 5 of
    core.c's ath11k_hw_params), a shadow register list. }
  Tables := @Ath11kParameterTableIndexes[5];
  for Step := 0 to High(Shadow) do
    Shadow[Step] := $A3829C + LongWord(Step) * 4;
  Model.Requests.Clear;
  Check(Ath11kQmiFirmwareStart(Qmi, Ath11kFirmwareModeNormal, Ath11kTargetPipeTables[Tables^.TargetCopyEngineTable],
    Ath11kHardwareParameterTable[5].TargetCopyEngineCount, Ath11kServicePipeTables[Tables^.ServiceMapTable],
    Ath11kHardwareParameterTable[5].ServiceMapLength, @Shadow[0], Length(Shadow)) = 0,
    'ath11k qmi flow: firmware start');
  Check(Model.Requests.CommaText = '2F,23,22', 'ath11k qmi flow: wlan ini, wlan cfg, wlan mode in Linux''s order (' +
    Model.Requests.CommaText + ')');
  Check(Model.WlanIni = 1, 'ath11k qmi flow: firmware logging on (fw_wmi_diag_event)');
  with Model.WlanConfiguration do
  begin
    Check((HostVersionValid = 1) and (StrPas(@HostVersion[0]) = 'WIN'), 'ath11k qmi flow: the host version');
    Check((TgtCfgLen = 9) and (TgtCfg[4].PipeNum = 4) and (TgtCfg[4].Nentries = 256) and (TgtCfg[4].Flags = 8) and
      (TgtCfg[6].NbytesMax = 16384), 'ath11k qmi flow: the target copy engines of ath11k_target_ce_config_wlan_qca6390');
    Same := SvcCfgLen = 14;
    for Step := 0 to 13 do
      Same := Same and (SvcCfg[Step].ServiceId = Ath11kTargetServiceToCeMapWlanQca6390[Step].ServiceId) and
        (SvcCfg[Step].PipeDir = Ath11kTargetServiceToCeMapWlanQca6390[Step].Direction) and
        (SvcCfg[Step].PipeNum = Ath11kTargetServiceToCeMapWlanQca6390[Step].PipeNumber);
    Check(Same, 'ath11k qmi flow: ath11k_target_service_to_ce_map_wlan_qca6390 sent as it is');
    Check((ShadowRegValid = 0) and (ShadowRegV2Valid = 1) and (ShadowRegV2Len = 36) and (ShadowRegV2[35].Addr = Shadow[35]),
      'ath11k qmi flow: shadow registers v2, at most QMI_WLANFW_MAX_NUM_SHADOW_REG_V2_V01');
  end;
  Check(Model.WlanMode = Ath11kFirmwareModeNormal, 'ath11k qmi flow: mission mode');
  Model.Requests.Clear;
  Check((Ath11kQmiFirmwareStop(Qmi) = 0) and (Model.WlanMode = Ath11kFirmwareModeOff), 'ath11k qmi flow: mode off');
  Ath11kQmiRelease(Qmi);
  Check(Model.Allocations = 0, 'ath11k qmi flow: the DMA memory released');
  Model.Requests.Free;
  Model.Files.Free;
end;

{ ath11k_core_check_smbios on a table of SMBIOS structures (laid out as
  core.h's struct ath11k_smbios_bdf, TAth11kSmbiosBdf). }
procedure TestSmbiosVariant;
var
  Table: array[0..255] of Byte;
  At: Integer;
  Variant: array[0..Ath11kQmiBdfExtStrLength - 1] of Char;
  Alpha2: array[0..1] of Char;

  procedure Add(StructureType, Length, Flag: Byte; Code: Word; Enabled: Byte; const Text: string);
  var
    Bdf: PAth11kSmbiosBdf;
    Index: Integer;
  begin
    Bdf := PAth11kSmbiosBdf(@Table[At]);
    FillChar(Bdf^, SizeOf(Bdf^), 0);
    Bdf^.Hdr[0] := StructureType;
    Bdf^.Hdr[1] := Length;
    Bdf^.CountryCodeFlag := Flag;
    Bdf^.CcCode := Code;
    Bdf^.BdfEnabled := Enabled;
    Inc(At, Length);
    for Index := 1 to System.Length(Text) do
    begin
      Table[At] := Byte(Text[Index]);
      Inc(At);
    end;
    Table[At] := 0;
    Table[At + 1] := 0;
    Inc(At, 2);
  end;

begin
  FillChar(Table, SizeOf(Table), 0);
  At := 0;
  Add(1, 8, 0, 0, 0, 'Vendor');
  Add($F8, SizeOf(TAth11kSmbiosBdf), Ath11kSmbiosCcIso, $5553, 0, 'BDF_Skipped');
  Add($F8, 10, Ath11kSmbiosCcWw, 0, 1, 'BDF_WrongLength');
  Add($F8, SizeOf(TAth11kSmbiosBdf), 0, 0, 1, 'BDF_ACER01');
  Add($F8, SizeOf(TAth11kSmbiosBdf), Ath11kSmbiosCcWw, 0, 1, 'BDF_Second');
  Add(127, 4, 0, 0, 0, '');
  Alpha2[0] := #0;
  Alpha2[1] := #0;
  Ath11kFindSmbiosVariant(@Table[0], At, @Variant[0], SizeOf(Variant), Alpha2);
  Check(StrPas(@Variant[0]) = 'ACER01', 'ath11k smbios: the first BDF_ structure of length 9 gives the variant (' +
    StrPas(@Variant[0]) + ')');
  Check((Alpha2[0] = 'U') and (Alpha2[1] = 'S'), 'ath11k smbios: the country of the structures before it, not after');
  At := 0;
  Add($F8, SizeOf(TAth11kSmbiosBdf), 0, 0, 1, 'BDF_' + StringOfChar('x', 40));
  Add(127, 4, 0, 0, 0, '');
  Ath11kFindSmbiosVariant(@Table[0], At, @Variant[0], SizeOf(Variant), Alpha2);
  Check(StrPas(@Variant[0]) = StringOfChar('x', 31), 'ath11k smbios: a longer name cut as strscpy leaves it');
  At := 0;
  Add($F8, SizeOf(TAth11kSmbiosBdf), 0, 0, 1, 'BDF_bad'#7);
  Add(127, 4, 0, 0, 0, '');
  Ath11kFindSmbiosVariant(@Table[0], At, @Variant[0], SizeOf(Variant), Alpha2);
  Check(Variant[0] = #0, 'ath11k smbios: a name with a control character is refused');
end;


procedure TestQualcommQmiFlow(const FirmwareFolder: string);
begin
  Reports := TStringList.Create;
  BoardFile := ReadFileBytes(FirmwareFolder + '/ath11k/WCN6855/hw2.0/board-2.bin');
  if Length(BoardFile) = 0 then
    BoardFile := ReadFileBytes(GetEnvironmentVariable('HOME') +
      '/Downloads/sources/ath11k-firmware/WCN6855/hw2.0/board-2.bin');
  TestBoardNames;
  TestSmbiosVariant;
  TestBoardFile;
  TestConversation;
  Reports.Free;
end;

end.
