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
  The attribute protocol (Core volume 3 parts F and G) on LE links, and
  over it HID over GATT (HOGP) for LE keyboards, mice and game
  controllers.

  As client, once the link is encrypted, one request at a time:

    1. Exchange MTU.
    2. Read By Group Type (primary services) until the HID service
       (1812h) is found.
    3. Read By Type (characteristic declarations) in it: the Report Map
       (2A4Bh) and the Reports (2A4Dh).
    4. Find Information: each Report's Client Characteristic
       Configuration (2902h) and Report Reference (2908h) descriptors.
    5. Read (and Read Blob) the Report Map: the report descriptor.
    6. Read each Report Reference: its report id and type.
    7. Write 0001h to each input Report's configuration: notifications.

  Then notifications of an input Report are its reports (the report id
  put first when the descriptor uses ids) for Bluetooth.HidInput, and
  output reports (keyboard lights) are written with Write Command.

  As server we have nothing to show: requests get "attribute not found"
  (or our MTU), indications are confirmed.

  The log tells the result:

    [bluetooth] HOGP 'MX Anywhere 3': 5 reports, map 112 bytes: pointer, control keys
}
unit Bluetooth.Gatt;

{$mode objfpc}
{$pointermath on}

interface

uses
  Bluetooth.Connections;

{ Starts HID over GATT discovery on a secured LE link. }
procedure ConnectHogp(Connection: PConnection);
procedure HandleAttFrame(Connection: PConnection; Data: PByte; Length: LongWord);
procedure StopGattOnConnection(Connection: PConnection);

implementation

uses
  Abi.SystemCalls,
  Runtime.Memory,
  Memory.KernelHeap,
  Bluetooth.Definitions,
  Bluetooth.Packets,
  Bluetooth.Controller,
  Bluetooth.Devices,
  Bluetooth.HidInput,
  Bluetooth.UserEvents,
  Drivers.GamepadHosts,
  Debug.Output;

const
  AttErrorResponse = $01;
  AttExchangeMtuRequest = $02;
  AttExchangeMtuResponse = $03;
  AttFindInformationRequest = $04;
  AttFindInformationResponse = $05;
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

  AttErrorRequestNotSupported = $06;
  AttErrorAttributeNotFound = $0A;

  UuidPrimaryService = $2800;
  UuidCharacteristic = $2803;
  UuidClientConfiguration = $2902;
  UuidReportReference = $2908;
  UuidHidService = $1812;
  UuidReportMap = $2A4B;
  UuidReport = $2A4D;

  OurMtu = 185;
  MaximumCharacteristics = 24;
  MaximumMap = 2048;
  MaximumClients = 4;

type
  TGattStep = (
    StepIdle,
    StepMtu,
    StepServices,
    StepCharacteristics,
    StepDescriptors,
    StepReportMap,
    StepReferences,
    StepConfigure,
    StepRunning,
    StepFailed);

  TGattCharacteristic = record
    Uuid: Word;
    Properties: Byte;
    ValueHandle: Word;
    ConfigurationHandle: Word;
    ReferenceHandle: Word;
    ReportId: Byte;
    ReportType: Byte;
  end;

  PGattClient = ^TGattClient;
  TGattClient = record
    Connection: PConnection;
    Step: TGattStep;
    Mtu: Word;
    ServiceStart: Word;
    ServiceEnd: Word;
    NextHandle: Word;
    Characteristics: array[0..MaximumCharacteristics - 1] of TGattCharacteristic;
    CharacteristicCount: Integer;
    Cursor: Integer;
    Map: array[0..MaximumMap - 1] of Byte;
    MapLength: LongWord;
    Input: TBluetoothHidInput;
    Started: Boolean;
  end;

var
  Clients: array[0..MaximumClients - 1] of PGattClient;
  Packet: array[0..OurMtu + 7] of Byte;

function ClientOf(Connection: PConnection): PGattClient;
begin
  Result := PGattClient(Connection^.Gatt);
end;

function NewClient(Connection: PConnection): PGattClient;
var
  Index: Integer;
  Gamepad: PGamepadHost;
