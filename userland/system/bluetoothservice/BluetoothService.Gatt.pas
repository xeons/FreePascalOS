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
  The GATT client of an LE link and its profiles, as bluetoothd has
  them (src/shared/gatt-client.c's discovery, profiles/battery,
  profiles/input/hog-lib.c), on the link's fixed ATT channel
  (/dev/l2cap, L2capCidAttribute):

    1. Exchange MTU (ours 185 as before; the smaller of the two).
    2. Read By Group Type: every primary service; we keep HID (1812h),
       Battery (180Fh) and Device Information (180Ah).
    3. Read By Type in each kept service: the characteristics.
    4. Find Information in each characteristic's range: its Client
       Characteristic Configuration (2902h) and Report Reference
       (2908h).
    5. Reads, in order: PnP ID (2A50h: vendor, product, version), each
       Report Reference (report id and type), the Report Map (2A4Bh,
       Read Blob while a part fills the MTU), the Battery Level (2A19h).
    6. HOGP: the report map makes a user-mode HID device (/dev/uhid,
       bus Bluetooth), and its Start says which report types carry ids
       (hog-lib.c's set_numbered: the id goes before an input report
       notified, as bt_uhid_input does).
    7. Writes of 0001h to each input Report's and the Battery Level's
       configuration: notifications.

  Then notifications of an input Report are its reports for the HID
  device; output and feature reports the kernel sends back (keyboard
  lights) go out with Write Command (hog-lib.c's forward_report);
  Battery Level notifications are the battery. The protocol mode is
  read, and a device in boot mode put in report mode, as hog-lib.c
  does.

  As server we have nothing to show: requests get "attribute not
  found" (or our MTU), indications are confirmed.
}
unit BluetoothService.Gatt;

{$mode objfpc}
{$H+}

interface

uses
  SysUtils,
  PendingBluetoothAbi,
  BluetoothService.Links;

const
  AttErrorResponse = $01;
  AttExchangeMtuRequest = $02;
  AttExchangeMtuResponse = $03;
  AttFindInformationRequest = $04;
  AttFindInformationResponse = $05;
  AttFindByTypeValueRequest = $06;
  AttReadByTypeRequest = $08;
  AttReadByTypeResponse = $09;
  AttReadRequest = $0A;
  AttReadResponse = $0B;
  AttReadBlobRequest = $0C;
  AttReadBlobResponse = $0D;
  AttReadByGroupTypeRequest = $10;
  AttReadByGroupTypeResponse = $11;
  AttWriteRequest = $12;
  AttWriteResponse = $13;
  AttHandleValueNotification = $1B;
  AttHandleValueIndication = $1D;
  AttHandleValueConfirmation = $1E;
  AttWriteCommand = $52;
  AttErrorInvalidOffset = $07;
  AttErrorRequestNotSupported = $06;
  AttErrorAttributeNotFound = $0A;
  AttDefaultMtu = 23;
  AttOurMtu = 185;

  UuidPrimaryService = $2800;
  UuidCharacteristic = $2803;
  UuidClientConfiguration = $2902;
  UuidReportReference = $2908;
  UuidHidService = $1812;
  UuidBatteryService = $180F;
  UuidDeviceInformation = $180A;
  UuidReportMap = $2A4B;
  UuidReport = $2A4D;
  UuidBatteryLevel = $2A19;
  UuidPnpId = $2A50;
  UuidProtocolMode = $2A4E;
  HogProtocolModeBoot = 0;
  HogProtocolModeReport = 1;
  PropertyWriteWithoutResponse = $04;
  PropertyWrite = $08;
  HogReportInput = 1;
  HogReportOutput = 2;
  HogReportFeature = 3;

