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
  AVRCP target over AVCTP (PSM 23), as BlueZ's avctp.c and avrcp.c
  answer a headset's remote control: UNIT INFO and SUBUNIT INFO (a
  panel subunit), PASS THROUGH (play, pause, stop, next, previous,
  volume, mute), each press and release a consumer control report on
  a user-mode HID device (/dev/uhid; the kernel's HID core turns the
  usages into the media keys the shell acts on, as bluetoothd's
  uinput device does on Linux); and the vendor dependent commands of
  the Bluetooth SIG company: Get Capabilities (company ids, events),
  Register Notification (status and track changed, interim then
  changed), Get Play Status and Get Element Attributes (no track
  information: nothing plays named). Other commands: NOT IMPLEMENTED
  as avctp.c answers them, an unknown profile id with the IPID bit.
}
unit BluetoothService.Avrcp;

{$mode objfpc}
{$H+}

interface

uses
  SysUtils,
  BluetoothService.Links;

const
  AvctpPsm = 23;
  AvctpCommand = 0;
  AvctpResponse = 1;
  AvctpHeaderLength = 3;
  AvRemoteProfileId = $110E;

  AvcControl = $0;
  AvcStatus = $1;
  AvcNotify = $3;
  AvcNotImplemented = $8;
  AvcAccepted = $9;
  AvcRejected = $A;
  AvcStable = $C;
  AvcChanged = $D;
  AvcInterim = $F;

  AvcOperationVendorDependent = $00;
  AvcOperationUnitInfo = $30;
  AvcOperationSubunitInfo = $31;
  AvcOperationPassThrough = $7C;
  AvcSubunitPanel = $09;

  AvcVolumeUp = $41;
  AvcVolumeDown = $42;
  AvcMute = $43;
  AvcPlay = $44;
  AvcStop = $45;
  AvcPause = $46;
  AvcForward = $4B;
  AvcBackward = $4C;

  IeeeBluetoothSig = $001958;
  AvrcpGetCapabilities = $10;
  AvrcpGetElementAttributes = $20;
  AvrcpGetPlayStatus = $30;
  AvrcpRegisterNotification = $31;
  CapabilityCompanyId = $02;
  CapabilityEventsSupported = $03;
  AvrcpEventStatusChanged = $01;
  AvrcpEventTrackChanged = $02;
  AvrcpStatusInvalidCommand = $00;
  AvrcpStatusInvalidParameter = $01;
  AvrcpStatusParameterNotFound = $02;
  AvrcpPlayStatusStopped = $00;
  AvrcpPlayStatusPlaying = $01;
  AvrcpPlayStatusPaused = $02;

  { avrcp.c's target record. }
  AvrcpTargetVersion = $0106;
  AvctpVersion = $0104;
  AvrcpTargetFeatures = $0001 or $0002 or $0004 or $0008 or $0010;

type
  TAvrcpTarget = class
  private
    FStatusLabel: Integer;
    FTrackLabel: Integer;
    FHidMade: Boolean;
    procedure Reply(TransactionLabel: Byte; const Body: TBytes);
    procedure HandlePassThrough(var Frame: TBytes);
    procedure HandleVendor(TransactionLabel: Byte; var Frame: TBytes);
    procedure PressUsage(Usage: Word);
  public
    Control: TBluetoothChannel;
    Hid: THidSink;
    PlayStatus: Byte;
    { The usages sent (press then release) for the tests' log. }
    LastUsage: Word;
    constructor Create(Channel: TBluetoothChannel; Sink: THidSink);
    procedure Received(Data: PByte; Length: LongWord);
    { The stream started or stopped: a changed status notification. }
    procedure SetPlaying(Playing: Boolean);
  end;

{ The consumer control descriptor of AVRCP's input device. }
function AvrcpHidDescriptor: TBytes;
{ The consumer usage of a pass through operation; 0 if none. }
function UsageOfOperation(Operation: Byte): Word;

implementation

function AvrcpHidDescriptor: TBytes;
const
  Bytes: array[0..22] of Byte = (
    $05, $0C,        { Usage Page (Consumer) }
    $09, $01,        { Usage (Consumer Control) }
    $A1, $01,        { Collection (Application) }
    $15, $00,        { Logical Minimum (0) }
    $26, $FF, $03,   { Logical Maximum (1023) }
    $19, $00,        { Usage Minimum (0) }
    $2A, $FF, $03,   { Usage Maximum (1023) }
    $75, $10,        { Report Size (16) }
    $95, $01,        { Report Count (1) }
    $81, $00,        { Input (Data, Array, Absolute) }
    $C0);            { End Collection }
begin
  Result := nil;
  SetLength(Result, SizeOf(Bytes));
  Move(Bytes[0], Result[0], SizeOf(Bytes));
end;

function UsageOfOperation(Operation: Byte): Word;
begin
  { As bluetoothd's uinput keys: KEY_PLAYCD, KEY_PAUSECD, KEY_STOPCD,
    KEY_NEXTSONG, KEY_PREVIOUSSONG, the volume keys. }
  case Operation of
    AvcPlay: Result := $00B0;
    AvcPause: Result := $00B1;
    AvcStop: Result := $00B7;
    AvcForward: Result := $00B5;
    AvcBackward: Result := $00B6;
    AvcVolumeUp: Result := $00E9;
    AvcVolumeDown: Result := $00EA;
    AvcMute: Result := $00E2;
  else
    Result := 0;
  end;
end;

constructor TAvrcpTarget.Create(Channel: TBluetoothChannel; Sink: THidSink);
begin
  inherited Create;
  Control := Channel;
  Hid := Sink;
  FStatusLabel := -1;
  FTrackLabel := -1;
  PlayStatus := AvrcpPlayStatusStopped;
end;

procedure TAvrcpTarget.Reply(TransactionLabel: Byte; const Body: TBytes);
var
  Packet: TBytes;
begin
  SetLength(Packet, AvctpHeaderLength + Length(Body));
  Packet[0] := (TransactionLabel shl 4) or (AvctpResponse shl 1);
  Packet[1] := AvRemoteProfileId shr 8;
  Packet[2] := AvRemoteProfileId and $FF;
  if Length(Body) > 0 then
    Move(Body[0], Packet[AvctpHeaderLength], Length(Body));
  Control.SendBytes(Packet);
end;

procedure TAvrcpTarget.PressUsage(Usage: Word);
var
  Report: array[0..1] of Byte;
begin
  if Hid = nil then
    Exit;
  if not FHidMade then
    FHidMade := Hid.Make('Bluetooth remote control', $05, 0, 0, 0, AvrcpHidDescriptor) = 0;
  Report[0] := Usage and $FF;
  Report[1] := Usage shr 8;
  Hid.Input(@Report[0], 2);
  LastUsage := Usage;
end;

procedure TAvrcpTarget.HandlePassThrough(var Frame: TBytes);
var
  Operation, Usage: Word;
  Released: Boolean;
begin
  { Frame: ctype, subunit, opcode, operation (state bit 7), length. }
  if (Frame[0] <> AvcControl) or ((Frame[1] shr 3) <> AvcSubunitPanel) or (Length(Frame) < 5) then
  begin
    Frame[0] := AvcRejected;
    Exit;
  end;
  Operation := Frame[3] and $7F;
  Released := (Frame[3] and $80) <> 0;
  Usage := UsageOfOperation(Operation);
  if Usage = 0 then
  begin
    Frame[0] := AvcNotImplemented;
    Exit;
  end;
  if Released then
    PressUsage(0)
  else
    PressUsage(Usage);
  Frame[0] := AvcAccepted;
end;

procedure PutWord(var Frame: TBytes; Offset: Integer; Value: Word);
begin
  Frame[Offset] := Value shr 8;
  Frame[Offset + 1] := Value and $FF;
end;

procedure TAvrcpTarget.HandleVendor(TransactionLabel: Byte; var Frame: TBytes);
var
  Company: LongWord;
  PduId: Byte;
  ParametersLength: Word;
  Event: Byte;

  procedure Answer(Code: Byte; const Parameters: array of Byte);
  var
    Index: Integer;
  begin
    SetLength(Frame, 10 + Length(Parameters));
    Frame[0] := Code;
    Frame[7] := 0;
    PutWord(Frame, 8, Length(Parameters));
    for Index := 0 to High(Parameters) do
      Frame[10 + Index] := Parameters[Index];
  end;

begin
  { ctype, subunit, opcode, company (3), PDU id, packet type, length
    (2); as avrcp.c's handle_vendordep_pdu checks them. }
  if Length(Frame) < 6 then
  begin
    Frame[0] := AvcRejected;
    Exit;
  end;
  Company := (Frame[3] shl 16) or (Frame[4] shl 8) or Frame[5];
  if Company <> IeeeBluetoothSig then
  begin
    Frame[0] := AvcNotImplemented;
    SetLength(Frame, 3);
    Exit;
  end;
  if Length(Frame) < 10 then
  begin
    SetLength(Frame, 10);
    Answer(AvcRejected, [AvrcpStatusInvalidCommand]);
    Exit;
  end;
  PduId := Frame[6];
  Frame[7] := 0;
  ParametersLength := (Frame[8] shl 8) or Frame[9];
  if Length(Frame) - 10 <> ParametersLength then
  begin
    Answer(AvcRejected, [AvrcpStatusParameterNotFound]);
    Exit;
  end;
  { Each command has its type (handler->code). }
  if ((PduId = AvrcpRegisterNotification) and (Frame[0] <> AvcNotify)) or
     ((PduId in [AvrcpGetCapabilities, AvrcpGetPlayStatus, AvrcpGetElementAttributes]) and
     (Frame[0] <> AvcStatus)) then
  begin
    Answer(AvcRejected, [AvrcpStatusInvalidCommand]);
    Exit;
  end;
  case PduId of
    AvrcpGetCapabilities:
      if ParametersLength <> 1 then
        Answer(AvcRejected, [AvrcpStatusInvalidParameter])
      else if Frame[10] = CapabilityCompanyId then
        Answer(AvcStable, [CapabilityCompanyId, 1, $00, $19, $58])
      else if Frame[10] = CapabilityEventsSupported then
        Answer(AvcStable, [CapabilityEventsSupported, 2, AvrcpEventStatusChanged, AvrcpEventTrackChanged])
      else
        Answer(AvcRejected, [AvrcpStatusInvalidParameter]);
    AvrcpGetPlayStatus:
      { Song length and position unknown ($FFFFFFFF), as avrcp.c sends
        with no player position. }
      Answer(AvcStable, [$FF, $FF, $FF, $FF, $FF, $FF, $FF, $FF, PlayStatus]);
    AvrcpGetElementAttributes:
      { No attributes: nothing names what plays. }
      Answer(AvcStable, [0]);
    AvrcpRegisterNotification:
      begin
        if ParametersLength <> 5 then
        begin
          Answer(AvcRejected, [AvrcpStatusInvalidParameter]);
          Exit;
        end;
        Event := Frame[10];
        case Event of
          AvrcpEventStatusChanged:
            begin
              FStatusLabel := TransactionLabel;
              Answer(AvcInterim, [Event, PlayStatus]);
            end;
          AvrcpEventTrackChanged:
            begin
              { No track selected: all ones (AVRCP 6.7.2). }
              FTrackLabel := TransactionLabel;
              Answer(AvcInterim, [Event, $FF, $FF, $FF, $FF, $FF, $FF, $FF, $FF]);
            end;
        else
          Answer(AvcRejected, [AvrcpStatusInvalidParameter]);
        end;
      end;
  else
    Answer(AvcRejected, [AvrcpStatusInvalidCommand]);
  end;
end;

procedure TAvrcpTarget.Received(Data: PByte; Length: LongWord);
var
  TransactionLabel: Byte;
  Frame, Body: TBytes;
  ProfileId: Word;
begin
  if Length < AvctpHeaderLength then
    Exit;
  TransactionLabel := Data[0] shr 4;
  { Single packets, commands only (we send no commands). }
  if ((Data[0] shr 2) and 3 <> 0) or ((Data[0] shr 1) and 1 <> AvctpCommand) then
    Exit;
  ProfileId := (Data[1] shl 8) or Data[2];
  if ProfileId <> AvRemoteProfileId then
  begin
    { avctp.c: the IPID bit, the header alone. }
    SetLength(Body, AvctpHeaderLength);
    Body[0] := (TransactionLabel shl 4) or (AvctpResponse shl 1) or 1;
    Body[1] := Data[1];
    Body[2] := Data[2];
    Control.SendBytes(Body);
    Exit;
  end;
  if Length < AvctpHeaderLength + 3 then
    Exit;
  SetLength(Frame, Length - AvctpHeaderLength);
  Move(Data[AvctpHeaderLength], Frame[0], Length - AvctpHeaderLength);
  Frame[0] := Frame[0] and $0F;
  case Frame[2] of
    AvcOperationUnitInfo:
      if Frame[0] <> AvcStatus then
        Frame[0] := AvcRejected
      else
      begin
        Frame[0] := AvcStable;
        if System.Length(Frame) >= 4 then
          Frame[3] := $07;
        if System.Length(Frame) >= 5 then
          Frame[4] := AvcSubunitPanel shl 3;
      end;
    AvcOperationSubunitInfo:
      if Frame[0] <> AvcStatus then
        Frame[0] := AvcRejected
      else
      begin
        Frame[0] := AvcStable;
        if System.Length(Frame) >= 5 then
          Frame[4] := AvcSubunitPanel shl 3;
      end;
    AvcOperationPassThrough:
      HandlePassThrough(Frame);
    AvcOperationVendorDependent:
      HandleVendor(TransactionLabel, Frame);
  else
    Frame[0] := AvcNotImplemented;
  end;
  Reply(TransactionLabel, Frame);
end;

procedure TAvrcpTarget.SetPlaying(Playing: Boolean);
var
  Body: TBytes;
begin
  if Playing then
    PlayStatus := AvrcpPlayStatusPlaying
  else
    PlayStatus := AvrcpPlayStatusPaused;
  if FStatusLabel < 0 then
    Exit;
  { CHANGED on the registered transaction; the controller registers
    again for the next one. }
  SetLength(Body, 12);
  Body[0] := AvcChanged;
  Body[1] := AvcSubunitPanel shl 3;
  Body[2] := AvcOperationVendorDependent;
  Body[3] := $00;
  Body[4] := $19;
  Body[5] := $58;
  Body[6] := AvrcpRegisterNotification;
  Body[7] := 0;
  Body[8] := 0;
  Body[9] := 2;
  Body[10] := AvrcpEventStatusChanged;
  Body[11] := PlayStatus;
  Reply(FStatusLabel, Body);
  FStatusLabel := -1;
end;

end.