begin
  Result := nil;
  for Index := 0 to MaximumClients - 1 do
  begin
    if Clients[Index] = nil then
    begin
      Clients[Index] := PGattClient(AllocateZeroedKernelMemory(SizeOf(TGattClient)));
      Result := Clients[Index];
      Break;
    end;
    if (Clients[Index]^.Connection = nil) and not Clients[Index]^.Input.Active and
       ((Clients[Index]^.Input.Gamepad = nil) or HostIsIdle(Clients[Index]^.Input.Gamepad)) then
    begin
      Result := Clients[Index];
      Gamepad := Result^.Input.Gamepad;
      ZeroMemory(@Result^, SizeOf(TGattClient));
      Result^.Input.Gamepad := Gamepad;
      Break;
    end;
  end;
  if Result = nil then
    Exit;
  Result^.Connection := Connection;
  Result^.Mtu := 23;
  Connection^.Gatt := Result;
end;

procedure SendAtt(Connection: PConnection; Data: PByte; Length: LongWord);
begin
  SendL2capFrame(Connection, L2capAttributeChannel, Data, Length);
end;

procedure SendRangeRequest(Client: PGattClient; Opcode: Byte; First, Last, Uuid: Word);
begin
  Packet[0] := Opcode;
  WriteWordAt(@Packet[1], First);
  WriteWordAt(@Packet[3], Last);
  if Opcode = AttFindInformationRequest then
    SendAtt(Client^.Connection, @Packet[0], 5)
  else
  begin
    WriteWordAt(@Packet[5], Uuid);
    SendAtt(Client^.Connection, @Packet[0], 7);
  end;
end;

procedure SendRead(Client: PGattClient; Handle: Word; Offset: LongWord);
begin
  if Offset = 0 then
  begin
    Packet[0] := AttReadRequest;
    WriteWordAt(@Packet[1], Handle);
    SendAtt(Client^.Connection, @Packet[0], 3);
  end
  else
  begin
    Packet[0] := AttReadBlobRequest;
    WriteWordAt(@Packet[1], Handle);
    WriteWordAt(@Packet[3], Offset);
    SendAtt(Client^.Connection, @Packet[0], 5);
  end;
end;

procedure Fail(Client: PGattClient; Text: PChar);
begin
  Client^.Step := StepFailed;
  DebugBeginMessage;
  DebugWriteTag('bluetooth');
  DebugWrite('HOGP: ');
  DebugWriteLine(Text);
  DebugEndMessage;
end;

function MapHandle(Client: PGattClient): Word;
var
  Index: Integer;
begin
  for Index := 0 to Client^.CharacteristicCount - 1 do
    if Client^.Characteristics[Index].Uuid = UuidReportMap then
      Exit(Client^.Characteristics[Index].ValueHandle);
  Result := 0;
end;

{ --- Steps ------------------------------------------------------------------------ }

procedure NextReference(Client: PGattClient); forward;
procedure NextConfiguration(Client: PGattClient); forward;

procedure StartServices(Client: PGattClient);
begin
  Client^.Step := StepServices;
  Client^.NextHandle := 1;
  SendRangeRequest(Client, AttReadByGroupTypeRequest, 1, $FFFF, UuidPrimaryService);
end;

procedure StartCharacteristics(Client: PGattClient);
begin
  Client^.Step := StepCharacteristics;
  Client^.NextHandle := Client^.ServiceStart;
  SendRangeRequest(Client, AttReadByTypeRequest, Client^.ServiceStart, Client^.ServiceEnd, UuidCharacteristic);
end;

procedure StartDescriptors(Client: PGattClient);
begin
  Client^.Step := StepDescriptors;
  Client^.NextHandle := Client^.ServiceStart;
  SendRangeRequest(Client, AttFindInformationRequest, Client^.ServiceStart, Client^.ServiceEnd, 0);
end;

procedure StartReportMap(Client: PGattClient);
begin
  if MapHandle(Client) = 0 then
  begin
    Fail(Client, 'the HID service has no report map');
    Exit;
  end;
  Client^.Step := StepReportMap;
  Client^.MapLength := 0;
  SendRead(Client, MapHandle(Client), 0);
end;

