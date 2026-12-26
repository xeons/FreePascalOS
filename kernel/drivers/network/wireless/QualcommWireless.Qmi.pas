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
  ath11k's firmware conversation (Linux 7.3.7's
  drivers/net/wireless/ath/ath11k/qmi.c, the board data search of core.c
  and fw.c, BSD-3-Clause-Clear) over the IPC router (Qualcomm.Qrtr):

  - ath11k_qmi_init_service's lookup of WLFW (0x45, version 1, the
    chip's instance) and ath11k_qmi_driver_event_work's events: server
    arrival (indication register, host capability), the memory request
    (the chunks allocated, ath11k_qmi_alloc_target_mem_chunk's delayed
    answer when a large chunk cannot be had, the memory response), the
    memory ready (target capability, device information for hybrid bus
    chips, regdb.bin for chips with a regulatory database, the board
    data, M3), firmware ready and init done;
  - the board name strings of __ath11k_core_create_board_name and the
    board-2.bin search with its fallbacks (the full name, without the
    variant, the chip id only, then board.bin), the regdb search, the
    BDF download in 6144-byte segments, the ELF check that skips the
    calibration data;
  - firmware-2.bin's AMSS and M3 images when the chip directory has one.

  Pure: the driver gives the waits (which run MHI and so the router),
  the DMA memory and the firmware files. One thread runs it.
}
unit QualcommWireless.Qmi;

{$mode objfpc}
{$pointermath on}

interface

uses
  Qualcomm.QmiEncoding,
  Qualcomm.Qrtr,
  QualcommWireless.HardwareTables,
  QualcommWireless.QmiMessages,
  QualcommWireless.HalDefinitions;

const
  { qmi.c. }
  SleepClockSelectInternalBit = $02;
  HostCstateBit = $04;
  PlatformCapabilityPcieGlobalReset = $08;
  PlatformCapabilityPciePmeD3Cold = $10;
  FirmwareBuildIdMask = 'QC_IMAGE_VERSION_STRING=';
  { hw.h and fw.h. }
  Ath11kFirmwareDirectory = 'ath11k';
  Ath11kBoardMagic = 'QCA-ATH11K-BOARD';
  Ath11kBoardApi2File = 'board-2.bin';
  Ath11kDefaultBoardFile = 'board.bin';
  Ath11kDefaultCalibrationFile = 'caldata.bin';
  Ath11kAmssFile = 'amss.bin';
  Ath11kM3File = 'm3.bin';
  Ath11kRegdbFile = 'regdb.bin';
  Ath11kFirmwareApi2File = 'firmware-2.bin';
  Ath11kFirmwareMagic = 'QCOM-ATH11K-FW';
  Ath11kFirmwareIeTimestamp = 0;
  Ath11kFirmwareIeFeatures = 1;
  Ath11kFirmwareIeAmssImage = 2;
  Ath11kFirmwareIeM3Image = 3;
  Ath11kBoardIeBoard = 0;
  Ath11kBoardIeRegdb = 1;
  Ath11kBoardIeName = 0;
  Ath11kBoardIeData = 1;
  Ath11kBoardNameSize = 200;
  { enum ath11k_bdf_search and ath11k_bdf_name_type. }
  Ath11kBdfSearchDefault = 0;
  Ath11kBdfSearchBusAndBoard = 1;
  Ath11kBdfNameFull = 0;
  Ath11kBdfNameBusName = 1;
  Ath11kBdfNameChipId = 2;
  { enum ath11k_qmi_event_type. }
  Ath11kQmiEventServerArrive = 0;
  Ath11kQmiEventServerExit = 1;
  Ath11kQmiEventRequestMemory = 2;
  Ath11kQmiEventFirmwareMemoryReady = 3;
  Ath11kQmiEventFirmwareReady = 4;
  Ath11kQmiEventColdBootCalibrationStart = 5;
  Ath11kQmiEventColdBootCalibrationDone = 6;
  Ath11kQmiEventFirmwareInitDone = 7;
  Ath11kQmiMaximumEvents = 16;
  Ath11kErrorInvalid = -22;
  Ath11kErrorNoEntry = -2;
  Ath11kErrorNoData = -61;
  Ath11kErrorNoMemory = -12;
  Ath11kErrorTimedOut = -110;

