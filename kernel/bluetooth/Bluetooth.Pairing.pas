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
  Securing BR/EDR links: Secure Simple Pairing and the link keys it
  leaves (Core volume 2 part F, 4.2 and volume 3 part C, 5.2.2), and
  legacy PIN pairing for old devices. The controller runs the pairing;
  the host answers its questions:

  - Link Key Request: the stored key of a bonded device, or none (then
    the controller pairs).
  - IO Capability Request: we are DisplayYesNo, want general bonding
    with MITM protection (the controller drops to just works when the
    other side cannot do better).
  - User Confirmation Request: numeric comparison when both sides can
    show and confirm (the user compares six digits and says yes), or
    just works (the other side has no display): accepted at once when
    the user asked to pair, else the user is asked.
  - User Passkey Notification: a keyboard types the passkey we show.
  - PIN Code Request: legacy pairing, the user gives the PIN.
  - Link Key Notification: the new bond, handed to the Bluetooth
    service to store (Bluetooth.UserEvents).

  Securing a link (SecureConnection): Authentication Requested, then Set
  Connection Encryption; the Encryption Change event lets waiting
  channels go on. LE links are the security manager's (Bluetooth.Smp).

  Under the stack's lock.
}
unit Bluetooth.Pairing;

{$mode objfpc}
{$pointermath on}

interface

uses
  Abi.SystemCalls,
  Bluetooth.Definitions,
  Bluetooth.Connections;

{ Authenticates and encrypts the link (once). }
procedure SecureConnection(Connection: PConnection);
{ The BR/EDR pairing events. }
procedure HandlePairingEvent(Code: Byte; Parameters: PByte; Length: LongWord);
{ Encryption Change (BR/EDR and LE) and Encryption Key Refresh. }
procedure HandleEncryptionChange(Status: Byte; Handle: Word; Enabled: Boolean);
{ The user's answer to a question (Bluetooth.UserEvents). False if
  nothing was asked of that device. }
function AnswerPairingQuestion(const Answer: TAbiBluetoothAnswer): Boolean;
{ Securing the link failed or finished: tells the user (if pairing was
  asked for) and the waiting channels. }
procedure FinishSecurity(Connection: PConnection; Status: Byte);
{ What to do once the link is secure (Bluetooth.Profiles). }
procedure ForgetQuestionsFor(const Address: TBluetoothAddress);

implementation

uses
  Runtime.Memory,
  Bluetooth.Packets,
  Bluetooth.Controller,
  Bluetooth.Devices,
  Bluetooth.L2cap,
  Bluetooth.Smp,
  Bluetooth.Profiles,
  Bluetooth.UserEvents,
  Debug.Output;

const
  MaximumQuestions = 4;
  AuthenticationGeneralBondingMitm = $05;
  AuthenticationGeneralBonding = $04;

type
  TQuestion = record
    InUse: Boolean;
    Address: TBluetoothAddress;
    { BluetoothEventConfirm, ...PasskeyRequest, ...PinRequest. }
    Kind: LongWord;
  end;

var
  Questions: array[0..MaximumQuestions - 1] of TQuestion;

procedure WriteAddress(const Address: TBluetoothAddress);
var
  Index: Integer;
begin
  for Index := 5 downto 0 do
  begin
    DebugWriteHex(Address[Index], 2);
    if Index > 0 then
      DebugWrite(':');
  end;
end;

procedure Ask(const Address: TBluetoothAddress; Kind: LongWord);
var
  Index: Integer;
begin
  for Index := 0 to MaximumQuestions - 1 do
    if Questions[Index].InUse and SameBluetoothAddress(Questions[Index].Address, Address) then
    begin
      Questions[Index].Kind := Kind;
      Exit;
    end;
  for Index := 0 to MaximumQuestions - 1 do
    if not Questions[Index].InUse then
    begin
      Questions[Index].InUse := True;
      Questions[Index].Address := Address;
      Questions[Index].Kind := Kind;
      Exit;
    end;
end;