procedure NextReference(Client: PGattClient);
begin
  Client^.Step := StepReferences;
  while Client^.Cursor < Client^.CharacteristicCount do
  begin
    if (Client^.Characteristics[Client^.Cursor].Uuid = UuidReport) and
       (Client^.Characteristics[Client^.Cursor].ReferenceHandle <> 0) then
    begin
      SendRead(Client, Client^.Characteristics[Client^.Cursor].ReferenceHandle, 0);
      Exit;
    end;
    Inc(Client^.Cursor);
  end;
  Client^.Cursor := 0;
  NextConfiguration(Client);
end;

function SendHogpReport(Context: Pointer; ReportType: Byte; Data: PByte; Length: LongWord): Boolean; forward;

procedure StartInput(Client: PGattClient);
var
  Device: PKnownDevice;
  Reports: Integer;
  Index: Integer;
begin
  Client^.Step := StepRunning;
  Device := Client^.Connection^.Device;
  Client^.Started := StartBluetoothHidInput(@Client^.Input, @Client^.Map[0], Client^.MapLength, 0, 0, 0,
    @Device^.Name[0], @SendHogpReport, Client);
  Reports := 0;
  for Index := 0 to Client^.CharacteristicCount - 1 do
    if Client^.Characteristics[Index].Uuid = UuidReport then
      Inc(Reports);
  DebugBeginMessage;
  DebugWriteTag('bluetooth');
  DebugWrite('HOGP ''');
  DebugWrite(@Device^.Name[0]);
  DebugWrite(''': ');
  DebugWriteDecimal(Reports);
  DebugWrite(' reports, map ');
  DebugWriteDecimal(Client^.MapLength);
  DebugWrite(' bytes: ');
  WriteBluetoothHidUse(@Client^.Input);
  DebugWriteLine('');
  DebugEndMessage;
  if Client^.Started then
  begin
    Device^.Flags := Device^.Flags or BluetoothDeviceHidActive or BluetoothDeviceIsHid;
    PostBluetoothEvent(BluetoothEventProfiles, Device^.Address, Device^.AddressType, 0, Device^.Flags, 0,
      @Device^.Name[0]);
  end;
end;

procedure NextConfiguration(Client: PGattClient);
var
  Characteristic: ^TGattCharacteristic;
begin
  Client^.Step := StepConfigure;
  while Client^.Cursor < Client^.CharacteristicCount do
  begin
    Characteristic := @Client^.Characteristics[Client^.Cursor];
    Inc(Client^.Cursor);
    if (Characteristic^.Uuid = UuidReport) and (Characteristic^.ConfigurationHandle <> 0) and
       (Characteristic^.ReportType = HidReportInput) then
    begin
      Packet[0] := AttWriteRequest;
      WriteWordAt(@Packet[1], Characteristic^.ConfigurationHandle);
      WriteWordAt(@Packet[3], $0001);
      SendAtt(Client^.Connection, @Packet[0], 5);
      Exit;
    end;
  end;
  StartInput(Client);
end;

{ --- Responses ------------------------------------------------------------------------ }

procedure TakeServices(Client: PGattClient; Data: PByte; Length: LongWord);
var
  EntryLength, Offset: LongWord;
  First, Last, Uuid: Word;
begin
  if Length < 1 then
    Exit;
  EntryLength := Data[0];
  if EntryLength < 6 then
  begin
    Fail(Client, 'a bad service list');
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
    if (Uuid = UuidHidService) and (Client^.ServiceStart = 0) then
    begin
      Client^.ServiceStart := First;
      Client^.ServiceEnd := Last;
    end;
    Inc(Offset, EntryLength);
  end;
  if Client^.ServiceStart <> 0 then
  begin
    StartCharacteristics(Client);
    Exit;
  end;
  if Last = $FFFF then
  begin
    Fail(Client, 'the device has no HID service');
    Exit;
  end;
  SendRangeRequest(Client, AttReadByGroupTypeRequest, Last + 1, $FFFF, UuidPrimaryService);
end;

procedure TakeCharacteristics(Client: PGattClient; Data: PByte; Length: LongWord);
var
  EntryLength, Offset: LongWord;
  Declaration: Word;
  Characteristic: ^TGattCharacteristic;
begin
  if Length < 1 then
    Exit;
  EntryLength := Data[0];
  if EntryLength < 7 then
  begin
    Fail(Client, 'a bad characteristic list');
    Exit;
  end;
  Offset := 1;
  Declaration := Client^.ServiceStart;
  while Offset + EntryLength <= Length do
  begin
    Declaration := ReadWordAt(Data + Offset);
    if Client^.CharacteristicCount < MaximumCharacteristics then
    begin
      Characteristic := @Client^.Characteristics[Client^.CharacteristicCount];
      ZeroMemory(@Characteristic^, SizeOf(TGattCharacteristic));
      Characteristic^.Properties := Data[Offset + 2];
      Characteristic^.ValueHandle := ReadWordAt(Data + Offset + 3);
      if EntryLength = 7 then
        Characteristic^.Uuid := ReadWordAt(Data + Offset + 5);
      Inc(Client^.CharacteristicCount);
    end;
    Inc(Offset, EntryLength);
  end;
  if Declaration >= Client^.ServiceEnd then
  begin
    StartDescriptors(Client);
    Exit;
  end;
  SendRangeRequest(Client, AttReadByTypeRequest, Declaration + 1, Client^.ServiceEnd, UuidCharacteristic);
end;

{ The characteristic a descriptor at Handle belongs to: the one with the
  highest value handle below it. }
function OwnerOf(Client: PGattClient; Handle: Word): Integer;
var
  Index: Integer;
  Best: Word;
begin
  Result := -1;
  Best := 0;
  for Index := 0 to Client^.CharacteristicCount - 1 do
    if (Client^.Characteristics[Index].ValueHandle < Handle) and
       (Client^.Characteristics[Index].ValueHandle >= Best) then
    begin
      Best := Client^.Characteristics[Index].ValueHandle;
      Result := Index;
    end;
end;

procedure TakeDescriptors(Client: PGattClient; Data: PByte; Length: LongWord);
var
  Offset, EntryLength: LongWord;
  Handle, Uuid: Word;
  Owner: Integer;
begin
  if Length < 1 then
    Exit;
  if Data[0] = 1 then
    EntryLength := 4
  else
    EntryLength := 18;
  Offset := 1;
  Handle := Client^.ServiceEnd;
  while Offset + EntryLength <= Length do
  begin
    Handle := ReadWordAt(Data + Offset);
    Uuid := 0;
    if EntryLength = 4 then
      Uuid := ReadWordAt(Data + Offset + 2);
    Owner := OwnerOf(Client, Handle);
    if Owner >= 0 then
      case Uuid of
        UuidClientConfiguration:
          Client^.Characteristics[Owner].ConfigurationHandle := Handle;
        UuidReportReference:
          Client^.Characteristics[Owner].ReferenceHandle := Handle;
      end;
    Inc(Offset, EntryLength);
  end;
  if Handle >= Client^.ServiceEnd then
  begin
    StartReportMap(Client);
    Exit;
  end;
  SendRangeRequest(Client, AttFindInformationRequest, Handle + 1, Client^.ServiceEnd, 0);
end;

procedure TakeRead(Client: PGattClient; Data: PByte; Length: LongWord);
var
  Characteristic: ^TGattCharacteristic;
begin
  case Client^.Step of
    StepReportMap:
      begin
        if Client^.MapLength + Length > MaximumMap then
          Length := MaximumMap - Client^.MapLength;
        CopyMemory(@Client^.Map[Client^.MapLength], Data, Length);
        Inc(Client^.MapLength, Length);
        if (Length = LongWord(Client^.Mtu) - 1) and (Client^.MapLength < MaximumMap) then
          SendRead(Client, MapHandle(Client), Client^.MapLength)
        else
        begin
          Client^.Cursor := 0;
          NextReference(Client);
        end;
      end;
    StepReferences:
      begin
        Characteristic := @Client^.Characteristics[Client^.Cursor];
        if Length >= 2 then
        begin
          Characteristic^.ReportId := Data[0];
          Characteristic^.ReportType := Data[1];
        end;
        Inc(Client^.Cursor);
        NextReference(Client);
      end;
  end;
end;

{ An error answered the request: the end of a list, or a step that
  cannot go on. }
procedure TakeError(Client: PGattClient; Data: PByte; Length: LongWord);
var
  Code: Byte;
begin
  if Length < 4 then
    Exit;
  Code := Data[3];
  case Client^.Step of
    StepServices:
      Fail(Client, 'the device has no HID service');
    StepCharacteristics:
      if Code = AttErrorAttributeNotFound then
        StartDescriptors(Client)
      else
        Fail(Client, 'the HID service''s characteristics could not be read');
    StepDescriptors:
      if Code = AttErrorAttributeNotFound then
        StartReportMap(Client)
      else
        Fail(Client, 'the HID service''s descriptors could not be read');
    StepReportMap:
      if (Code = $07) and (Client^.MapLength > 0) then
      begin
        { Invalid offset: the map ended at a multiple of the MTU. }
        Client^.Cursor := 0;
        NextReference(Client);
      end
      else
        Fail(Client, 'the report map could not be read (is the link encrypted?)');
    StepReferences:
      begin
        Inc(Client^.Cursor);
        NextReference(Client);
      end;
    StepConfigure:
      NextConfiguration(Client);
    StepMtu:
      StartServices(Client);
  end;
end;

procedure HandleNotification(Client: PGattClient; Data: PByte; Length: LongWord);
var
  Handle: Word;
  Index: Integer;
  Report: array[0..OurMtu] of Byte;
begin
  if (Client = nil) or not Client^.Started or (Length < 2) then
    Exit;
  Handle := ReadWordAt(Data);
  for Index := 0 to Client^.CharacteristicCount - 1 do
    if (Client^.Characteristics[Index].ValueHandle = Handle) and
       (Client^.Characteristics[Index].Uuid = UuidReport) then
    begin
      if Client^.Input.Description.UsesReportIds and (Length - 2 < OurMtu) then
      begin
        Report[0] := Client^.Characteristics[Index].ReportId;
        CopyMemory(@Report[1], Data + 2, Length - 2);
        HandleBluetoothHidReport(@Client^.Input, @Report[0], Length - 1);
      end
      else
        HandleBluetoothHidReport(@Client^.Input, Data + 2, Length - 2);
      Exit;
    end;
end;

{ Writes an output or feature report (its id first when ids are used). }
function SendHogpReport(Context: Pointer; ReportType: Byte; Data: PByte; Length: LongWord): Boolean;
var
  Client: PGattClient;
  Taken: Boolean;
  Index: Integer;
  ReportId: Byte;
  Message: array[0..OurMtu + 2] of Byte;
begin
  Result := False;
  Client := PGattClient(Context);
  Taken := LockStack;
  if (Client^.Connection <> nil) and Client^.Started and (Length > 0) then
  begin
    ReportId := 0;
    if Client^.Input.Description.UsesReportIds then
    begin
      ReportId := Data[0];
      Inc(Data);
      Dec(Length);
    end;
    for Index := 0 to Client^.CharacteristicCount - 1 do
      if (Client^.Characteristics[Index].Uuid = UuidReport) and
         (Client^.Characteristics[Index].ReportType = ReportType) and
         (Client^.Characteristics[Index].ReportId = ReportId) and (Length + 3 <= Client^.Mtu) then
      begin
        Message[0] := AttWriteCommand;
        WriteWordAt(@Message[1], Client^.Characteristics[Index].ValueHandle);
        CopyMemory(@Message[3], Data, Length);
        Result := SendL2capFrame(Client^.Connection, L2capAttributeChannel, @Message[0], Length + 3);
        Break;
      end;
  end;
  UnlockStack(Taken);
end;

{ --- Our server side ------------------------------------------------------------------ }

procedure AnswerRequest(Connection: PConnection; Data: PByte; Length: LongWord);
var
  Answer: array[0..4] of Byte;
begin
  if Data[0] = AttExchangeMtuRequest then
  begin
    Answer[0] := AttExchangeMtuResponse;
    WriteWordAt(@Answer[1], OurMtu);
    SendAtt(Connection, @Answer[0], 3);
    if (Length >= 3) and (ClientOf(Connection) <> nil) and (ReadWordAt(Data + 1) < OurMtu) and
       (ReadWordAt(Data + 1) >= 23) then
      ClientOf(Connection)^.Mtu := ReadWordAt(Data + 1);
    Exit;
  end;
  { Commands (bit 6) get no answer. }
  if (Data[0] and $40) <> 0 then
    Exit;
  Answer[0] := AttErrorResponse;
  Answer[1] := Data[0];
  if Length >= 3 then
    WriteWordAt(@Answer[2], ReadWordAt(Data + 1))
  else
    WriteWordAt(@Answer[2], 0);
  if Data[0] in [AttFindInformationRequest, AttReadByTypeRequest, AttReadByGroupTypeRequest, $06] then
    Answer[4] := AttErrorAttributeNotFound
  else
    Answer[4] := AttErrorRequestNotSupported;
  SendAtt(Connection, @Answer[0], 5);
end;

procedure HandleAttFrame(Connection: PConnection; Data: PByte; Length: LongWord);
var
  Client: PGattClient;
  Opcode: Byte;
  Confirmation: Byte;
begin
  if Length = 0 then
    Exit;
  Client := ClientOf(Connection);
  Opcode := Data[0];
  case Opcode of
    AttExchangeMtuResponse:
      if (Client <> nil) and (Client^.Step = StepMtu) then
      begin
        if Length >= 3 then
        begin
          Client^.Mtu := ReadWordAt(Data + 1);
          if Client^.Mtu > OurMtu then
            Client^.Mtu := OurMtu;
          if Client^.Mtu < 23 then
            Client^.Mtu := 23;
        end;
        StartServices(Client);
      end;
    AttErrorResponse:
      if Client <> nil then
        TakeError(Client, Data + 1, Length - 1);
    AttReadByGroupTypeResponse:
      if (Client <> nil) and (Client^.Step = StepServices) then
        TakeServices(Client, Data + 1, Length - 1);
    AttReadByTypeResponse:
      if (Client <> nil) and (Client^.Step = StepCharacteristics) then
        TakeCharacteristics(Client, Data + 1, Length - 1);
    AttFindInformationResponse:
      if (Client <> nil) and (Client^.Step = StepDescriptors) then
        TakeDescriptors(Client, Data + 1, Length - 1);
    AttReadResponse, AttReadBlobResponse:
      if Client <> nil then
        TakeRead(Client, Data + 1, Length - 1);
    AttWriteResponse:
      if (Client <> nil) and (Client^.Step = StepConfigure) then
        NextConfiguration(Client);
    AttHandleValueNotification:
      HandleNotification(Client, Data + 1, Length - 1);
    AttHandleValueIndication:
      begin
        HandleNotification(Client, Data + 1, Length - 1);
        Confirmation := AttHandleValueConfirmation;
        SendAtt(Connection, @Confirmation, 1);
      end;
    AttHandleValueConfirmation:
      ;
  else
    { Responses have odd opcodes below 20h; anything else is a request
      to our (empty) server. }
    if not (((Opcode and 1) <> 0) and (Opcode < $20)) then
      AnswerRequest(Connection, Data, Length);
  end;
end;

procedure ConnectHogp(Connection: PConnection);
var
  Client: PGattClient;
begin
  if not Connection^.IsLe or (Connection^.Gatt <> nil) then
    Exit;
  Client := NewClient(Connection);
  if Client = nil then
    Exit;
  Client^.Step := StepMtu;
  Packet[0] := AttExchangeMtuRequest;
  WriteWordAt(@Packet[1], OurMtu);
  SendAtt(Connection, @Packet[0], 3);
end;

procedure StopGattOnConnection(Connection: PConnection);
var
  Client: PGattClient;
begin
  Client := ClientOf(Connection);
  if Client = nil then
    Exit;
  if Client^.Started then
    StopBluetoothHidInput(@Client^.Input);
  Client^.Started := False;
  Client^.Connection := nil;
  Connection^.Gatt := nil;
end;

end.