type
  TGattStep = (
    GattIdle,
    GattMtu,
    GattServices,
    GattCharacteristics,
    GattDescriptors,
    GattReads,
    GattWrites,
    GattRunning,
    GattFailed);

  TGattService = record
    Uuid: Word;
    First, Last: Word;
  end;

  TGattCharacteristic = record
    Uuid: Word;
    Service: Integer;
    Properties: Byte;
    Declaration: Word;
    ValueHandle: Word;
    { The last handle of the characteristic (before the next one). }
    EndHandle: Word;
    ConfigurationHandle: Word;
    ReferenceHandle: Word;
    ReportId: Byte;
    ReportType: Byte;
  end;

  TGattBattery = procedure(Level: Byte) of object;

  TGattClient = class
  private
    FServiceCursor: Integer;
    FCursor: Integer;
    FNextHandle: Word;
    FReading: Integer;
    FReadingReference: Boolean;
    FNumbered: LongWord;
    FHidMade: Boolean;
    procedure SendAtt(const Packet: array of Byte);
    procedure SendRange(Opcode: Byte; First, Last, Uuid: Word);
    procedure SendRead(Handle: Word; Offset: LongWord);
    procedure Fail(const Text: string);
    procedure StartServices;
    procedure NextServiceCharacteristics;
    procedure NextDescriptors;
    procedure NextRead;
    procedure NextWrite;
    procedure StartRunning;
    procedure TakeServices(Data: PByte; Length: LongWord);
    procedure TakeCharacteristics(Data: PByte; Length: LongWord);
    procedure TakeDescriptors(Data: PByte; Length: LongWord);
    procedure TakeRead(Data: PByte; Length: LongWord);
    procedure TakeError(Data: PByte; Length: LongWord);
    procedure TakeNotification(Data: PByte; Length: LongWord);
    procedure AnswerRequest(Data: PByte; Length: LongWord);
    function FindCharacteristic(Uuid: Word): Integer;
  public
    Channel: TBluetoothChannel;
    Hid: THidSink;
    Name: string;
    Step: TGattStep;
    Mtu: Word;
    Services: array of TGattService;
    Characteristics: array of TGattCharacteristic;
    ReportMap: TBytes;
    Vendor, Product, Version: Word;
    BatteryLevel: Integer;
    Failure: string;
    OnBattery: TGattBattery;
    constructor Create(AttChannel: TBluetoothChannel; HidSink: THidSink; const DeviceName: string);
    procedure Start;
    procedure Received(Data: PByte; Length: LongWord);
    { The HID device started: the report types numbered (UserHidNumbered*). }
    procedure HidStarted(NumberedFlags: LongWord);
    { An output or feature report from the HID device (id first if numbered). }
    function SendReport(ReportType: Byte; const Report: TBytes): Boolean;
    function IsHid: Boolean;
    function ReportCount: Integer;
  end;

implementation

function ReadWordAt(Data: PByte): Word; inline;
begin
  Result := Data[0] or (Data[1] shl 8);
end;

constructor TGattClient.Create(AttChannel: TBluetoothChannel; HidSink: THidSink; const DeviceName: string);
begin
  inherited Create;
  Channel := AttChannel;
  Hid := HidSink;
  Name := DeviceName;
  Mtu := AttDefaultMtu;
  BatteryLevel := -1;
  Step := GattIdle;
end;

procedure TGattClient.SendAtt(const Packet: array of Byte);
begin
  Channel.Send(@Packet[0], Length(Packet));
end;

procedure TGattClient.SendRange(Opcode: Byte; First, Last, Uuid: Word);
begin
  if Opcode = AttFindInformationRequest then
    SendAtt([Opcode, First and $FF, First shr 8, Last and $FF, Last shr 8])
  else
    SendAtt([Opcode, First and $FF, First shr 8, Last and $FF, Last shr 8, Uuid and $FF, Uuid shr 8]);
end;

procedure TGattClient.SendRead(Handle: Word; Offset: LongWord);
begin
  if Offset = 0 then
    SendAtt([AttReadRequest, Handle and $FF, Handle shr 8])
  else
    SendAtt([AttReadBlobRequest, Handle and $FF, Handle shr 8, Offset and $FF, (Offset shr 8) and $FF]);
