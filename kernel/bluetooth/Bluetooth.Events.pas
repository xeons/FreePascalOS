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
  HCI events once the controller runs: each to the part of the stack
  it is for (command flow control, discovery, links, pairing, the LE
  security manager's key and DHKey). Under the stack's lock, on the
  controller's thread.
}
unit Bluetooth.Events;

{$mode objfpc}
{$pointermath on}

interface

uses
  Bluetooth.Controller;

procedure HandleHciEvent(Controller: PBluetoothController; Packet: PByte; Length: LongWord);

implementation

uses
  Abi.SystemCalls,
  Bluetooth.Definitions,
  Bluetooth.Packets,
  Bluetooth.Devices,
  Bluetooth.Connections,
  Bluetooth.Discovery,
  Bluetooth.Pairing,
  Bluetooth.Smp,
  Bluetooth.Profiles,
  Bluetooth.ScoRules,
  Bluetooth.Sco,
  Bluetooth.UserEvents,
  Debug.Output;

procedure WriteLink(Connection: PConnection; Text: PChar; Reason: Byte);
var
  Index: Integer;
begin
  DebugBeginMessage;
  DebugWriteTag('bluetooth');
  for Index := 5 downto 0 do
  begin
    DebugWriteHex(Connection^.Address[Index], 2);
    if Index > 0 then
      DebugWrite(':');
  end;
  if Connection^.IsLe then
    DebugWrite(' (LE)');
  DebugWrite(' ');
  DebugWrite(Text);
  if (Connection^.Device <> nil) and (Connection^.Device^.Name[0] <> #0) then
  begin
    DebugWrite(' ''');
    DebugWrite(@Connection^.Device^.Name[0]);
    DebugWrite('''');
  end;
  if Reason <> 0 then
  begin
    DebugWrite(', reason ');
    DebugWriteHex(Reason, 2);
  end;
  DebugWriteLine('');
  DebugEndMessage;
end;

{ A command that failed at once (Command Status with an error). }
procedure CommandFailed(Opcode: Word; Status: Byte);
var
  Address: TBluetoothAddress;
begin
  case Opcode of
    OpCreateConnection, OpLeCreateConnection:
      if AttemptAddress(Address) then
        LinkAttemptFailed(Address, Status);
    OpLeGenerateDhKey:
      HandleDhKey(Status, nil);
    OpLeReadLocalP256PublicKey:
      HandleLocalPublicKey(Status, nil);
    OpInquiry:
      HandleInquiryComplete;
    OpSetupSynchronousConnection, OpEnhancedSetupSynchronousConnection, OpAcceptSynchronousConnection:
      ScoCommandFailed(Opcode, Status);
  end;
end;

procedure HandleConnectionComplete(Parameters: PByte; Length: LongWord);
var
  Address: TBluetoothAddress;
  Connection: PConnection;
begin
  if Length < 11 then
    Exit;
  Move(Parameters[3], Address[0], 6);
  ForgetIncomingLink(Address);
  if Parameters[0] <> HciSuccess then
  begin
    LinkAttemptFailed(Address, Parameters[0]);
    Exit;
  end;
  { SCO links come by Synchronous Connection Complete. }
  if Parameters[9] <> 1 then
    Exit;
  Connection := AddConnection(ReadWordAt(Parameters + 1), Address, BluetoothAddressBrEdr, False, True);
  if Connection = nil then
  begin
    { No room for another link. }
    Address[0] := Parameters[1];
    Address[1] := Parameters[2];
    Address[2] := $0D;
    QueueCommand(OpDisconnect, @Address[0], 3);
    Exit;
  end;
  Connection^.Encrypted := Parameters[10] <> 0;
  WriteLink(Connection, 'connected', 0);
  { hci_conn_complete_evt: the remote's features, for the voice link's
    packet types among others. }
  QueueCommand(OpReadRemoteFeatures, Parameters + 1, 2);
  LinkCameUp(Connection);
end;

procedure HandleConnectionRequest(Parameters: PByte; Length: LongWord);
var
  Address: TBluetoothAddress;
  Device: PKnownDevice;
  Reply: array[0..6] of Byte;
  Controller: PBluetoothController;
begin
  if Length < 10 then
    Exit;
  if (Parameters[9] = LinkTypeSco) or (Parameters[9] = LinkTypeEsco) then
  begin
    HandleScoConnectionRequest(Parameters, Length);
    Exit;
  end;
  Move(Parameters^, Address[0], 6);
  Device := FindKnownDevice(Address, BluetoothAddressBrEdr);
  Controller := BluetoothController;
  Move(Address[0], Reply[0], 6);
  { ACL from a bonded device, or anyone while we are discoverable; no
    voice links (SCO, eSCO). }
  if (Parameters[9] = 1) and (IsPaired(Device) or Controller^.Discoverable) then
  begin
    { Stay peripheral: devices that want to be central get their way. }
    Reply[6] := 1;
    QueueCommand(OpAcceptConnectionRequest, @Reply[0], 7);
    NoteIncomingLink(Address);
    if Device = nil then
    begin
      Device := FindOrAddKnownDevice(Address, BluetoothAddressBrEdr);
      if Device <> nil then
      begin
        Device^.ClassOfDevice := Parameters[6] or (LongWord(Parameters[7]) shl 8) or (LongWord(Parameters[8]) shl 16);
        ClassifyByClassOfDevice(Device);
      end;
    end;
  end
  else
  begin
    Reply[6] := HciConnectionRejectedSecurity;
    if Parameters[9] <> 1 then
      Reply[6] := $0D;
    QueueCommand(OpRejectConnectionRequest, @Reply[0], 7);
  end;
end;

procedure HandleDisconnection(Parameters: PByte; Length: LongWord);
var
  Connection: PConnection;
begin
  if (Length < 4) or (Parameters[0] <> HciSuccess) then
    Exit;
  if HandleScoDisconnection(ReadWordAt(Parameters + 1), Parameters[3]) then
    Exit;
  Connection := ConnectionByHandle(ReadWordAt(Parameters + 1));
  if Connection = nil then
    Exit;
  WriteLink(Connection, 'disconnected', Parameters[3]);
  RemoveConnection(Connection, Parameters[3]);
end;

procedure HandleCompletedPackets(Controller: PBluetoothController; Parameters: PByte; Length: LongWord);
var
  Count, Index: LongWord;
begin
  if Length < 1 then
    Exit;
  Count := Parameters[0];
  { No handles: nothing (the counter is unsigned). }
  if (Count = 0) or (1 + Count * 4 > Length) then
    Exit;
  for Index := 0 to Count - 1 do
    CompleteAclPackets(Controller, ReadWordAt(Parameters + 1 + Index * 4) and $0FFF,
      ReadWordAt(Parameters + 1 + Index * 4 + 2));
end;

procedure HandleLeConnectionComplete(Parameters: PByte; Length: LongWord);
var
  Address: TBluetoothAddress;
  Connection: PConnection;
  AddressType: Byte;
begin
  if Length < 18 then
    Exit;
  Move(Parameters[5], Address[0], 6);
  if Parameters[0] <> HciSuccess then
  begin
    LinkAttemptFailed(Address, Parameters[0]);
    Exit;
  end;
  AddressType := AbiLeAddressType(Parameters[4]);
  Connection := AddConnection(ReadWordAt(Parameters + 1), Address, AddressType, True, Parameters[3] = 0);
  if Connection = nil then
    Exit;
  WriteLink(Connection, 'connected', 0);
  LinkCameUp(Connection);
end;

procedure HandleLeMeta(Parameters: PByte; Length: LongWord);
const
  LeEnhancedConnectionComplete = $0A;
var
  Reply: array[0..13] of Byte;
  Legacy: array[0..17] of Byte;
begin
  if Length < 1 then
    Exit;
  case Parameters[0] of
    LeConnectionComplete:
      HandleLeConnectionComplete(Parameters + 1, Length - 1);
    LeEnhancedConnectionComplete:
      { The event mask Linux builds asks for it where the controller
        has LL privacy or extended advertising: the same fields with
        the local and peer resolvable addresses (12 bytes) after the
        peer's address. }
      if Length >= 31 then
      begin
        Move(Parameters[1], Legacy[0], 11);
        Move(Parameters[24], Legacy[11], 7);
        HandleLeConnectionComplete(@Legacy[0], 18);
      end;
    LeAdvertisingReport:
      HandleAdvertisingReports(Parameters + 1, Length - 1);
    LeReadLocalP256PublicKeyComplete:
      if Length >= 66 then
        HandleLocalPublicKey(Parameters[1], Parameters + 2);
    LeGenerateDhKeyComplete:
      if Length >= 34 then
        HandleDhKey(Parameters[1], Parameters + 2);
    LeLongTermKeyRequest:
      if Length >= 3 then
      begin
        { We are never peripheral. }
        WriteWordAt(@Reply[0], ReadWordAt(Parameters + 1));
        QueueCommand($201B, @Reply[0], 2);
      end;
    LeRemoteConnectionParameterRequest:
      if Length >= 11 then
      begin
        { Taken as asked: handle, interval min and max, latency,
          timeout, then the connection event lengths. }
        Move(Parameters[1], Reply[0], 10);
        WriteWordAt(@Reply[10], 0);
        WriteWordAt(@Reply[12], 0);
        QueueCommand(OpLeRemoteConnectionParameterReply, @Reply[0], 14);
      end;
  end;
end;

procedure HandleHardwareError(Controller: PBluetoothController; Code: Byte);
begin
  DebugBeginMessage;
  DebugWriteTag('bluetooth');
  DebugWrite('hardware error ');
  DebugWriteHex(Code, 2);
  DebugWriteLine(': closing and opening the controller');
  DebugEndMessage;
  { hci_error_reset: the vendor's part, then close and open (the
    thread). }
  Controller^.HardwareErrorCode := Code;
  Controller^.NeedsHardwareError := True;
end;

procedure HandleRemoteFeatures(Parameters: PByte; Length: LongWord);
var
  Connection: PConnection;
begin
  if (Length < 11) or (Parameters[0] <> HciSuccess) then
    Exit;
  Connection := ConnectionByHandle(ReadWordAt(Parameters + 1));
  if Connection = nil then
    Exit;
  Move(Parameters[3], Connection^.RemoteFeatures[0], 8);
  Connection^.HasRemoteFeatures := True;
end;

procedure HandleHciEvent(Controller: PBluetoothController; Packet: PByte; Length: LongWord);
var
  Code: Byte;
  Parameters: PByte;
  ParameterLength: LongWord;
  CommandResult: TCommandResult;
begin
  if not ParseHciEvent(Packet, Length, Code, Parameters, ParameterLength) then
    Exit;
  case Code of
    EventCommandComplete, EventCommandStatus:
      if ParseCommandResult(Code, Parameters, ParameterLength, CommandResult) then
      begin
        TakeCommandCredits(Controller, CommandResult.Credits, CommandResult.Opcode);
        if CommandResult.IsStatus and (CommandResult.Status <> HciSuccess) then
          CommandFailed(CommandResult.Opcode, CommandResult.Status);
      end;
    EventInquiryComplete:
      HandleInquiryComplete;
    EventInquiryResult, EventInquiryResultWithRssi, EventExtendedInquiryResult:
      HandleInquiryResult(Code, Parameters, ParameterLength);
    EventRemoteNameRequestComplete:
      HandleRemoteName(Parameters, ParameterLength);
    EventConnectionComplete:
      HandleConnectionComplete(Parameters, ParameterLength);
    EventConnectionRequest:
      HandleConnectionRequest(Parameters, ParameterLength);
    EventDisconnectionComplete:
      HandleDisconnection(Parameters, ParameterLength);
    EventNumberOfCompletedPackets:
      HandleCompletedPackets(Controller, Parameters, ParameterLength);
    EventEncryptionChange:
      if ParameterLength >= 4 then
        HandleEncryptionChange(Parameters[0], ReadWordAt(Parameters + 1), Parameters[3] <> 0);
    EventEncryptionKeyRefreshComplete:
      if ParameterLength >= 3 then
        HandleEncryptionChange(Parameters[0], ReadWordAt(Parameters + 1), True);
    EventAuthenticationComplete, EventLinkKeyRequest, EventIoCapabilityRequest, EventIoCapabilityResponse,
    EventUserConfirmationRequest, EventUserPasskeyRequest, EventUserPasskeyNotification, EventPinCodeRequest,
    EventLinkKeyNotification, EventSimplePairingComplete:
      HandlePairingEvent(Code, Parameters, ParameterLength);
    EventLeMeta:
      HandleLeMeta(Parameters, ParameterLength);
    EventHardwareError:
      if ParameterLength >= 1 then
        HandleHardwareError(Controller, Parameters[0]);
    EventReadRemoteFeaturesComplete:
      HandleRemoteFeatures(Parameters, ParameterLength);
    EventSynchronousConnectionComplete:
      HandleSynchronousConnectionComplete(Parameters, ParameterLength);
    EventSynchronousConnectionChanged:
      HandleSynchronousConnectionChanged(Parameters, ParameterLength);
  end;
end;

end.