procedure ForgetQuestionsFor(const Address: TBluetoothAddress);
var
  Index: Integer;
begin
  for Index := 0 to MaximumQuestions - 1 do
    if Questions[Index].InUse and SameBluetoothAddress(Questions[Index].Address, Address) then
      Questions[Index].InUse := False;
end;

procedure SendWithAddress(Opcode: Word; const Address: TBluetoothAddress; Extra: PByte; ExtraLength: LongWord);
var
  Parameters: array[0..31] of Byte;
begin
  Move(Address[0], Parameters[0], 6);
  if ExtraLength > 0 then
    CopyMemory(@Parameters[6], Extra, ExtraLength);
  QueueCommand(Opcode, @Parameters[0], 6 + ExtraLength);
end;

procedure SecureConnection(Connection: PConnection);
var
  Parameters: array[0..2] of Byte;
begin
  if Connection^.Encrypted or Connection^.SecurityPending then
    Exit;
  Connection^.SecurityPending := True;
  if Connection^.IsLe then
  begin
    SecureLeConnection(Connection);
    Exit;
  end;
  WriteWordAt(@Parameters[0], Connection^.Handle);
  QueueCommand(OpAuthenticationRequested, @Parameters[0], 2);
end;

procedure FinishSecurity(Connection: PConnection; Status: Byte);
var
  Device: PKnownDevice;
begin
  Connection^.SecurityPending := False;
  Device := Connection^.Device;
  ForgetQuestionsFor(Connection^.Address);
  if Status = HciSuccess then
  begin
    Connection^.Encrypted := True;
    if Device <> nil then
      Device^.Flags := Device^.Flags or BluetoothDeviceEncrypted;
  end;
  if Connection^.WantsPairing and (Device <> nil) then
  begin
    Connection^.WantsPairing := False;
    PostBluetoothEvent(BluetoothEventPairingDone, Device^.Address, Device^.AddressType, Status, 0, 0,
      @Device^.Name[0]);
  end;
  ConnectionSecurityChanged(Connection, Status = HciSuccess);
  if Status = HciSuccess then
    ProfilesSecured(Connection);
end;

procedure HandleEncryptionChange(Status: Byte; Handle: Word; Enabled: Boolean);
var
  Connection: PConnection;
begin
  Connection := ConnectionByHandle(Handle);
  if Connection = nil then
    Exit;
  if Connection^.IsLe then
  begin
    if (Status = HciSuccess) and not Enabled then
      Status := HciAuthenticationFailure;
    SmpEncryptionChanged(Connection, Status);
    Exit;
  end;
  if (Status = HciSuccess) and not Enabled then
  begin
    Connection^.Encrypted := False;
    Exit;
  end;
  if Status <> HciSuccess then
  begin
    DebugBeginMessage;
    DebugWriteTag('bluetooth');
    WriteAddress(Connection^.Address);
    DebugWrite(': encryption failed, status ');
    DebugWriteHex(Status, 2);
    DebugWriteLine('');
    DebugEndMessage;
    { A stored key the device no longer has: forget it, the next
      connection pairs again. }
    if (Status = HciPinOrKeyMissing) and (Connection^.Device <> nil) then
      ZeroMemory(@Connection^.Device^.Key.LinkKey, 16);
  end;
  FinishSecurity(Connection, Status);
end;

procedure HandleLinkKeyRequest(const Address: TBluetoothAddress);
var
  Device: PKnownDevice;
begin
  Device := FindKnownDevice(Address, BluetoothAddressBrEdr);
  if (Device <> nil) and ((Device^.Key.Kinds and BluetoothKeyLink) <> 0) then
    SendWithAddress(OpLinkKeyRequestReply, Address, @Device^.Key.LinkKey[0], 16)
  else
    SendWithAddress(OpLinkKeyRequestNegativeReply, Address, nil, 0);
end;

procedure HandleIoCapabilityRequest(const Address: TBluetoothAddress);
var
  Connection: PConnection;
  Reply: array[0..2] of Byte;