end;

procedure TGattClient.Fail(const Text: string);
begin
  Failure := Text;
  Step := GattFailed;
end;

function TGattClient.FindCharacteristic(Uuid: Word): Integer;
var
  Index: Integer;
begin
  for Index := 0 to High(Characteristics) do
    if Characteristics[Index].Uuid = Uuid then
      Exit(Index);
  Result := -1;
end;

function TGattClient.IsHid: Boolean;
begin
  Result := FHidMade;
end;

function TGattClient.ReportCount: Integer;
var
  Index: Integer;
begin
  Result := 0;
  for Index := 0 to High(Characteristics) do
    if Characteristics[Index].Uuid = UuidReport then
      Inc(Result);
end;

procedure TGattClient.Start;
begin
  Step := GattMtu;
  SendAtt([AttExchangeMtuRequest, AttOurMtu and $FF, AttOurMtu shr 8]);
end;

procedure TGattClient.StartServices;
begin
  Step := GattServices;
  SetLength(Services, 0);
  SendRange(AttReadByGroupTypeRequest, 1, $FFFF, UuidPrimaryService);
end;

procedure TGattClient.TakeServices(Data: PByte; Length: LongWord);
var
  EntryLength, Offset: LongWord;
  First, Last, Uuid: Word;
begin
  if Length < 1 then
    Exit;
  EntryLength := Data[0];
  if EntryLength < 6 then
  begin
    Fail('a bad service list');
    Exit;
  end;
  Offset := 1;
  Last := 0;
  while Offset + EntryLength <= Length do
  begin
    First := ReadWordAt(Data + Offset);
    Last := ReadWordAt(Data + Offset + 2);
    Uuid := 0;
    if EntryLength = 6 then
      Uuid := ReadWordAt(Data + Offset + 4);
    if (Uuid = UuidHidService) or (Uuid = UuidBatteryService) or (Uuid = UuidDeviceInformation) then
    begin
      SetLength(Services, System.Length(Services) + 1);
      Services[High(Services)].Uuid := Uuid;
      Services[High(Services)].First := First;
      Services[High(Services)].Last := Last;
    end;
    Inc(Offset, EntryLength);
  end;
  if (Last = $FFFF) or (Last = 0) then
  begin
    FServiceCursor := 0;
    NextServiceCharacteristics;
    Exit;
  end;
  SendRange(AttReadByGroupTypeRequest, Last + 1, $FFFF, UuidPrimaryService);
end;

procedure TGattClient.NextServiceCharacteristics;
begin
  Step := GattCharacteristics;
  if FServiceCursor > High(Services) then
  begin
    if System.Length(Services) = 0 then
    begin
      Fail('the device has no HID or battery service');
      Exit;
    end;
    FCursor := 0;
    FNextHandle := 0;
    NextDescriptors;
    Exit;
  end;
  FNextHandle := Services[FServiceCursor].First;
  SendRange(AttReadByTypeRequest, FNextHandle, Services[FServiceCursor].Last, UuidCharacteristic);
end;

procedure TGattClient.TakeCharacteristics(Data: PByte; Length: LongWord);
var
  EntryLength, Offset: LongWord;
  Declaration: Word;
  Index: Integer;