type
  { struct target_mem_chunk. }
  TAth11kTargetMemory = record
    Size: LongWord;
    MemoryType: LongWord;
    PreviousSize: LongWord;
    PreviousType: LongWord;
    Address: Pointer;
    BusAddress: QWord;
  end;

  { struct target_info. }
  TAth11kTargetInformation = record
    ChipId: LongWord;
    ChipFamily: LongWord;
    BoardId: LongWord;
    SocId: LongWord;
    FirmwareVersion: LongWord;
    EepromCalibrationData: LongWord;
    FirmwareBuildTimestamp: array[0..Ath11kQmiWlanfwMaxTimestampLenV01] of Char;
    FirmwareBuildId: array[0..Ath11kQmiWlanfwMaxBuildIdLenV01] of Char;
    BoardDataExtension: array[0..Ath11kQmiBdfExtStrLength - 1] of Char;
  end;

  TAth11kQmiPlatform = record
    Context: Pointer;
    { Runs MHI (and so the router) for up to the time given, returning
      early when something came. }
    Pump: procedure(Context: Pointer; Milliseconds: LongWord);
    Milliseconds: function(Context: Pointer): QWord;
    AllocateDma: function(Context: Pointer; Size: PtrUInt; out BusAddress: QWord): Pointer;
    FreeDma: procedure(Context: Pointer; Memory: Pointer; Size: PtrUInt; BusAddress: QWord);
    { The file under /lib/firmware; false when there is none. }
    LoadFirmware: function(Context: Pointer; Path: PChar; out Data: PByte; out Size: PtrUInt): Boolean;
    ReleaseFirmware: procedure(Context: Pointer; Data: PByte; Size: PtrUInt);
    Report: procedure(Context: Pointer; Text: PChar; Value: Int64);
    { The router's endpoint: send to the MHI IPCR channel. }
    Transmit: TQrtrTransmit;
  end;

  TAth11kQmi = record
    Platform: TAth11kQmiPlatform;
    Parameters: PAth11kHardwareParameters;
    Vendor, Device, SubsystemVendor, SubsystemDevice: Word;
    BdfSearch: LongWord;
    Router: TQrtrRouter;
    Target: TAth11kTargetInformation;
    { ath11k_core_check_smbios's results, from Ath11kQmiCheckSmbios:
      the board data extension and the country (ab->new_alpha2). }
    SmbiosBoardDataExtension: array[0..Ath11kQmiBdfExtStrLength - 1] of Char;
    SmbiosAlpha2: array[0..1] of Char;
    { dev_name of the PCI function ("0000:01:00.0"), for cal-pci-*.bin. }
    DeviceName: array[0..15] of Char;
    TargetMemory: array[0..Ath11kQmiWlanfwMaxNumMemSegV01 - 1] of TAth11kTargetMemory;
    MemorySegmentCount: Integer;
    TargetMemoryDelayed: Boolean;
    TargetMemoryMode: LongWord;
    CalibrationDone: Boolean;
    M3Memory: Pointer;
    M3Bus: QWord;
    M3Size: PtrUInt;
    { firmware-2.bin, when there is one: its AMSS and M3 images. }
    FirmwareFile: PByte;
    FirmwareFileSize: PtrUInt;
    AmssData: PByte;
    AmssSize: PtrUInt;
    M3Data: PByte;
    M3DataSize: PtrUInt;
    Events: array[0..Ath11kQmiMaximumEvents - 1] of LongWord;
    EventCount: Integer;
    Processing: Boolean;
    Failed: Boolean;
    ServerArrived: Boolean;
    FirmwareReady: Boolean;
    InitDone: Boolean;
    Registered: Boolean;
    Recovery: Boolean;
    LastError: Integer;
    Indication: array[0..4095] of Byte;
  end;
  PAth11kQmi = ^TAth11kQmi;

{ ath11k_core_create_firmware_path. }
procedure Ath11kFirmwarePath(Parameters: PAth11kHardwareParameters; FileName: PChar; Buffer: PChar; Size: Integer);
{ __ath11k_core_create_board_name. }
procedure Ath11kBoardName(var Qmi: TAth11kQmi; Buffer: PChar; Size: Integer; WithVariant: Boolean;
  NameType: LongWord);
{ ath11k_core_fetch_board_data_api_n on a file already read: the data of
  the element named Name, 0 or a negative error. }
function Ath11kFindBoardData(Data: PByte; Length: PtrUInt; Name: PChar; IeMatch, NameId, DataId: LongWord;
  out Found: PByte; out FoundLength: PtrUInt): Integer;
{ ath11k_fw_request_firmware_api_n on a file already read. }
function Ath11kParseFirmwareFile(var Qmi: TAth11kQmi; Data: PByte; Length: PtrUInt): Integer;
{ ath11k_qmi_init_service, with firmware-2.bin looked for first
  (ath11k_fw_pre_init). }
function Ath11kQmiInitialize(var Qmi: TAth11kQmi; const Platform: TAth11kQmiPlatform;
  Parameters: PAth11kHardwareParameters; Vendor, Device, SubsystemVendor, SubsystemDevice: Word): Integer;
{ The router's input: call with what the IPCR inbound channel gave. }
procedure Ath11kQmiReceive(var Qmi: TAth11kQmi; Data: PByte; Length: LongWord);
{ ath11k_qmi_driver_event_work: the queued events, in order. }
procedure Ath11kQmiProcessEvents(var Qmi: TAth11kQmi);
{ ath11k_qmi_deinit_service: the memory given to the firmware and M3. }
procedure Ath11kQmiRelease(var Qmi: TAth11kQmi);
{ The AMSS image for MHI: firmware-2.bin's, else nil (amss.bin is the
  driver's to load). }
function Ath11kQmiAmssImage(var Qmi: TAth11kQmi; out Size: PtrUInt): PByte;
{ ath11k_core_check_smbios over the SMBIOS table (dmi_walk): the first
  type 0xF8 structure of length 9 whose string starts BDF_ gives the
  variant; every such structure before it may set the country. }
procedure Ath11kFindSmbiosVariant(Table: PByte; Length: LongWord; Variant: PChar; Capacity: Integer;
  var Alpha2: array of Char);
procedure Ath11kQmiCheckSmbios(var Qmi: TAth11kQmi; Table: PByte; Length: LongWord);
{ ath11k_qmi_firmware_start: wlan_ini (where fw_wmi_diag_event), the WLAN
  configuration (the target copy engines, the service map, the shadow
  registers v2 of chips with supports_shadow_regs) and the mode. }
function Ath11kQmiFirmwareStart(var Qmi: TAth11kQmi; Mode: LongWord; TargetPipes: PAth11kTargetPipe;
  TargetPipeCount: Integer; ServicePipes: PAth11kServicePipe; ServicePipeCount: Integer; Shadow: PLongWord;
  ShadowCount: Integer): Integer;
{ ath11k_qmi_firmware_stop: mode off. }
function Ath11kQmiFirmwareStop(var Qmi: TAth11kQmi): Integer;

implementation

uses
  Runtime.Memory;

const
  QmiHandlers: array[0..4] of TQmiHandler = (
    (MessageType: QmiIndication; MessageId: QmiWlfwRequestMemIndV01;
      Elements: @QmiWlanfwRequestMemIndMsgV01Elements[0]; DecodedSize: SizeOf(TQmiWlanfwRequestMemIndMsgV01)),
    (MessageType: QmiIndication; MessageId: QmiWlfwFwMemReadyIndV01;
      Elements: @QmiWlanfwMemReadyIndMsgV01Elements[0]; DecodedSize: SizeOf(TQmiWlanfwFwMemReadyIndMsgV01)),
    (MessageType: QmiIndication; MessageId: QmiWlfwFwReadyIndV01;
      Elements: @QmiWlanfwFwReadyIndMsgV01Elements[0]; DecodedSize: SizeOf(TQmiWlanfwFwReadyIndMsgV01)),
    (MessageType: QmiIndication; MessageId: QmiWlfwColdBootCalDoneIndV01;
      Elements: @QmiWlanfwColdBootCalDoneIndMsgV01Elements[0];
      DecodedSize: SizeOf(TQmiWlanfwFwColdCalDoneIndMsgV01)),
    (MessageType: QmiIndication; MessageId: QmiWlfwFwInitDoneIndV01;
      Elements: @QmiWlfwFwInitDoneIndMsgV01Elements[0]; DecodedSize: SizeOf(TQmiWlfwFwInitDoneIndMsgV01)));

{ Small string helpers: the kernel has no SysUtils. }

function TextLength(Text: PChar): Integer;
begin
  Result := 0;
  if Text <> nil then
    while Text[Result] <> #0 do
      Inc(Result);
end;

procedure Append(Buffer: PChar; Size: Integer; var Position: Integer; Text: PChar);
begin
  if Text = nil then
    Exit;
  while (Text^ <> #0) and (Position < Size - 1) do
  begin
    Buffer[Position] := Text^;
    Inc(Position);
    Inc(Text);
  end;
  Buffer[Position] := #0;
end;

procedure AppendHex4(Buffer: PChar; Size: Integer; var Position: Integer; Value: Word);
const
  Digits: array[0..15] of Char = '0123456789abcdef';
var
  Text: array[0..4] of Char;
  Index: Integer;
begin
  for Index := 0 to 3 do
    Text[Index] := Digits[(Value shr (12 - 4 * Index)) and $F];
  Text[4] := #0;
  Append(Buffer, Size, Position, @Text[0]);
end;

procedure AppendDecimal(Buffer: PChar; Size: Integer; var Position: Integer; Value: LongInt);
var
  Text: array[0..12] of Char;
  Index, Start: Integer;
  Magnitude: LongWord;
  Swap: Char;
begin
  Index := 0;
  if Value < 0 then
  begin
    Text[0] := '-';
    Index := 1;
    Magnitude := LongWord(-Int64(Value));
  end
  else
    Magnitude := LongWord(Value);
  Start := Index;
  repeat
    Text[Index] := Char(Ord('0') + Magnitude mod 10);
    Magnitude := Magnitude div 10;
    Inc(Index);
  until Magnitude = 0;
  Text[Index] := #0;
  Dec(Index);
  while Start < Index do
  begin
    Swap := Text[Start];
    Text[Start] := Text[Index];
    Text[Index] := Swap;
    Inc(Start);
    Dec(Index);
  end;
  Append(Buffer, Size, Position, @Text[0]);
end;

procedure CopyText(Destination: PChar; Size: Integer; Source: PChar);
var
  Position: Integer;
begin
  Position := 0;
  Destination[0] := #0;
  Append(Destination, Size, Position, Source);
end;

function Align4(Value: PtrUInt): PtrUInt;
begin
  Result := (Value + 3) and not PtrUInt(3);
end;

function ReadLe32(Data: PByte): LongWord;
begin
  Result := Data[0] or (LongWord(Data[1]) shl 8) or (LongWord(Data[2]) shl 16) or (LongWord(Data[3]) shl 24);
end;

procedure Report(var Qmi: TAth11kQmi; Text: PChar; Value: Int64);
begin
  if Assigned(Qmi.Platform.Report) then
    Qmi.Platform.Report(Qmi.Platform.Context, Text, Value);
end;

procedure Ath11kFirmwarePath(Parameters: PAth11kHardwareParameters; FileName: PChar; Buffer: PChar; Size: Integer);
var
  Position: Integer;
begin
  Position := 0;
  Buffer[0] := #0;
  Append(Buffer, Size, Position, Ath11kFirmwareDirectory);
  Append(Buffer, Size, Position, '/');
  Append(Buffer, Size, Position, Parameters^.FirmwareDirectory);
  Append(Buffer, Size, Position, '/');
  Append(Buffer, Size, Position, FileName);
end;

procedure Ath11kBoardName(var Qmi: TAth11kQmi; Buffer: PChar; Size: Integer; WithVariant: Boolean;
  NameType: LongWord);
var
  Position: Integer;
  Variant: array[0..9 + Ath11kQmiBdfExtStrLength - 1] of Char;
  VariantPosition: Integer;
begin
  Variant[0] := #0;
  VariantPosition := 0;
  if WithVariant and (Qmi.Target.BoardDataExtension[0] <> #0) then
  begin
    Append(@Variant[0], SizeOf(Variant), VariantPosition, ',variant=');
    Append(@Variant[0], SizeOf(Variant), VariantPosition, @Qmi.Target.BoardDataExtension[0]);
  end;
  Position := 0;
  Buffer[0] := #0;
  Append(Buffer, Size, Position, 'bus=pci');
  if Qmi.BdfSearch = Ath11kBdfSearchBusAndBoard then
    case NameType of
      Ath11kBdfNameFull:
        begin
          Append(Buffer, Size, Position, ',vendor=');
          AppendHex4(Buffer, Size, Position, Qmi.Vendor);
          Append(Buffer, Size, Position, ',device=');
          AppendHex4(Buffer, Size, Position, Qmi.Device);
          Append(Buffer, Size, Position, ',subsystem-vendor=');
          AppendHex4(Buffer, Size, Position, Qmi.SubsystemVendor);
          Append(Buffer, Size, Position, ',subsystem-device=');
          AppendHex4(Buffer, Size, Position, Qmi.SubsystemDevice);
          Append(Buffer, Size, Position, ',qmi-chip-id=');
          AppendDecimal(Buffer, Size, Position, LongInt(Qmi.Target.ChipId));
          Append(Buffer, Size, Position, ',qmi-board-id=');
          AppendDecimal(Buffer, Size, Position, LongInt(Qmi.Target.BoardId));
          Append(Buffer, Size, Position, @Variant[0]);
        end;
      Ath11kBdfNameBusName:
        ;
      Ath11kBdfNameChipId:
        begin
          Append(Buffer, Size, Position, ',qmi-chip-id=');
          AppendDecimal(Buffer, Size, Position, LongInt(Qmi.Target.ChipId));
        end;
    end
  else
  begin
    Append(Buffer, Size, Position, ',qmi-chip-id=');
    AppendDecimal(Buffer, Size, Position, LongInt(Qmi.Target.ChipId));
    Append(Buffer, Size, Position, ',qmi-board-id=');
    AppendDecimal(Buffer, Size, Position, LongInt(Qmi.Target.BoardId));
    Append(Buffer, Size, Position, @Variant[0]);
  end;
end;

{ ath11k_core_parse_bd_ie_board. }
function ParseBoardElements(Data: PByte; Length: PtrUInt; Name: PChar; NameId, DataId: LongWord;
  out Found: PByte; out FoundLength: PtrUInt): Integer;
var
  ElementId: LongWord;
  ElementLength, NameLength: PtrUInt;
  NameMatch: Boolean;
begin
  Found := nil;
  FoundLength := 0;
  NameMatch := False;
  NameLength := TextLength(Name);
  while Length > 8 do
  begin
    ElementId := ReadLe32(Data);
    ElementLength := ReadLe32(Data + 4);
    Dec(Length, 8);
    Inc(Data, 8);
    if Length < Align4(ElementLength) then
      Exit(Ath11kErrorInvalid);
    if ElementId = NameId then
    begin
      if (ElementLength = NameLength) and MemoryIsEqual(Data, Name, NameLength) then
        NameMatch := True;
    end
    else if ElementId = DataId then
    begin
      if NameMatch then
      begin
        Found := Data;
        FoundLength := ElementLength;
        Exit(0);
      end;
    end;
    ElementLength := Align4(ElementLength);
    Dec(Length, ElementLength);
    Inc(Data, ElementLength);
  end;
  Result := Ath11kErrorNoEntry;
end;

function Ath11kFindBoardData(Data: PByte; Length: PtrUInt; Name: PChar; IeMatch, NameId, DataId: LongWord;
  out Found: PByte; out FoundLength: PtrUInt): Integer;
var
  MagicLength, ElementLength: PtrUInt;
  ElementId: LongWord;
begin
  Found := nil;
  FoundLength := 0;
  MagicLength := TextLength(Ath11kBoardMagic) + 1;
  if (Length < MagicLength) or not MemoryIsEqual(Data, PChar(Ath11kBoardMagic), MagicLength) then
    Exit(Ath11kErrorInvalid);
  MagicLength := Align4(MagicLength);
  if Length < MagicLength then
    Exit(Ath11kErrorInvalid);
  Inc(Data, MagicLength);
  Dec(Length, MagicLength);
  while Length > 8 do
  begin
    ElementId := ReadLe32(Data);
    ElementLength := ReadLe32(Data + 4);
    Dec(Length, 8);
    Inc(Data, 8);
    if Length < Align4(ElementLength) then
      Exit(Ath11kErrorInvalid);
    if ElementId = IeMatch then
    begin
      Result := ParseBoardElements(Data, ElementLength, Name, NameId, DataId, Found, FoundLength);
      if Result = 0 then
        Break;
      if Result <> Ath11kErrorNoEntry then
        Exit;
    end;
    ElementLength := Align4(ElementLength);
    Dec(Length, ElementLength);
    Inc(Data, ElementLength);
  end;
  if (Found = nil) or (FoundLength = 0) then
    Exit(Ath11kErrorNoData);
  Result := 0;
end;

function Ath11kParseFirmwareFile(var Qmi: TAth11kQmi; Data: PByte; Length: PtrUInt): Integer;
var
  MagicLength, ElementLength: PtrUInt;
  ElementId: LongWord;
begin
  MagicLength := TextLength(Ath11kFirmwareMagic) + 1;
  if (Length < MagicLength) or not MemoryIsEqual(Data, PChar(Ath11kFirmwareMagic), MagicLength) then
    Exit(Ath11kErrorInvalid);
  MagicLength := Align4(MagicLength);
  if MagicLength > Length then
    Exit(Ath11kErrorInvalid);
  Dec(Length, MagicLength);
  Inc(Data, MagicLength);
  while Length > 8 do
  begin
    ElementId := ReadLe32(Data);
    ElementLength := ReadLe32(Data + 4);
    Dec(Length, 8);
    Inc(Data, 8);
    if Length < ElementLength then
      Exit(Ath11kErrorInvalid);
    case ElementId of
      Ath11kFirmwareIeAmssImage:
        begin
          Qmi.AmssData := Data;
          Qmi.AmssSize := ElementLength;
        end;
      Ath11kFirmwareIeM3Image:
        begin
          Qmi.M3Data := Data;
          Qmi.M3DataSize := ElementLength;
        end;
    end;
    ElementLength := Align4(ElementLength);
    if ElementLength > Length then
      Break;
    Dec(Length, ElementLength);
    Inc(Data, ElementLength);
  end;
  Result := 0;
end;

function LoadFile(var Qmi: TAth11kQmi; FileName: PChar; out Data: PByte; out Size: PtrUInt): Boolean;
var
  Path: array[0..99] of Char;
begin
  Ath11kFirmwarePath(Qmi.Parameters, FileName, @Path[0], SizeOf(Path));
  Data := nil;
  Size := 0;
  Result := Qmi.Platform.LoadFirmware(Qmi.Platform.Context, @Path[0], Data, Size);
end;

procedure ReleaseFile(var Qmi: TAth11kQmi; Data: PByte; Size: PtrUInt);
begin
  if Data <> nil then
    Qmi.Platform.ReleaseFirmware(Qmi.Platform.Context, Data, Size);
end;

procedure PostEvent(var Qmi: TAth11kQmi; Event: LongWord);
begin
  if Qmi.EventCount < Ath11kQmiMaximumEvents then
  begin
    Qmi.Events[Qmi.EventCount] := Event;
    Inc(Qmi.EventCount);
  end;
end;

{ The router's callbacks. }

procedure ServerChanged(Context: Pointer; Arrived: Boolean; const Server: TQrtrServer);
var
  Qmi: PAth11kQmi;
begin
  Qmi := PAth11kQmi(Context);
  if Arrived then
  begin
    { ath11k_qmi_ops_new_server. }
    QmiConnect(Qmi^.Router, Server.Node, Server.Port);
    PostEvent(Qmi^, Ath11kQmiEventServerArrive);
  end
  else
    PostEvent(Qmi^, Ath11kQmiEventServerExit);
end;

function RouterTransmit(Context: Pointer; Data: PByte; Length: LongWord): Integer;
var
  Qmi: PAth11kQmi;
begin
  Qmi := PAth11kQmi(Context);
  Result := Qmi^.Platform.Transmit(Qmi^.Platform.Context, Data, Length);
end;

procedure MemoryRequest(var Qmi: TAth11kQmi; Message: PQmiWlanfwRequestMemIndMsgV01); forward;

procedure IndicationReceived(Context: Pointer; MessageId: LongWord; Message: Pointer);
var
  Qmi: PAth11kQmi;
begin
  Qmi := PAth11kQmi(Context);
  case MessageId of
    QmiWlfwRequestMemIndV01:
      MemoryRequest(Qmi^, PQmiWlanfwRequestMemIndMsgV01(Message));
    QmiWlfwFwMemReadyIndV01:
      PostEvent(Qmi^, Ath11kQmiEventFirmwareMemoryReady);
    QmiWlfwFwReadyIndV01:
      begin
        Qmi^.CalibrationDone := True;
        PostEvent(Qmi^, Ath11kQmiEventFirmwareReady);
      end;
    QmiWlfwColdBootCalDoneIndV01:
      Qmi^.CalibrationDone := True;
    QmiWlfwFwInitDoneIndV01:
      PostEvent(Qmi^, Ath11kQmiEventFirmwareInitDone);
  end;
end;

{ qmi_txn_init, qmi_send_request and qmi_txn_wait with
  ATH11K_QMI_WLANFW_TIMEOUT_MS; the response's result checked. }
function Request(var Qmi: TAth11kQmi; MessageId, MaximumLength: LongWord; RequestElements: PQmiElementInfo;
  RequestMessage: Pointer; ResponseElements: PQmiElementInfo; ResponseMessage: Pointer;
  Name: PChar): Integer;
var
  Transaction: PQmiTransaction;
  Deadline: QWord;
  Response: ^TQmiResponseTypeV01;
begin
  Transaction := QmiTransactionInitialize(Qmi.Router, ResponseElements, ResponseMessage);
  if Transaction = nil then
    Exit(Ath11kErrorNoMemory);
  Deadline := Qmi.Platform.Milliseconds(Qmi.Platform.Context) + Ath11kQmiWlanfwTimeoutMs;
  repeat
    Result := QmiSendRequest(Qmi.Router, Transaction, MessageId, MaximumLength, RequestElements, RequestMessage);
    if Result <> QrtrErrorTryAgain then
      Break;
    { qrtr_tx_wait: until RESUME_TX. }
    Qmi.Platform.Pump(Qmi.Platform.Context, 10);
  until Qmi.Platform.Milliseconds(Qmi.Platform.Context) >= Deadline;
  if Result < 0 then
  begin
    QmiTransactionCancel(Qmi.Router, Transaction);
    Report(Qmi, Name, Result);
    Exit;
  end;
  while not Transaction^.Completed and (Qmi.Platform.Milliseconds(Qmi.Platform.Context) < Deadline) do
    Qmi.Platform.Pump(Qmi.Platform.Context, 10);
  if not Transaction^.Completed then
    Result := Ath11kErrorTimedOut
  else
    Result := Transaction^.Result;
  QmiTransactionCancel(Qmi.Router, Transaction);
  if Result < 0 then
  begin
    Report(Qmi, Name, Result);
    Exit;
  end;
  Response := ResponseMessage;
  if Response^.Result <> QmiResultSuccess then
  begin
    Report(Qmi, Name, Int64(Response^.Result) shl 16 or Response^.Error);
    Exit(Ath11kErrorInvalid);
  end;
  Result := 0;
end;

function IndicationRegister(var Qmi: TAth11kQmi): Integer;
var
  Message: TQmiWlanfwIndRegisterReqMsgV01;
  Response: TQmiWlanfwIndRegisterRespMsgV01;
begin
  ZeroMemory(@Message, SizeOf(Message));
  ZeroMemory(@Response, SizeOf(Response));
  Message.ClientIdValid := 1;
  Message.ClientId := QmiWlanfwClientId;
  Message.FwReadyEnableValid := 1;
  Message.FwReadyEnable := 1;
  Message.CalDoneEnableValid := 1;
  Message.CalDoneEnable := 1;
  Message.FwInitDoneEnableValid := 1;
  Message.FwInitDoneEnable := 1;
  Message.PinConnectResultEnableValid := 0;
  Message.PinConnectResultEnable := 0;
  if not Qmi.Parameters^.FixedFirmwareMemory then
  begin
    Message.RequestMemEnableValid := 1;
    Message.RequestMemEnable := 1;
    Message.FwMemReadyEnableValid := 1;
    Message.FwMemReadyEnable := 1;
  end;
  Result := Request(Qmi, QmiWlanfwIndRegisterReqV01, QmiWlanfwIndRegisterReqMsgV01MaxLen,
    @QmiWlanfwIndRegisterReqMsgV01Elements[0], @Message, @QmiWlanfwIndRegisterRespMsgV01Elements[0], @Response,
    'ath11k: indication register failed');
end;

function HostCapability(var Qmi: TAth11kQmi): Integer;
var
  Message: TQmiWlanfwHostCapReqMsgV01;
  Response: TQmiWlanfwHostCapRespMsgV01;
begin
  ZeroMemory(@Message, SizeOf(Message));
  ZeroMemory(@Response, SizeOf(Response));
  Message.NumClientsValid := 1;
  Message.NumClients := 1;
  Message.MemCfgMode := Qmi.TargetMemoryMode;
  Message.MemCfgModeValid := 1;
  Message.BdfSupportValid := 1;
  Message.BdfSupport := 1;
  if Qmi.Parameters^.M3FirmwareSupport then
  begin
    Message.M3SupportValid := 1;
    Message.M3Support := 1;
    Message.M3CacheSupportValid := 1;
    Message.M3CacheSupport := 1;
  end;
  Message.CalDoneValid := 1;
  Message.CalDone := Ord(Qmi.CalibrationDone);
  if Qmi.Parameters^.InternalSleepClock then
  begin
    Message.NmModemValid := 1;
    Message.NmModem := Message.NmModem or HostCstateBit or SleepClockSelectInternalBit;
  end;
  if Qmi.Parameters^.GlobalReset then
    Message.NmModem := Message.NmModem or PlatformCapabilityPcieGlobalReset;
  Message.NmModem := Message.NmModem or PlatformCapabilityPciePmeD3Cold;
  Result := Request(Qmi, QmiWlanfwHostCapReqV01, QmiWlanfwHostCapReqMsgV01MaxLen,
    @QmiWlanfwHostCapReqMsgV01Elements[0], @Message, @QmiWlanfwHostCapRespMsgV01Elements[0], @Response,
    'ath11k: host capability request failed');
end;

procedure FreeTargetMemory(var Qmi: TAth11kQmi);
var
  Index: Integer;
begin
  for Index := 0 to Qmi.MemorySegmentCount - 1 do
    with Qmi.TargetMemory[Index] do
      if Address <> nil then
      begin
        Qmi.Platform.FreeDma(Qmi.Platform.Context, Address, PreviousSize, BusAddress);
        Address := nil;
      end;
end;

{ ath11k_qmi_alloc_target_mem_chunk. }
function AllocateTargetMemory(var Qmi: TAth11kQmi): Integer;
var
  Index: Integer;
  Chunk: ^TAth11kTargetMemory;
begin
  Qmi.TargetMemoryDelayed := False;
  for Index := 0 to Qmi.MemorySegmentCount - 1 do
  begin
    Chunk := @Qmi.TargetMemory[Index];
    if Chunk^.Address <> nil then
    begin
      if (Chunk^.PreviousType = Chunk^.MemoryType) and (Chunk^.PreviousSize = Chunk^.Size) then
        Continue;
      if Qmi.MemorySegmentCount <= Ath11kQmiFwMemReqSegmentCnt then
      begin
        Qmi.TargetMemoryDelayed := True;
        Exit(0);
      end;
      Qmi.Platform.FreeDma(Qmi.Platform.Context, Chunk^.Address, Chunk^.PreviousSize, Chunk^.BusAddress);
      Chunk^.Address := nil;
    end;
    Chunk^.Address := Qmi.Platform.AllocateDma(Qmi.Platform.Context, Chunk^.Size, Chunk^.BusAddress);
    if Chunk^.Address = nil then
    begin
      if Qmi.MemorySegmentCount <= Ath11kQmiFwMemReqSegmentCnt then
      begin
        FreeTargetMemory(Qmi);
        Qmi.TargetMemoryDelayed := True;
        Exit(0);
      end;
      Report(Qmi, 'ath11k: no DMA memory for the firmware, bytes', Chunk^.Size);
      Exit(Ath11kErrorInvalid);
    end;
    Chunk^.PreviousType := Chunk^.MemoryType;
    Chunk^.PreviousSize := Chunk^.Size;
  end;
  Result := 0;
end;

{ ath11k_qmi_msg_mem_request_cb. }
procedure MemoryRequest(var Qmi: TAth11kQmi; Message: PQmiWlanfwRequestMemIndMsgV01);
var
  Index, Count: Integer;
begin
  if (Message^.MemSegLen = 0) or (Message^.MemSegLen > Ath11kQmiWlanfwMaxNumMemSegV01) then
    Report(Qmi, 'ath11k: invalid memory segment length', Message^.MemSegLen);
  Count := Message^.MemSegLen;
  if Count > Ath11kQmiWlanfwMaxNumMemSegV01 then
    Count := Ath11kQmiWlanfwMaxNumMemSegV01;
  Qmi.MemorySegmentCount := Count;
  for Index := 0 to Count - 1 do
  begin
    Qmi.TargetMemory[Index].MemoryType := LongWord(Message^.MemSeg[Index].Kind);
    Qmi.TargetMemory[Index].Size := Message^.MemSeg[Index].Size;
  end;
  { No fixed memory regions on PCI (ATH11K_FLAG_FIXED_MEM_RGN is a
    device tree property). }
  if AllocateTargetMemory(Qmi) <> 0 then
    Exit;
  PostEvent(Qmi, Ath11kQmiEventRequestMemory);
end;

{ ath11k_qmi_respond_fw_mem_request. }
function RespondMemory(var Qmi: TAth11kQmi): Integer;
var
  Message: ^TQmiWlanfwRespondMemReqMsgV01;
  Response: TQmiWlanfwRespondMemRespMsgV01;
  Delayed: Boolean;
  Index: Integer;
  Space: array[0..SizeOf(TQmiWlanfwRespondMemReqMsgV01) - 1] of Byte;
begin
  Message := @Space[0];
  ZeroMemory(Message, SizeOf(Message^));
  ZeroMemory(@Response, SizeOf(Response));
  Delayed := not Qmi.Parameters^.FixedMemoryRegion and Qmi.TargetMemoryDelayed;
  if not Delayed then
  begin
    Message^.MemSegLen := Qmi.MemorySegmentCount;
    for Index := 0 to Qmi.MemorySegmentCount - 1 do
    begin
      Message^.MemSeg[Index].Addr := Qmi.TargetMemory[Index].BusAddress;
      Message^.MemSeg[Index].Size := Qmi.TargetMemory[Index].Size;
      Message^.MemSeg[Index].Kind := LongInt(Qmi.TargetMemory[Index].MemoryType);
    end;
  end;
  Result := Request(Qmi, QmiWlanfwRespondMemReqV01, QmiWlanfwRespondMemReqMsgV01MaxLen,
    @QmiWlanfwRespondMemReqMsgV01Elements[0], Message, @QmiWlanfwRespondMemRespMsgV01Elements[0], @Response,
    'ath11k: memory response failed');
  { The error response is expected when the memory was delayed. }
  if (Result = Ath11kErrorInvalid) and Delayed and (Response.Resp.Error = 0) then
    Result := 0;
end;

function StartsWith(Text, Prefix: PChar): Boolean;
begin
  while Prefix^ <> #0 do
  begin
    if Text^ <> Prefix^ then
      Exit(False);
    Inc(Text);
    Inc(Prefix);
  end;
  Result := True;
end;

{ ath11k_qmi_request_target_cap. }
function TargetCapability(var Qmi: TAth11kQmi): Integer;
var
  Message: TQmiWlanfwCapReqMsgV01;
  Response: TQmiWlanfwCapRespMsgV01;
  BuildId: PChar;
begin
  ZeroMemory(@Message, SizeOf(Message));
  ZeroMemory(@Response, SizeOf(Response));
  Result := Request(Qmi, QmiWlanfwCapReqV01, QmiWlanfwCapReqMsgV01MaxLen, @QmiWlanfwCapReqMsgV01Elements[0],
    @Message, @QmiWlanfwCapRespMsgV01Elements[0], @Response, 'ath11k: target capability request failed');
  if Result < 0 then
    Exit;
  if Response.ChipInfoValid <> 0 then
  begin
    Qmi.Target.ChipId := Response.ChipInfo.ChipId;
    Qmi.Target.ChipFamily := Response.ChipInfo.ChipFamily;
  end;
  if Response.BoardInfoValid <> 0 then
    Qmi.Target.BoardId := Response.BoardInfo.BoardId
  else
    Qmi.Target.BoardId := $FF;
  if Response.SocInfoValid <> 0 then
    Qmi.Target.SocId := Response.SocInfo.SocId;
  if Response.FwVersionInfoValid <> 0 then
  begin
    Qmi.Target.FirmwareVersion := Response.FwVersionInfo.FwVersion;
    CopyText(@Qmi.Target.FirmwareBuildTimestamp[0], SizeOf(Qmi.Target.FirmwareBuildTimestamp),
      @Response.FwVersionInfo.FwBuildTimestamp[0]);
  end;
  if Response.FwBuildIdValid <> 0 then
    CopyText(@Qmi.Target.FirmwareBuildId[0], SizeOf(Qmi.Target.FirmwareBuildId), @Response.FwBuildId[0]);
  if Response.EepromReadTimeoutValid <> 0 then
    Qmi.Target.EepromCalibrationData := Response.EepromReadTimeout;
  BuildId := @Qmi.Target.FirmwareBuildId[0];
  if StartsWith(BuildId, FirmwareBuildIdMask) then
    Inc(BuildId, TextLength(FirmwareBuildIdMask));
  Report(Qmi, 'ath11k: chip_id', Qmi.Target.ChipId);
  Report(Qmi, 'ath11k: chip_family', Qmi.Target.ChipFamily);
  Report(Qmi, 'ath11k: board_id', Qmi.Target.BoardId);
  Report(Qmi, 'ath11k: soc_id', Qmi.Target.SocId);
  Report(Qmi, 'ath11k: fw_version', Qmi.Target.FirmwareVersion);
  Report(Qmi, @Qmi.Target.FirmwareBuildTimestamp[0], -1);
  Report(Qmi, BuildId, -1);
  { ath11k_core_check_smbios (read at probe, Ath11kQmiCheckSmbios);
    ath11k_core_check_dt: no device tree on PCI. }
  CopyMemory(@Qmi.Target.BoardDataExtension[0], @Qmi.SmbiosBoardDataExtension[0],
    SizeOf(Qmi.Target.BoardDataExtension));
end;

{ ath11k_qmi_load_file_target_mem (no fixed BDF address on PCI). }
function LoadFileTargetMemory(var Qmi: TAth11kQmi; Data: PByte; Length: LongWord; FileType: Byte): Integer;
var
  Message: ^TQmiWlanfwBdfDownloadReqMsgV01;
  Response: TQmiWlanfwBdfDownloadRespMsgV01;
  Remaining: LongWord;
  Space: array[0..SizeOf(TQmiWlanfwBdfDownloadReqMsgV01) - 1] of Byte;
begin
  Message := @Space[0];
  ZeroMemory(Message, SizeOf(Message^));
  Remaining := Length;
  Result := 0;
  while Remaining <> 0 do
  begin
    ZeroMemory(@Response, SizeOf(Response));
    Message^.Valid := 1;
    Message^.FileIdValid := 1;
    Message^.FileId := Qmi.Target.BoardId;
    Message^.TotalSizeValid := 1;
    Message^.TotalSize := Remaining;
    Message^.SegIdValid := 1;
    Message^.DataValid := 1;
    Message^.BdfType := FileType;
    Message^.BdfTypeValid := 1;
    Message^.EndValid := 1;
    Message^.Final := 0;
    if Remaining > QmiWlanfwMaxDataSizeV01 then
      Message^.DataLen := QmiWlanfwMaxDataSizeV01
    else
    begin
      Message^.DataLen := Remaining;
      Message^.Final := 1;
    end;
    if Qmi.Parameters^.FixedBoardDataAddress or (FileType = Ath11kQmiFileTypeEeprom) then
    begin
      Message^.DataValid := 0;
      Message^.Final := 1;
      Message^.DataLen := Ath11kQmiMaxBdfFileNameSize;
    end
    else
      CopyMemory(@Message^.Data[0], Data, Message^.DataLen);
    Result := Request(Qmi, QmiWlanfwBdfDownloadReqV01, QmiWlanfwBdfDownloadReqMsgV01MaxLen,
      @QmiWlanfwBdfDownloadReqMsgV01Elements[0], Message, @QmiWlanfwBdfDownloadRespMsgV01Elements[0], @Response,
      'ath11k: board data download failed');
    if Result < 0 then
      Exit;
    if Qmi.Parameters^.FixedBoardDataAddress or (FileType = Ath11kQmiFileTypeEeprom) then
      Remaining := 0
    else
    begin
      Dec(Remaining, Message^.DataLen);
      Inc(Data, Message^.DataLen);
      Inc(Message^.SegId);
    end;
  end;
end;

{ ath11k_core_fetch_board_data_api_n with its file. }
function FetchBoardData(var Qmi: TAth11kQmi; var FileData: PByte; var FileSize: PtrUInt; Name: PChar;
  IeMatch: LongWord; out Found: PByte; out FoundLength: PtrUInt): Integer;
begin
  Found := nil;
  FoundLength := 0;
  if FileData = nil then
    if not LoadFile(Qmi, Ath11kBoardApi2File, FileData, FileSize) then
      Exit(Ath11kErrorNoEntry);
  Result := Ath11kFindBoardData(FileData, FileSize, Name, IeMatch, Ath11kBoardIeName, Ath11kBoardIeData, Found,
    FoundLength);
end;

{ ath11k_qmi_load_bdf_qmi with ath11k_core_fetch_bdf and
  ath11k_core_fetch_regdb. }
function LoadBoardData(var Qmi: TAth11kQmi; Regdb: Boolean): Integer;
var
  Name, Fallback: array[0..Ath11kBoardNameSize - 1] of Char;
  FileData, Data, SingleFile: PByte;
  FileSize, DataLength, SingleSize: PtrUInt;
  BdfType: Byte;
  Size: LongWord;
  CalibrationName: array[0..Ath11kQmiMaxBdfFileNameSize - 1] of Char;
  Position: Integer;
begin
  FileData := nil;
  FileSize := 0;
  SingleFile := nil;
  SingleSize := 0;
  Ath11kBoardName(Qmi, @Name[0], SizeOf(Name), True, Ath11kBdfNameFull);
  if Regdb then
  begin
    Result := FetchBoardData(Qmi, FileData, FileSize, @Name[0], Ath11kBoardIeRegdb, Data, DataLength);
    if Result <> 0 then
    begin
      Ath11kBoardName(Qmi, @Fallback[0], SizeOf(Fallback), False, Ath11kBdfNameBusName);
      Result := FetchBoardData(Qmi, FileData, FileSize, @Fallback[0], Ath11kBoardIeRegdb, Data, DataLength);
    end;
  end
  else
  begin
    Result := FetchBoardData(Qmi, FileData, FileSize, @Name[0], Ath11kBoardIeBoard, Data, DataLength);
    if Result <> 0 then
    begin
      Ath11kBoardName(Qmi, @Fallback[0], SizeOf(Fallback), False, Ath11kBdfNameFull);
      Result := FetchBoardData(Qmi, FileData, FileSize, @Fallback[0], Ath11kBoardIeBoard, Data, DataLength);
    end;
    if Result <> 0 then
    begin
      Ath11kBoardName(Qmi, @Fallback[0], SizeOf(Fallback), False, Ath11kBdfNameChipId);
      Result := FetchBoardData(Qmi, FileData, FileSize, @Fallback[0], Ath11kBoardIeBoard, Data, DataLength);
    end;
  end;
  if Result <> 0 then
  begin
    { board.bin or regdb.bin on their own (board data API 1). }
    if Regdb then
      Result := Ord(not LoadFile(Qmi, Ath11kRegdbFile, SingleFile, SingleSize))
    else
      Result := Ord(not LoadFile(Qmi, Ath11kDefaultBoardFile, SingleFile, SingleSize));
    if Result <> 0 then
    begin
      ReleaseFile(Qmi, FileData, FileSize);
      Report(Qmi, 'ath11k: no board data for', -1);
      Report(Qmi, @Name[0], -1);
      Exit(Ath11kErrorNoEntry);
    end;
    Data := SingleFile;
    DataLength := SingleSize;
  end;
  if Regdb then
    BdfType := Ath11kQmiBdfTypeRegdb
  else if (DataLength >= 4) and (Data[0] = $7F) and (Data[1] = Ord('E')) and (Data[2] = Ord('L')) and
    (Data[3] = Ord('F')) then
    BdfType := Ath11kQmiBdfTypeElf
  else
    BdfType := Ath11kQmiBdfTypeBin;
  Size := Qmi.Parameters^.BoardSize;
  if DataLength < Size then
    Size := DataLength;
  Result := LoadFileTargetMemory(Qmi, Data, Size, BdfType);
  ReleaseFile(Qmi, FileData, FileSize);
  ReleaseFile(Qmi, SingleFile, SingleSize);
  if (Result < 0) or (BdfType = Ath11kQmiBdfTypeElf) or (BdfType = Ath11kQmiBdfTypeRegdb) then
    Exit;
  { The calibration data: from the EEPROM, or cal-pci-<device>.bin
    (the PCI address, Qmi.DeviceName) and then caldata.bin. }
  if Qmi.Target.EepromCalibrationData <> 0 then
  begin
    ZeroMemory(@CalibrationName[0], SizeOf(CalibrationName));
    Result := LoadFileTargetMemory(Qmi, @CalibrationName[0], Ath11kQmiMaxBdfFileNameSize,
      Ath11kQmiFileTypeEeprom);
    Exit;
  end;
  { cal-<bus>-<id>.bin, then caldata.bin. }
  ZeroMemory(@CalibrationName[0], SizeOf(CalibrationName));
  Position := 0;
  Append(@CalibrationName[0], SizeOf(CalibrationName), Position, 'cal-pci-');
  Append(@CalibrationName[0], SizeOf(CalibrationName), Position, @Qmi.DeviceName[0]);
  Append(@CalibrationName[0], SizeOf(CalibrationName), Position, '.bin');
  if ((Qmi.DeviceName[0] = #0) or not LoadFile(Qmi, @CalibrationName[0], SingleFile, SingleSize)) and
    not LoadFile(Qmi, Ath11kDefaultCalibrationFile, SingleFile, SingleSize) then
  begin
    Report(Qmi, 'ath11k: no calibration data file', -1);
    Exit(Ath11kErrorNoEntry);
  end;
  Size := Qmi.Parameters^.BoardSize;
  if SingleSize < Size then
    Size := SingleSize;
  Result := LoadFileTargetMemory(Qmi, SingleFile, Size, Ath11kQmiFileTypeCaldata);
  ReleaseFile(Qmi, SingleFile, SingleSize);
end;

{ ath11k_qmi_m3_load and ath11k_qmi_wlanfw_m3_info_send. }
function M3Information(var Qmi: TAth11kQmi): Integer;
var
  Message: TQmiWlanfwM3InfoReqMsgV01;
  Response: TQmiWlanfwM3InfoRespMsgV01;
  Data: PByte;
  Size: PtrUInt;
  Loaded: Boolean;
begin
  ZeroMemory(@Message, SizeOf(Message));
  ZeroMemory(@Response, SizeOf(Response));
  if Qmi.Parameters^.M3FirmwareSupport then
  begin
    if Qmi.M3Memory = nil then
    begin
      Loaded := False;
      if (Qmi.M3Data <> nil) and (Qmi.M3DataSize > 0) then
      begin
        Data := Qmi.M3Data;
        Size := Qmi.M3DataSize;
      end
      else
      begin
        if not LoadFile(Qmi, Ath11kM3File, Data, Size) then
        begin
          Report(Qmi, 'ath11k: no m3.bin', -1);
          Exit(Ath11kErrorNoEntry);
        end;
        Loaded := True;
      end;
      Qmi.M3Memory := Qmi.Platform.AllocateDma(Qmi.Platform.Context, Size, Qmi.M3Bus);
      if Qmi.M3Memory = nil then
      begin
        if Loaded then
          ReleaseFile(Qmi, Data, Size);
        Exit(Ath11kErrorNoMemory);
      end;
      CopyMemory(Qmi.M3Memory, Data, Size);
      Qmi.M3Size := Size;
      if Loaded then
        ReleaseFile(Qmi, Data, Size);
    end;
    Message.Addr := Qmi.M3Bus;
    Message.Size := Qmi.M3Size;
  end;
  Result := Request(Qmi, QmiWlanfwM3InfoReqV01, QmiWlanfwM3InfoReqMsgV01MaxMsgLen,
    @QmiWlanfwM3InfoReqMsgV01Elements[0], @Message, @QmiWlanfwM3InfoRespMsgV01Elements[0], @Response,
    'ath11k: M3 information request failed');
end;

{ ath11k_qmi_event_load_bdf. }
function EventLoadBoardData(var Qmi: TAth11kQmi): Integer;
begin
  Result := TargetCapability(Qmi);
  if Result < 0 then
    Exit;
  { ath11k_qmi_request_device_info is for hybrid bus chips only, which
    are not on PCI. }
  if Qmi.Parameters^.HybridBusType then
    Exit(Ath11kErrorInvalid);
  if Qmi.Parameters^.SupportsRegulatoryDatabase then
    LoadBoardData(Qmi, True);
  Result := LoadBoardData(Qmi, False);
end;

function Ath11kQmiInitialize(var Qmi: TAth11kQmi; const Platform: TAth11kQmiPlatform;
  Parameters: PAth11kHardwareParameters; Vendor, Device, SubsystemVendor, SubsystemDevice: Word): Integer;
begin
  ZeroMemory(@Qmi, SizeOf(Qmi));
  Qmi.Platform := Platform;
  Qmi.Parameters := Parameters;
  Qmi.Vendor := Vendor;
  Qmi.Device := Device;
  Qmi.SubsystemVendor := SubsystemVendor;
  Qmi.SubsystemDevice := SubsystemDevice;
  { ath11k_pci_probe: WCN6855 searches by bus and board. }
  if Device = $1103 then
    Qmi.BdfSearch := Ath11kBdfSearchBusAndBoard;
  Qmi.TargetMemoryMode := Parameters^.FirmwareMemoryMode;
  { ath11k_fw_pre_init: firmware-2.bin when the directory has one. }
  if LoadFile(Qmi, Ath11kFirmwareApi2File, Qmi.FirmwareFile, Qmi.FirmwareFileSize) then
    if Ath11kParseFirmwareFile(Qmi, Qmi.FirmwareFile, Qmi.FirmwareFileSize) <> 0 then
    begin
      ReleaseFile(Qmi, Qmi.FirmwareFile, Qmi.FirmwareFileSize);
      Qmi.FirmwareFile := nil;
      Qmi.AmssData := nil;
      Qmi.M3Data := nil;
    end;
  QrtrInitialize(Qmi.Router, @Qmi, @RouterTransmit, @ServerChanged);
  QmiSetHandlers(Qmi.Router, @QmiHandlers[0], Length(QmiHandlers), @IndicationReceived, @Qmi.Indication[0],
    SizeOf(Qmi.Indication));
  Result := QmiAddLookup(Qmi.Router, QmiServiceWlanFirmware, Ath11kQmiWlfwServiceVersV01,
    Parameters^.QmiServiceInstance);
end;

procedure Ath11kQmiReceive(var Qmi: TAth11kQmi; Data: PByte; Length: LongWord);
begin
  QrtrPost(Qmi.Router, Data, Length);
end;

procedure Ath11kQmiProcessEvents(var Qmi: TAth11kQmi);
var
  Event: LongWord;
  Status: Integer;
begin
  if Qmi.Processing then
    Exit;
  Qmi.Processing := True;
  while Qmi.EventCount > 0 do
  begin
    Event := Qmi.Events[0];
    Dec(Qmi.EventCount);
    if Qmi.EventCount > 0 then
      MoveMemory(@Qmi.Events[0], @Qmi.Events[1], Qmi.EventCount * SizeOf(LongWord));
    Status := 0;
    case Event of
      Ath11kQmiEventServerArrive:
        begin
          Qmi.ServerArrived := True;
          Status := IndicationRegister(Qmi);
          if Status >= 0 then
            Status := HostCapability(Qmi);
          if (Status >= 0) and Qmi.Parameters^.FixedFirmwareMemory then
            Status := EventLoadBoardData(Qmi);
        end;
      Ath11kQmiEventServerExit:
        begin
          Qmi.ServerArrived := False;
          Qmi.Recovery := True;
        end;
      Ath11kQmiEventRequestMemory:
        Status := RespondMemory(Qmi);
      Ath11kQmiEventFirmwareMemoryReady:
        begin
          Status := EventLoadBoardData(Qmi);
          if Status >= 0 then
            Status := M3Information(Qmi);
        end;
      Ath11kQmiEventFirmwareInitDone:
        begin
          Qmi.Failed := False;
          Qmi.InitDone := True;
        end;
      Ath11kQmiEventFirmwareReady:
        if not Qmi.Parameters^.ColdBootCalibrationRestart then
        begin
          Qmi.Recovery := False;
          Qmi.FirmwareReady := True;
        end;
    end;
    if Status < 0 then
    begin
      Qmi.Failed := True;
      Qmi.LastError := Status;
    end;
  end;
  Qmi.Processing := False;
end;

procedure Ath11kQmiRelease(var Qmi: TAth11kQmi);
begin
  FreeTargetMemory(Qmi);
  if Qmi.M3Memory <> nil then
    Qmi.Platform.FreeDma(Qmi.Platform.Context, Qmi.M3Memory, Qmi.M3Size, Qmi.M3Bus);
  Qmi.M3Memory := nil;
  if Qmi.FirmwareFile <> nil then
    ReleaseFile(Qmi, Qmi.FirmwareFile, Qmi.FirmwareFileSize);
  Qmi.FirmwareFile := nil;
end;

function Ath11kQmiAmssImage(var Qmi: TAth11kQmi; out Size: PtrUInt): PByte;
begin
  Size := Qmi.AmssSize;
  Result := Qmi.AmssData;
end;

{ ath11k_qmi_wlanfw_wlan_ini_send. }
function WlanIni(var Qmi: TAth11kQmi; Enable: Boolean): Integer;
var
  Message: TQmiWlanfwWlanIniReqMsgV01;
  Response: TQmiWlanfwWlanIniRespMsgV01;
begin
  ZeroMemory(@Message, SizeOf(Message));
  ZeroMemory(@Response, SizeOf(Response));
  Message.EnablefwlogValid := 1;
  Message.Enablefwlog := Ord(Enable);
  Result := Request(Qmi, QmiWlanfwWlanIniReqV01, QmiWlanfwWlanIniReqMsgV01MaxLen,
    @QmiWlanfwWlanIniReqMsgV01Elements[0], @Message, @QmiWlanfwWlanIniRespMsgV01Elements[0], @Response,
    'ath11k: qmi failed to send wlan fw ini');
end;

{ ath11k_qmi_wlanfw_wlan_cfg_send. }
function WlanConfiguration(var Qmi: TAth11kQmi; TargetPipes: PAth11kTargetPipe; TargetPipeCount: Integer;
  ServicePipes: PAth11kServicePipe; ServicePipeCount: Integer; Shadow: PLongWord; ShadowCount: Integer): Integer;
var
  Request_: TQmiWlanfwWlanCfgReqMsgV01;
  Message: ^TQmiWlanfwWlanCfgReqMsgV01;
  Response: TQmiWlanfwWlanCfgRespMsgV01;
  Index: Integer;
begin
  Message := @Request_;
  if (TargetPipeCount > Length(Message^.TgtCfg)) or (ServicePipeCount > Length(Message^.SvcCfg)) then
    Exit(Ath11kErrorInvalid);
  ZeroMemory(Message, SizeOf(TQmiWlanfwWlanCfgReqMsgV01));
  ZeroMemory(@Response, SizeOf(Response));
  Message^.HostVersionValid := 1;
  CopyText(@Message^.HostVersion[0], SizeOf(Message^.HostVersion), Ath11kHostVersionString);
  Message^.TgtCfgValid := 1;
  Message^.TgtCfgLen := TargetPipeCount;
  for Index := 0 to TargetPipeCount - 1 do
  begin
    Message^.TgtCfg[Index].PipeNum := TargetPipes[Index].PipeNumber;
    Message^.TgtCfg[Index].PipeDir := TargetPipes[Index].Direction;
    Message^.TgtCfg[Index].Nentries := TargetPipes[Index].Entries;
    Message^.TgtCfg[Index].NbytesMax := TargetPipes[Index].MaximumBytes;
    Message^.TgtCfg[Index].Flags := TargetPipes[Index].Flags;
  end;
  Message^.SvcCfgValid := 1;
  Message^.SvcCfgLen := ServicePipeCount;
  for Index := 0 to ServicePipeCount - 1 do
  begin
    Message^.SvcCfg[Index].ServiceId := ServicePipes[Index].ServiceId;
    Message^.SvcCfg[Index].PipeDir := ServicePipes[Index].Direction;
    Message^.SvcCfg[Index].PipeNum := ServicePipes[Index].PipeNumber;
  end;
  Message^.ShadowRegValid := 0;
  if Qmi.Parameters^.SupportsShadowRegisters then
  begin
    Message^.ShadowRegV2Valid := 1;
    if ShadowCount > QmiWlanfwMaxNumShadowRegV2V01 then
      ShadowCount := QmiWlanfwMaxNumShadowRegV2V01;
    Message^.ShadowRegV2Len := ShadowCount;
    for Index := 0 to ShadowCount - 1 do
      Message^.ShadowRegV2[Index].Addr := Shadow[Index];
  end;
  Result := Request(Qmi, QmiWlanfwWlanCfgReqV01, QmiWlanfwWlanCfgReqMsgV01MaxLen,
    @QmiWlanfwWlanCfgReqMsgV01Elements[0], Message, @QmiWlanfwWlanCfgRespMsgV01Elements[0], @Response,
    'ath11k: qmi failed to send wlan cfg');
end;

{ ath11k_qmi_wlanfw_mode_send. }
function WlanMode(var Qmi: TAth11kQmi; Mode: LongWord): Integer;
var
  Message: TQmiWlanfwWlanModeReqMsgV01;
  Response: TQmiWlanfwWlanModeRespMsgV01;
begin
  ZeroMemory(@Message, SizeOf(Message));
  ZeroMemory(@Response, SizeOf(Response));
  Message.Mode := Mode;
  Message.HwDebugValid := 1;
  Message.HwDebug := 0;
  Result := Request(Qmi, QmiWlanfwWlanModeReqV01, QmiWlanfwWlanModeReqMsgV01MaxLen,
    @QmiWlanfwWlanModeReqMsgV01Elements[0], @Message, @QmiWlanfwWlanModeRespMsgV01Elements[0], @Response,
    'ath11k: qmi failed to send wlan fw mode');
end;

function Ath11kQmiFirmwareStart(var Qmi: TAth11kQmi; Mode: LongWord; TargetPipes: PAth11kTargetPipe;
  TargetPipeCount: Integer; ServicePipes: PAth11kServicePipe; ServicePipeCount: Integer; Shadow: PLongWord;
  ShadowCount: Integer): Integer;
begin
  if Qmi.Parameters^.FirmwareWmiDiagnosticEvent then
  begin
    Result := WlanIni(Qmi, True);
    if Result < 0 then
      Exit;
  end;
  Result := WlanConfiguration(Qmi, TargetPipes, TargetPipeCount, ServicePipes, ServicePipeCount, Shadow,
    ShadowCount);
  if Result < 0 then
    Exit;
  Result := WlanMode(Qmi, Mode);
end;

function Ath11kQmiFirmwareStop(var Qmi: TAth11kQmi): Integer;
begin
  Result := WlanMode(Qmi, Ath11kFirmwareModeOff);
end;

{ ath11k_core_check_cc_code_bdfext for one structure. }
procedure CheckStructure(Structure: PByte; Variant: PChar; Capacity: Integer; var Alpha2: array of Char);
var
  Bdf: PAth11kSmbiosBdf;
  Text: PChar;
  Index, MagicLength, TextLength_, Limit: Integer;
begin
  if Variant[0] <> #0 then
    Exit;
  Bdf := PAth11kSmbiosBdf(Structure);
  if (Bdf^.Hdr[0] <> Ath11kSmbiosBdfExtType) or (Bdf^.Hdr[1] <> Ath11kSmbiosBdfExtLength) then
    Exit;
  case Bdf^.CountryCodeFlag of
    Ath11kSmbiosCcIso:
      begin
        Alpha2[0] := Char((Bdf^.CcCode shr 8) and $FF);
        Alpha2[1] := Char(Bdf^.CcCode and $FF);
      end;
    Ath11kSmbiosCcWw:
      begin
        Alpha2[0] := '0';
        Alpha2[1] := '0';
      end;
  end;
  if Bdf^.BdfEnabled = 0 then
    Exit;
  { bdf_ext: right after the structure, the first of its strings. }
  Text := PChar(Structure + SizeOf(TAth11kSmbiosBdf));
  MagicLength := Length(Ath11kSmbiosBdfExtMagic);
  for Index := 0 to MagicLength - 1 do
    if Text[Index] <> Ath11kSmbiosBdfExtMagic[Index + 1] then
      Exit;
  TextLength_ := 0;
  while Text[TextLength_] <> #0 do
    Inc(TextLength_);
  Limit := TextLength_;
  if Limit > Capacity then
    Limit := Capacity;
  for Index := 0 to Limit - 1 do
    if (Text[Index] < ' ') or (Text[Index] > '~') then
      Exit;
  { strscpy: what fits and the zero; a longer name stays cut (Linux only
    notes it). }
  Index := 0;
  while (Text[MagicLength + Index] <> #0) and (Index < Capacity - 1) do
  begin
    Variant[Index] := Text[MagicLength + Index];
    Inc(Index);
  end;
  Variant[Index] := #0;
end;

procedure Ath11kFindSmbiosVariant(Table: PByte; Length: LongWord; Variant: PChar; Capacity: Integer;
  var Alpha2: array of Char);
var
  Position, Next: LongWord;
  StructureType: Byte;
begin
  Variant[0] := #0;
  Position := 0;
  { dmi_decode_table. }
  while Position + 4 <= Length do
  begin
    StructureType := Table[Position];
    Next := Position + Table[Position + 1];
    while (Next + 1 < Length) and ((Table[Next] <> 0) or (Table[Next + 1] <> 0)) do
      Inc(Next);
    if Next + 1 < Length then
      CheckStructure(Table + Position, Variant, Capacity, Alpha2);
    Position := Next + 2;
    if StructureType = 127 then
      Break;
  end;
end;

procedure Ath11kQmiCheckSmbios(var Qmi: TAth11kQmi; Table: PByte; Length: LongWord);
begin
  Qmi.SmbiosAlpha2[0] := #0;
  Qmi.SmbiosAlpha2[1] := #0;
  Qmi.SmbiosBoardDataExtension[0] := #0;
  if Table <> nil then
    Ath11kFindSmbiosVariant(Table, Length, @Qmi.SmbiosBoardDataExtension[0], SizeOf(Qmi.SmbiosBoardDataExtension),
      Qmi.SmbiosAlpha2);
end;

end.