begin
  Connection := ConnectionByAddress(Address);
  Reply[0] := IoCapabilityDisplayYesNo;
  Reply[1] := 0;
  Reply[2] := AuthenticationGeneralBondingMitm;
  if (Connection <> nil) and (Connection^.RemoteIoCapability = IoCapabilityNoInputNoOutput) and
     (Connection^.RemoteAuthentication <> 0) then
    Reply[2] := AuthenticationGeneralBonding;
  SendWithAddress(OpIoCapabilityRequestReply, Address, @Reply[0], 3);
end;

procedure HandleUserConfirmation(const Address: TBluetoothAddress; Value: LongWord);
var
  Connection: PConnection;
  Device: PKnownDevice;
  JustWorks: Boolean;
  Name: PChar;
begin
  Connection := ConnectionByAddress(Address);
  JustWorks := (Connection <> nil) and (Connection^.RemoteIoCapability in [IoCapabilityNoInputNoOutput,
    IoCapabilityDisplayOnly]);
  if JustWorks and (Connection <> nil) and Connection^.UserInitiated then
  begin
    SendWithAddress(OpUserConfirmationRequestReply, Address, nil, 0);
    Exit;
  end;
  Device := FindKnownDevice(Address, BluetoothAddressBrEdr);
  Name := nil;
  if Device <> nil then
    Name := @Device^.Name[0];
  Ask(Address, BluetoothEventConfirm);
  if JustWorks then
    PostBluetoothEvent(BluetoothEventConfirm, Address, BluetoothAddressBrEdr, 0, 0, BluetoothEventJustWorks, Name)
  else
    PostBluetoothEvent(BluetoothEventConfirm, Address, BluetoothAddressBrEdr, 0, Value, 0, Name);
end;

procedure PostNamed(Kind: LongWord; const Address: TBluetoothAddress; Value: LongWord);
var
  Device: PKnownDevice;
  Name: PChar;
begin
  Device := FindKnownDevice(Address, BluetoothAddressBrEdr);
  Name := nil;
  if Device <> nil then
    Name := @Device^.Name[0];
  PostBluetoothEvent(Kind, Address, BluetoothAddressBrEdr, 0, Value, 0, Name);
end;

procedure HandleLinkKeyNotification(const Address: TBluetoothAddress; Key: PByte; KeyType: Byte);
var
  Device: PKnownDevice;
begin
  Device := FindOrAddKnownDevice(Address, BluetoothAddressBrEdr);
  if Device = nil then
    Exit;
  Move(Key^, Device^.Key.LinkKey[0], 16);
  Device^.Key.LinkKeyType := KeyType;
  Device^.Key.Kinds := Device^.Key.Kinds or BluetoothKeyLink;
  Device^.Flags := Device^.Flags or BluetoothDevicePaired;
  PrepareDeviceKey(Device);
  PostBluetoothKeyEvent(Device^.Key);
  DebugBeginMessage;
  DebugWriteTag('bluetooth');
  WriteAddress(Address);
  DebugWrite(': bonded, link key type ');
  DebugWriteDecimal(KeyType);
  DebugWriteLine('');
  DebugEndMessage;
end;

procedure HandlePairingEvent(Code: Byte; Parameters: PByte; Length: LongWord);
var
  Address: TBluetoothAddress;
  Connection: PConnection;
  Handle: Word;