begin
  if Length < 1 then
    Exit;
  EntryLength := Data[0];
  if EntryLength < 7 then
  begin
    Fail('a bad characteristic list');
    Exit;
  end;
  Offset := 1;
  Declaration := FNextHandle;
  while Offset + EntryLength <= Length do
  begin
    Declaration := ReadWordAt(Data + Offset);
    SetLength(Characteristics, System.Length(Characteristics) + 1);
    Index := High(Characteristics);
    FillChar(Characteristics[Index], SizeOf(TGattCharacteristic), 0);
    Characteristics[Index].Service := FServiceCursor;
    Characteristics[Index].Declaration := Declaration;
    Characteristics[Index].Properties := Data[Offset + 2];
    Characteristics[Index].ValueHandle := ReadWordAt(Data + Offset + 3);
    Characteristics[Index].EndHandle := Services[FServiceCursor].Last;
    if EntryLength = 7 then
      Characteristics[Index].Uuid := ReadWordAt(Data + Offset + 5);
    { The one before ends before this declaration. }
    if (Index > 0) and (Characteristics[Index - 1].Service = FServiceCursor) then
      Characteristics[Index - 1].EndHandle := Declaration - 1;
    Inc(Offset, EntryLength);
  end;
  if Declaration >= Services[FServiceCursor].Last then
  begin
    Inc(FServiceCursor);
    NextServiceCharacteristics;
    Exit;
  end;
  FNextHandle := Declaration + 1;
  SendRange(AttReadByTypeRequest, FNextHandle, Services[FServiceCursor].Last, UuidCharacteristic);
end;

{ Descriptors are looked for after the value of the characteristics
  that can have the ones we use (reports, the battery level). }
procedure TGattClient.NextDescriptors;
var
  First: Word;
begin
  Step := GattDescriptors;
  while FCursor <= High(Characteristics) do
  begin
    if ((Characteristics[FCursor].Uuid = UuidReport) or (Characteristics[FCursor].Uuid = UuidBatteryLevel)) and
       (Characteristics[FCursor].EndHandle > Characteristics[FCursor].ValueHandle) then
    begin
      First := Characteristics[FCursor].ValueHandle + 1;
      if FNextHandle > First then
        First := FNextHandle;
      if First <= Characteristics[FCursor].EndHandle then
      begin
        FNextHandle := First;
        SendRange(AttFindInformationRequest, First, Characteristics[FCursor].EndHandle, 0);
        Exit;
      end;
    end;
    Inc(FCursor);
    FNextHandle := 0;
  end;
  FCursor := 0;
  FReading := -1;
  NextRead;
end;

procedure TGattClient.TakeDescriptors(Data: PByte; Length: LongWord);
var
  Offset, EntryLength: LongWord;
  Handle, Uuid: Word;
begin
  if Length < 1 then
    Exit;
  if Data[0] = 1 then
    EntryLength := 4
  else
    EntryLength := 18;
  Offset := 1;
  Handle := Characteristics[FCursor].EndHandle;
  while Offset + EntryLength <= Length do
  begin
    Handle := ReadWordAt(Data + Offset);
    Uuid := 0;
    if EntryLength = 4 then
      Uuid := ReadWordAt(Data + Offset + 2);
    case Uuid of
      UuidClientConfiguration:
        Characteristics[FCursor].ConfigurationHandle := Handle;
      UuidReportReference:
        Characteristics[FCursor].ReferenceHandle := Handle;
    end;
    Inc(Offset, EntryLength);
  end;
  if Handle >= Characteristics[FCursor].EndHandle then
  begin
    Inc(FCursor);
    FNextHandle := 0;
  end
  else
    FNextHandle := Handle + 1;
  NextDescriptors;
end;

{ Reads in order: PnP ID, the report references, the report map, the
  battery level. FCursor walks the characteristics once for each. }
procedure TGattClient.NextRead;
var
  Index: Integer;
