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
  SDP on L2CAP PSM 1, as bluetoothd's sdpd (the server: our records,
  Bluetooth.SdpServer) and its SDP client (lib/sdp.c's service search
  attribute requests with continuation, as profiles/input and
  profiles/audio ask): one Service Search Attribute request for a
  service class UUID, the attribute lists gathered through each
  continuation state, then what the profile wanted from them: the HID
  report descriptor, the RFCOMM channel and features of a hands-free
  unit or headset.
}
unit BluetoothService.Sdp;

{$mode objfpc}
{$H+}

interface

uses
  SysUtils,
  Bluetooth.Packets,
  Bluetooth.SdpElements,
  Bluetooth.SdpServer,
  BluetoothService.Links;

const
  SdpPsm = $0001;
  { The attribute bytes kept for one query. }
  SdpQueryCapacity = 8192;
  SdpAnswerMaximum = 1000;

type
  TSdpClient = class;
  TSdpDone = procedure(Client: TSdpClient; Found: Boolean) of object;

  TSdpClient = class
  private
    FTransaction: Word;
    procedure SendRequest(Continuation: PByte; ContinuationLength: Byte);
  public
    Channel: TBluetoothChannel;
    Uuid: Word;
    First, Last: Word;
    Lists: TBytes;
    Finished: Boolean;
    Found: Boolean;
    OnDone: TSdpDone;
    constructor Create(SdpChannel: TBluetoothChannel; ServiceUuid, FirstAttribute, LastAttribute: Word);
    { The channel came open: the first request. }
    procedure Opened;
    procedure Received(Data: PByte; Length: LongWord);
    procedure Closed;
    function HidDescriptor(out Descriptor: TBytes): Boolean;
    function RfcommChannel(out Channel_: Byte; out Features: Word): Boolean;
  end;

{ One request to our server: the answer to send (empty: none). }
function AnswerSdp(Data: PByte; Length: LongWord; Mtu: LongWord): TBytes;

implementation

constructor TSdpClient.Create(SdpChannel: TBluetoothChannel; ServiceUuid, FirstAttribute, LastAttribute: Word);
begin
  inherited Create;
  Channel := SdpChannel;
  Uuid := ServiceUuid;
  First := FirstAttribute;
  Last := LastAttribute;
end;

procedure TSdpClient.SendRequest(Continuation: PByte; ContinuationLength: Byte);
var
  Writer: TPacketWriter;
  Request: array[0..63] of Byte;
begin
  Inc(FTransaction);
  StartWriter(Writer, @Request[0], SizeOf(Request));
  BuildSdpSearchAttributeRequest(Writer, FTransaction, Uuid, First, Last, SdpAnswerMaximum, Continuation,
    ContinuationLength);
  Channel.Send(@Request[0], Writer.Length);
end;

procedure TSdpClient.Opened;
begin
  SetLength(Lists, 0);
  Finished := False;
  SendRequest(nil, 0);
end;

procedure TSdpClient.Received(Data: PByte; Length: LongWord);
var
  Transaction: Word;
  Part, Continuation: PByte;
  PartLength: LongWord;
  ContinuationLength: Byte;
  Old: Integer;
begin
  if Finished then
    Exit;
  if not ParseSdpSearchAttributeResponse(Data, Length, Transaction, Part, PartLength, Continuation,
    ContinuationLength) or (Transaction <> FTransaction) or
    (System.Length(Lists) + PartLength > SdpQueryCapacity) then
  begin
    Finished := True;
    Found := False;
    if Assigned(OnDone) then
      OnDone(Self, False);
    Exit;
  end;
  Old := System.Length(Lists);
  SetLength(Lists, Old + PartLength);
  if PartLength > 0 then
    Move(Part^, Lists[Old], PartLength);
  if ContinuationLength > 0 then
  begin
    SendRequest(Continuation, ContinuationLength);
    Exit;
  end;
  Finished := True;
  Found := (System.Length(Lists) > 0) and SdpListsHaveRecord(@Lists[0], System.Length(Lists));
  if Assigned(OnDone) then
    OnDone(Self, Found);
end;

procedure TSdpClient.Closed;
begin
  if Finished then
    Exit;
  Finished := True;
  Found := False;
  if Assigned(OnDone) then
    OnDone(Self, False);
end;

function TSdpClient.HidDescriptor(out Descriptor: TBytes): Boolean;
var
  Start: PByte;
  DescriptorLength: LongWord;
begin
  SetLength(Descriptor, 0);
  Result := (Length(Lists) > 0) and FindSdpHidDescriptor(@Lists[0], Length(Lists), Start, DescriptorLength) and
    (DescriptorLength > 0);
  if not Result then
    Exit;
  SetLength(Descriptor, DescriptorLength);
  Move(Start^, Descriptor[0], DescriptorLength);
end;

function TSdpClient.RfcommChannel(out Channel_: Byte; out Features: Word): Boolean;
begin
  Channel_ := 0;
  Features := 0;
  Result := (Length(Lists) > 0) and FindSdpRfcommChannel(@Lists[0], Length(Lists), Channel_, Features);
end;

function AnswerSdp(Data: PByte; Length: LongWord; Mtu: LongWord): TBytes;
var
  Answer: array[0..1023] of Byte;
  Capacity, AnswerLength: LongWord;
begin
  Result := nil;
  Capacity := SizeOf(Answer);
  if (Mtu > 0) and (Mtu < Capacity) then
    Capacity := Mtu;
  AnswerLength := AnswerSdpRequest(Data, Length, @Answer[0], Capacity);
  SetLength(Result, AnswerLength);
  if AnswerLength > 0 then
    Move(Answer[0], Result[0], AnswerLength);
end;

end.