begin
  if Code = EventAuthenticationComplete then
  begin
    if Length < 3 then
      Exit;
    Handle := ReadWordAt(Parameters + 1);
    Connection := ConnectionByHandle(Handle);
    if Connection = nil then
      Exit;
    if Parameters[0] <> HciSuccess then
    begin
      if (Parameters[0] = HciPinOrKeyMissing) and (Connection^.Device <> nil) then
      begin
        ZeroMemory(@Connection^.Device^.Key.LinkKey, 16);
        Connection^.Device^.Key.Kinds := Connection^.Device^.Key.Kinds and not BluetoothKeyLink;
      end;
      FinishSecurity(Connection, Parameters[0]);
      Exit;
    end;
    Connection^.Authenticated := True;
    WriteWordAt(@Address[0], Handle);
    Address[2] := 1;
    QueueCommand(OpSetConnectionEncryption, @Address[0], 3);
    Exit;
  end;
  if Length < 6 then
    Exit;
  Move(Parameters^, Address[0], 6);
  case Code of
    EventLinkKeyRequest:
      HandleLinkKeyRequest(Address);
    EventIoCapabilityRequest:
      HandleIoCapabilityRequest(Address);
    EventIoCapabilityResponse:
      begin
        Connection := ConnectionByAddress(Address);
        if (Connection <> nil) and (Length >= 9) then
        begin
          Connection^.RemoteIoCapability := Parameters[6];
          Connection^.RemoteAuthentication := Parameters[8];
        end;
      end;
    EventUserConfirmationRequest:
      if Length >= 10 then
        HandleUserConfirmation(Address, ReadLongWordAt(Parameters + 6));
    EventUserPasskeyRequest:
      begin
        Ask(Address, BluetoothEventPasskeyRequest);
        PostNamed(BluetoothEventPasskeyRequest, Address, 0);
      end;
    EventUserPasskeyNotification:
      if Length >= 10 then
        PostNamed(BluetoothEventPasskeyDisplay, Address, ReadLongWordAt(Parameters + 6));
    EventPinCodeRequest:
      begin
        Ask(Address, BluetoothEventPinRequest);
        PostNamed(BluetoothEventPinRequest, Address, 0);
      end;
    EventLinkKeyNotification:
      if Length >= 23 then
        HandleLinkKeyNotification(Address, Parameters + 6, Parameters[22]);
    EventSimplePairingComplete:
      ForgetQuestionsFor(Address);
  end;
end;

function AnswerPairingQuestion(const Answer: TAbiBluetoothAnswer): Boolean;
var
  Address: TBluetoothAddress;
  Index: Integer;
  Kind: LongWord;
  Pin: array[0..16] of Byte;
  PinLength: Integer;
  Passkey: array[0..3] of Byte;
begin
  Move(Answer.Address[0], Address[0], 6);
  if Answer.AddressType <> BluetoothAddressBrEdr then
    Exit(AnswerLeQuestion(Answer));
  Result := False;
  Kind := 0;
  for Index := 0 to MaximumQuestions - 1 do
    if Questions[Index].InUse and SameBluetoothAddress(Questions[Index].Address, Address) then
    begin
      Kind := Questions[Index].Kind;
      Questions[Index].InUse := False;
      Break;
    end;
  if Kind = 0 then
    Exit;
  Result := True;
  case Kind of
    BluetoothEventConfirm:
      if Answer.Accept <> 0 then
        SendWithAddress(OpUserConfirmationRequestReply, Address, nil, 0)
      else
        SendWithAddress(OpUserConfirmationRequestNegativeReply, Address, nil, 0);
    BluetoothEventPasskeyRequest:
      if Answer.Accept <> 0 then
      begin
        WriteLongWordAt(@Passkey[0], Answer.Value);
        SendWithAddress(OpUserPasskeyRequestReply, Address, @Passkey[0], 4);
      end
      else
        SendWithAddress(OpUserPasskeyRequestNegativeReply, Address, nil, 0);
    BluetoothEventPinRequest:
      begin
        ZeroMemory(@Pin, SizeOf(Pin));
        PinLength := 0;
        while (PinLength < 16) and (Answer.Text[PinLength] <> #0) do
        begin
          Pin[PinLength + 1] := Byte(Answer.Text[PinLength]);
          Inc(PinLength);
        end;
        Pin[0] := PinLength;
        if (Answer.Accept <> 0) and (PinLength > 0) then
          SendWithAddress(OpPinCodeRequestReply, Address, @Pin[0], 17)
        else
          SendWithAddress(OpPinCodeRequestNegativeReply, Address, nil, 0);
      end;
  end;
end;

end.