begin
  Step := GattReads;
  FReadingReference := False;
  { FReading: -1 PnP ID, then 0.. references, then map, then battery. }
  if FReading = -1 then
  begin
    FReading := 0;
    Index := FindCharacteristic(UuidPnpId);
    if Index >= 0 then
    begin
      FCursor := Index;
      SendRead(Characteristics[Index].ValueHandle, 0);
      Exit;
    end;
  end;
  if FReading = 0 then
  begin
    while FCursor <= High(Characteristics) do
    begin
      if (Characteristics[FCursor].Uuid = UuidReport) and (Characteristics[FCursor].ReferenceHandle <> 0) and
         (Characteristics[FCursor].ReportType = 0) then
      begin
        FReadingReference := True;
        SendRead(Characteristics[FCursor].ReferenceHandle, 0);
        Exit;
      end;
      Inc(FCursor);
    end;
    FReading := 1;
    SetLength(ReportMap, 0);
    Index := FindCharacteristic(UuidReportMap);
    if Index >= 0 then
    begin
      FCursor := Index;
      SendRead(Characteristics[Index].ValueHandle, 0);
      Exit;
    end;
  end;
  if FReading = 1 then
  begin
    FReading := 2;
    Index := FindCharacteristic(UuidBatteryLevel);
    if Index >= 0 then
    begin
      FCursor := Index;
      SendRead(Characteristics[Index].ValueHandle, 0);
      Exit;
    end;
  end;
  if FReading = 2 then
  begin
    FReading := 3;
    Index := FindCharacteristic(UuidProtocolMode);
    if Index >= 0 then
    begin
      FCursor := Index;
      SendRead(Characteristics[Index].ValueHandle, 0);
      Exit;
    end;
  end;
  { The HID device first, so the reports it starts with are taken. }
  if (System.Length(ReportMap) > 0) and (Hid <> nil) and not FHidMade then
    FHidMade := Hid.Make(Name, UserHidBusBluetooth, Vendor, Product, Version, ReportMap) = 0;
  FCursor := 0;
  NextWrite;
end;

procedure TGattClient.TakeRead(Data: PByte; Length: LongWord);
var
  Old: Integer;
begin
  if Step <> GattReads then
    Exit;
  case FReading of
    0:
      if FReadingReference then
      begin
        if Length >= 2 then
        begin
          Characteristics[FCursor].ReportId := Data[0];
          Characteristics[FCursor].ReportType := Data[1];
        end
        else
          Characteristics[FCursor].ReportType := $FF;
        Inc(FCursor);
      end
      else
      begin
        { PnP ID: vendor id source, vendor, product, version. }
        if Length >= 7 then
        begin
          Vendor := ReadWordAt(Data + 1);
          Product := ReadWordAt(Data + 3);
          Version := ReadWordAt(Data + 5);
        end;
        FCursor := 0;
      end;
    1:
      begin
        Old := System.Length(ReportMap);
        if Old + Length > BluetoothHidDescriptorMaximum then
          Length := BluetoothHidDescriptorMaximum - Old;
        SetLength(ReportMap, Old + Length);
        if Length > 0 then
          Move(Data^, ReportMap[Old], Length);
        { A full part: more may follow (gatt-client.c's read long). }
        if (Length = LongWord(Mtu) - 1) and (System.Length(ReportMap) < BluetoothHidDescriptorMaximum) then
        begin
          FReading := 1;
          SendRead(Characteristics[FCursor].ValueHandle, System.Length(ReportMap));
          Exit;
        end;
        FReading := 1;
      end;
    2:
      if Length >= 1 then
      begin
        BatteryLevel := Data[0];
        if Assigned(OnBattery) then
          OnBattery(Data[0]);
      end;
    3:
      { hog-lib.c's proto_mode_read_cb: a device in boot protocol mode
        is put in report mode (Write Command). }
      if (Length >= 1) and (Data[0] = HogProtocolModeBoot) then
        SendAtt([AttWriteCommand, Characteristics[FCursor].ValueHandle and $FF,
          Characteristics[FCursor].ValueHandle shr 8, HogProtocolModeReport]);
  end;
  NextRead;
end;

procedure TGattClient.NextWrite;
begin
  Step := GattWrites;
  while FCursor <= High(Characteristics) do
  begin
    Inc(FCursor);
    with Characteristics[FCursor - 1] do
      if (ConfigurationHandle <> 0) and (((Uuid = UuidReport) and (ReportType = HogReportInput)) or
         (Uuid = UuidBatteryLevel)) then
      begin
        SendAtt([AttWriteRequest, ConfigurationHandle and $FF, ConfigurationHandle shr 8, $01, $00]);
        Exit;
      end;
  end;
  StartRunning;
end;

procedure TGattClient.StartRunning;
begin
  Step := GattRunning;
end;

procedure TGattClient.TakeError(Data: PByte; Length: LongWord);
var
  Code: Byte;
begin
  if Length < 4 then
    Exit;
  Code := Data[3];
  case Step of
    GattMtu:
      StartServices;
    GattServices:
      if Code = AttErrorAttributeNotFound then
      begin
        FServiceCursor := 0;
        NextServiceCharacteristics;
      end
      else
        Fail('the services could not be read');
    GattCharacteristics:
      if Code = AttErrorAttributeNotFound then
      begin
        Inc(FServiceCursor);
        NextServiceCharacteristics;
      end
      else
        Fail('the characteristics could not be read');
    GattDescriptors:
      begin
        Inc(FCursor);
        FNextHandle := 0;
        NextDescriptors;
      end;
    GattReads:
      begin
        if (FReading = 1) and (Code = AttErrorInvalidOffset) and (System.Length(ReportMap) > 0) then
          { Invalid offset: the map ended at a multiple of the MTU. }
        else if FReading = 1 then
        begin
          Fail('the report map could not be read (is the link encrypted?)');
          Exit;
        end
        else if (FReading = 0) and FReadingReference then
        begin
          Characteristics[FCursor].ReportType := $FF;
          Inc(FCursor);
        end
        else if FReading = 0 then
          FCursor := 0;
        NextRead;
      end;
    GattWrites:
      NextWrite;
  end;
end;

procedure TGattClient.HidStarted(NumberedFlags: LongWord);
begin
  FNumbered := NumberedFlags;
end;

procedure TGattClient.TakeNotification(Data: PByte; Length: LongWord);
var
  Handle: Word;
  Index: Integer;
  Report: TBytes;
begin
  if Length < 2 then
    Exit;
  Handle := ReadWordAt(Data);
  for Index := 0 to High(Characteristics) do
    if Characteristics[Index].ValueHandle = Handle then
    begin
      if (Characteristics[Index].Uuid = UuidBatteryLevel) and (Length >= 3) then
      begin
        BatteryLevel := Data[2];
        if Assigned(OnBattery) then
          OnBattery(Data[2]);
      end
      else if (Characteristics[Index].Uuid = UuidReport) and FHidMade and (Hid <> nil) then
      begin
        { bt_uhid_input: the id first when input reports are numbered. }
        if (FNumbered and UserHidNumberedInputReports) <> 0 then
        begin
          SetLength(Report, Length - 1);
          Report[0] := Characteristics[Index].ReportId;
          Move(Data[2], Report[1], Length - 2);
          Hid.Input(@Report[0], System.Length(Report));
        end
        else
          Hid.Input(Data + 2, Length - 2);
      end;
      Exit;
    end;
end;

function TGattClient.SendReport(ReportType: Byte; const Report: TBytes): Boolean;
var
  Index, Skip: Integer;
  ReportId, HogType: Byte;
  Packet: TBytes;
begin
  Result := False;
  if (Step <> GattRunning) or (System.Length(Report) = 0) then
    Exit;
  case ReportType of
    UserHidOutputReport: HogType := HogReportOutput;
    UserHidFeatureReport: HogType := HogReportFeature;
  else
    Exit;
  end;
  ReportId := 0;
  Skip := 0;
  if ((HogType = HogReportOutput) and ((FNumbered and UserHidNumberedOutputReports) <> 0)) or
     ((HogType = HogReportFeature) and ((FNumbered and UserHidNumberedFeatureReports) <> 0)) then
  begin
    ReportId := Report[0];
    Skip := 1;
  end;
  for Index := 0 to High(Characteristics) do
    if (Characteristics[Index].Uuid = UuidReport) and (Characteristics[Index].ReportType = HogType) and
       (Characteristics[Index].ReportId = ReportId) and (System.Length(Report) - Skip + 3 <= Mtu) then
    begin
      SetLength(Packet, 3 + System.Length(Report) - Skip);
      { forward_report: Write Request if the report takes it, else Write
        Command. }
      if (Characteristics[Index].Properties and PropertyWrite) <> 0 then
        Packet[0] := AttWriteRequest
      else
        Packet[0] := AttWriteCommand;
      Packet[1] := Characteristics[Index].ValueHandle and $FF;
      Packet[2] := Characteristics[Index].ValueHandle shr 8;
      if System.Length(Report) > Skip then
        Move(Report[Skip], Packet[3], System.Length(Report) - Skip);
      Exit(Channel.SendBytes(Packet));
    end;
end;

procedure TGattClient.AnswerRequest(Data: PByte; Length: LongWord);
var
  Asked: Word;
begin
  if Data[0] = AttExchangeMtuRequest then
  begin
    SendAtt([AttExchangeMtuResponse, AttOurMtu and $FF, AttOurMtu shr 8]);
    if Length >= 3 then
    begin
      Asked := ReadWordAt(Data + 1);
      if (Asked >= AttDefaultMtu) and (Asked < AttOurMtu) then
        Mtu := Asked
      else if Asked >= AttOurMtu then
        Mtu := AttOurMtu;
    end;
    Exit;
  end;
  { Commands (bit 6) get no answer. }
  if (Data[0] and $40) <> 0 then
    Exit;
  Asked := 0;
  if Length >= 3 then
    Asked := ReadWordAt(Data + 1);
  if Data[0] in [AttFindInformationRequest, AttReadByTypeRequest, AttReadByGroupTypeRequest,
    AttFindByTypeValueRequest] then
    SendAtt([AttErrorResponse, Data[0], Asked and $FF, Asked shr 8, AttErrorAttributeNotFound])
  else
    SendAtt([AttErrorResponse, Data[0], Asked and $FF, Asked shr 8, AttErrorRequestNotSupported]);
end;

procedure TGattClient.Received(Data: PByte; Length: LongWord);
var
  Opcode: Byte;
begin
  if Length = 0 then
    Exit;
  Opcode := Data[0];
  case Opcode of
    AttExchangeMtuResponse:
      if Step = GattMtu then
      begin
        if Length >= 3 then
        begin
          Mtu := ReadWordAt(Data + 1);
          if Mtu > AttOurMtu then
            Mtu := AttOurMtu;
          if Mtu < AttDefaultMtu then
            Mtu := AttDefaultMtu;
        end;
        StartServices;
      end;
    AttErrorResponse:
      TakeError(Data + 1, Length - 1);
    AttReadByGroupTypeResponse:
      if Step = GattServices then
        TakeServices(Data + 1, Length - 1);
    AttReadByTypeResponse:
      if Step = GattCharacteristics then
        TakeCharacteristics(Data + 1, Length - 1);
    AttFindInformationResponse:
      if Step = GattDescriptors then
        TakeDescriptors(Data + 1, Length - 1);
    AttReadResponse, AttReadBlobResponse:
      TakeRead(Data + 1, Length - 1);
    AttWriteResponse:
      if Step = GattWrites then
        NextWrite;
    AttHandleValueNotification:
      TakeNotification(Data + 1, Length - 1);
    AttHandleValueIndication:
      begin
        TakeNotification(Data + 1, Length - 1);
        SendAtt([AttHandleValueConfirmation]);
      end;
    AttHandleValueConfirmation:
      ;
  else
    { Responses have odd opcodes below 20h; anything else is a request
      to our (empty) server. }
    if not (((Opcode and 1) <> 0) and (Opcode < $20)) then
      AnswerRequest(Data, Length);
  end;
end;

end.
