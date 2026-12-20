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
  The LE security manager (Core volume 3 part H), as central: pairing
  with LE Secure Connections (just works, numeric comparison, passkey
  entry) or, with devices that only have it, LE legacy pairing (just
  works, passkey entry), then encryption and the keys the peripheral
  hands out (its identity key, and its long term key under legacy
  pairing).

  We are KeyboardDisplay, ask for bonding, MITM protection and Secure
  Connections. The P-256 key pair and the Diffie-Hellman key are the
  controller's (HCI LE Read Local P-256 Public Key, LE Generate DHKey);
  the functions c1, s1, f4, f5, f6 and g2 are Bluetooth.SmpCrypto's.

  A bonded device is encrypted with its stored key when it connects
  (or asks with a Security Request); a key it lost makes the next
  connection pair again.

  Under the stack's lock.
}
unit Bluetooth.Smp;

{$mode objfpc}
{$pointermath on}

interface

uses
  Abi.SystemCalls,
  Bluetooth.Connections;

procedure SecureLeConnection(Connection: PConnection);
procedure HandleSmpFrame(Connection: PConnection; Data: PByte; Length: LongWord);
{ LE Read Local P-256 Public Key Complete, LE Generate DHKey Complete. }
procedure HandleLocalPublicKey(Status: Byte; Key: PByte);
procedure HandleDhKey(Status: Byte; Key: PByte);
function AnswerLeQuestion(const Answer: TAbiBluetoothAnswer): Boolean;
procedure StopSmpOnConnection(Connection: PConnection);
{ Encryption came up (or failed) on an LE link. }
procedure SmpEncryptionChanged(Connection: PConnection; Status: Byte);
procedure CheckSmpTimeouts;

implementation

uses
  Runtime.Memory,
  Memory.KernelHeap,
  Kernel.Clock,
  Kernel.Random,
  Bluetooth.Definitions,
  Bluetooth.Packets,
  Bluetooth.Controller,
  Bluetooth.Devices,
  Bluetooth.SmpCrypto,
  Bluetooth.Pairing,
  Bluetooth.UserEvents,
  Debug.Output;

const
  SmpPairingRequest = $01;
  SmpPairingResponse = $02;
  SmpPairingConfirm = $03;
  SmpPairingRandom = $04;
  SmpPairingFailed = $05;
  SmpEncryptionInformation = $06;
  SmpCentralIdentification = $07;
  SmpIdentityInformation = $08;
  SmpIdentityAddressInformation = $09;
  SmpSigningInformation = $0A;
  SmpSecurityRequest = $0B;
  SmpPairingPublicKey = $0C;
  SmpDhKeyCheck = $0D;

  FailedPasskeyEntry = $01;
  FailedConfirmValue = $04;
  FailedPairingNotSupported = $05;
  FailedUnspecified = $08;
  FailedDhKeyCheck = $0B;
  FailedNumericComparison = $0C;

  AuthBonding = $01;
  AuthMitm = $04;
  AuthSecureConnections = $08;

  KeyDistributionEncryption = $01;
  KeyDistributionIdentity = $02;

  SmpTimeoutMilliseconds = 30000;

type
  TPairingMethod = (MethodJustWorks, MethodNumericComparison, MethodPasskeyWeEnter, MethodPasskeyWeShow);

  TSmpState = (
    SmpIdle,
    SmpWaitResponse,
    { Secure Connections. }
    SmpWaitLocalKey,
    SmpWaitRemoteKey,
    SmpWaitConfirm,
    SmpWaitRandom,
    SmpWaitUser,
    SmpWaitCheck,
    { Legacy. }
    SmpLegacyWaitPasskey,
    SmpLegacyWaitConfirm,
    SmpLegacyWaitRandom,
    { Both. }
    SmpWaitEncryption,
    SmpWaitKeys);

  PSmpSession = ^TSmpSession;
  TSmpSession = record
    State: TSmpState;
    Started: QWord;
    Request: array[0..6] of Byte;
    Response: array[0..6] of Byte;
    SecureConnections: Boolean;
    Method: TPairingMethod;
    Passkey: LongWord;
    PasskeyRound: Integer;
    LocalNonce: TSmpBlock;
    RemoteNonce: TSmpBlock;
    RemoteConfirm: TSmpBlock;
    TemporaryKey: TSmpBlock;
    LocalPublic: array[0..63] of Byte;
    RemotePublic: array[0..63] of Byte;
    HaveDhKey: Boolean;
    DhKey: array[0..31] of Byte;
    MacKey: TSmpBlock;
    LongTermKey: TSmpBlock;
    RemoteCheck: TSmpBlock;
    HaveRemoteCheck: Boolean;
    UserConfirmed: Boolean;
    { Keys still to come from the peripheral (KeyDistribution*). }
    KeysExpected: Byte;
  end;

var
  { The connection waiting for the controller's public key or DHKey (one
    pairing at a time does this). }
  WaitingForController: PConnection;

procedure Fail(Connection: PConnection; Reason: Byte); forward;

function Session(Connection: PConnection): PSmpSession;
begin
  Result := PSmpSession(Connection^.Smp);
end;

procedure SendSmp(Connection: PConnection; Data: PByte; Length: LongWord);
begin
  SendL2capFrame(Connection, L2capSecurityManagerChannel, Data, Length);
end;

procedure SendBlock(Connection: PConnection; Code: Byte; constref Block: TSmpBlock);
var
  Packet: array[0..16] of Byte;
begin
  Packet[0] := Code;
  Move(Block[0], Packet[1], 16);
  SendSmp(Connection, @Packet[0], 17);
end;

procedure LocalAddress(Address: PByte);
var
  Controller: PBluetoothController;
begin
  Controller := BluetoothController;
  Move(Controller^.Address[0], Address^, 6);
  Address[6] := 0;
end;

procedure RemoteAddress(Connection: PConnection; Address: PByte);
begin
  Move(Connection^.Address[0], Address^, 6);
  Address[6] := HciLeAddressType(Connection^.AddressType);
end;

procedure WriteResult(Connection: PConnection; Text: PChar);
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
  DebugWrite(': ');
  DebugWriteLine(Text);
  DebugEndMessage;
end;

{ --- Starting ------------------------------------------------------------------ }

procedure StartEncryption(Connection: PConnection; constref Key: TSmpBlock; Rand: QWord; Ediv: Word);
var
  Parameters: array[0..27] of Byte;
begin
  WriteWordAt(@Parameters[0], Connection^.Handle);
  Move(Rand, Parameters[2], 8);
  WriteWordAt(@Parameters[10], Ediv);
  Move(Key[0], Parameters[12], 16);
  QueueCommand(OpLeEnableEncryption, @Parameters[0], 28);
end;

function NewSession(Connection: PConnection): PSmpSession;
begin
  Result := Session(Connection);
  if Result = nil then
  begin
    Result := PSmpSession(AllocateZeroedKernelMemory(SizeOf(TSmpSession)));
    Connection^.Smp := Result;
  end
  else
    ZeroMemory(@Result^, SizeOf(TSmpSession));
  if Result <> nil then
    Result^.Started := UptimeMilliseconds;
end;

procedure StartPairing(Connection: PConnection);
var
  Smp: PSmpSession;
begin
  Smp := NewSession(Connection);
  if Smp = nil then
    Exit;
  Smp^.Request[0] := SmpPairingRequest;
  Smp^.Request[1] := IoCapabilityKeyboardDisplay;
  Smp^.Request[2] := 0;
  Smp^.Request[3] := AuthBonding or AuthMitm or AuthSecureConnections;
  Smp^.Request[4] := 16;
  Smp^.Request[5] := 0;
  Smp^.Request[6] := KeyDistributionEncryption or KeyDistributionIdentity;
  Smp^.State := SmpWaitResponse;
  SendSmp(Connection, @Smp^.Request[0], 7);
end;

procedure SecureLeConnection(Connection: PConnection);
var
  Device: PKnownDevice;
  Key: TSmpBlock;
begin
  Device := Connection^.Device;
  if (Device <> nil) and ((Device^.Key.Kinds and BluetoothKeyLongTerm) <> 0) then
  begin
    Move(Device^.Key.LongTermKey[0], Key[0], 16);
    if NewSession(Connection) <> nil then
      Session(Connection)^.State := SmpWaitEncryption;
    StartEncryption(Connection, Key, Device^.Key.Rand, Device^.Key.Ediv);
    Exit;
  end;
  StartPairing(Connection);
end;

{ --- Method ------------------------------------------------------------------- }

function ChooseMethod(Smp: PSmpSession): TPairingMethod;
var
  Remote: Byte;
  Mitm: Boolean;
begin
  Remote := Smp^.Response[1];
  Mitm := ((Smp^.Request[3] or Smp^.Response[3]) and AuthMitm) <> 0;
  Result := MethodJustWorks;
  if not Mitm then
    Exit;
  case Remote of
    IoCapabilityDisplayOnly:
      Result := MethodPasskeyWeEnter;
    IoCapabilityDisplayYesNo:
      if Smp^.SecureConnections then
        Result := MethodNumericComparison
      else
        Result := MethodPasskeyWeEnter;
    IoCapabilityKeyboardOnly:
      Result := MethodPasskeyWeShow;
    IoCapabilityKeyboardDisplay:
      if Smp^.SecureConnections then
        Result := MethodNumericComparison
      else
        Result := MethodPasskeyWeShow;
  else
    Result := MethodJustWorks;
  end;
end;

procedure PostQuestion(Connection: PConnection; Kind, Value, Flags: LongWord);
var
  Name: PChar;
begin
  Name := nil;
  if Connection^.Device <> nil then
    Name := @Connection^.Device^.Name[0];
  PostBluetoothEvent(Kind, Connection^.Address, Connection^.AddressType, 0, Value, Flags, Name);
end;

function PasskeyBit(Smp: PSmpSession): Byte;
begin
  Result := $80 or ((Smp^.Passkey shr Smp^.PasskeyRound) and 1);
end;

{ --- Secure Connections ----------------------------------------------------------- }

procedure SendScConfirmIfOurs(Connection: PConnection);
var
  Smp: PSmpSession;
  Confirm: TSmpBlock;
begin
  Smp := Session(Connection);
  { Passkey entry: the initiator sends a confirm each round. }
  if Smp^.Method in [MethodPasskeyWeEnter, MethodPasskeyWeShow] then
  begin
    FillRandom(@Smp^.LocalNonce[0], 16);
    SmpF4(@Smp^.LocalPublic[0], @Smp^.RemotePublic[0], Smp^.LocalNonce, PasskeyBit(Smp), Confirm);
    SendBlock(Connection, SmpPairingConfirm, Confirm);
  end;
  Smp^.State := SmpWaitConfirm;
end;

procedure StartScAuthentication(Connection: PConnection);
var
  Smp: PSmpSession;
begin
  Smp := Session(Connection);
  Smp^.PasskeyRound := 0;
  case Smp^.Method of
    MethodPasskeyWeShow:
      begin
        FillRandom(@Smp^.Passkey, 4);
        Smp^.Passkey := Smp^.Passkey mod 1000000;
        PostQuestion(Connection, BluetoothEventPasskeyDisplay, Smp^.Passkey, 0);
        SendScConfirmIfOurs(Connection);
      end;
    MethodPasskeyWeEnter:
      begin
        Smp^.State := SmpWaitUser;
        PostQuestion(Connection, BluetoothEventPasskeyRequest, 0, 0);
      end;
  else
    { Just works and numeric comparison: the responder's confirm comes
      first. }
    FillRandom(@Smp^.LocalNonce[0], 16);
    Smp^.State := SmpWaitConfirm;
  end;
end;

{ Ea = f6(MacKey, Na, Nb, rb, IOcapA, A, B). }
procedure SendDhKeyCheck(Connection: PConnection);
var
  Smp: PSmpSession;
  R, Check: TSmpBlock;
  IoCap: array[0..2] of Byte;
  Local, Remote: array[0..6] of Byte;
begin
  Smp := Session(Connection);
  LocalAddress(@Local[0]);
  RemoteAddress(Connection, @Remote[0]);
  SmpF5(@Smp^.DhKey[0], Smp^.LocalNonce, Smp^.RemoteNonce, @Local[0], @Remote[0], Smp^.MacKey, Smp^.LongTermKey);
  ZeroMemory(@R, SizeOf(R));
  if Smp^.Method in [MethodPasskeyWeEnter, MethodPasskeyWeShow] then
    WriteLongWordAt(@R[0], Smp^.Passkey);
  IoCap[0] := Smp^.Request[1];
  IoCap[1] := Smp^.Request[2];
  IoCap[2] := Smp^.Request[3];
  SmpF6(Smp^.MacKey, Smp^.LocalNonce, Smp^.RemoteNonce, R, @IoCap[0], @Local[0], @Remote[0], Check);
  SendBlock(Connection, SmpDhKeyCheck, Check);
  Smp^.State := SmpWaitCheck;
end;

{ Both the user's yes (when one was asked) and the DHKey are needed
  before the check goes. }
procedure TrySendCheck(Connection: PConnection);
var
  Smp: PSmpSession;
begin
  Smp := Session(Connection);
  if (Smp^.State = SmpWaitUser) and Smp^.UserConfirmed and Smp^.HaveDhKey then
    SendDhKeyCheck(Connection);
end;

procedure VerifyRemoteCheck(Connection: PConnection);
var
  Smp: PSmpSession;
  R, Expected: TSmpBlock;
  IoCap: array[0..2] of Byte;
  Local, Remote: array[0..6] of Byte;
begin
  Smp := Session(Connection);
  if not Smp^.HaveRemoteCheck or (Smp^.State <> SmpWaitCheck) then
    Exit;
  LocalAddress(@Local[0]);
  RemoteAddress(Connection, @Remote[0]);
  ZeroMemory(@R, SizeOf(R));
  if Smp^.Method in [MethodPasskeyWeEnter, MethodPasskeyWeShow] then
    WriteLongWordAt(@R[0], Smp^.Passkey);
  IoCap[0] := Smp^.Response[1];
  IoCap[1] := Smp^.Response[2];
  IoCap[2] := Smp^.Response[3];
  SmpF6(Smp^.MacKey, Smp^.RemoteNonce, Smp^.LocalNonce, R, @IoCap[0], @Remote[0], @Local[0], Expected);
  if not MemoryIsEqual(@Expected[0], @Smp^.RemoteCheck[0], 16) then
  begin
    Fail(Connection, FailedDhKeyCheck);
    Exit;
  end;
  Smp^.State := SmpWaitEncryption;
  StartEncryption(Connection, Smp^.LongTermKey, 0, 0);
end;

procedure HandleScRandom(Connection: PConnection);
var
  Smp: PSmpSession;
  Expected: TSmpBlock;
begin
  Smp := Session(Connection);
  case Smp^.Method of
    MethodPasskeyWeEnter, MethodPasskeyWeShow:
      begin
        SmpF4(@Smp^.RemotePublic[0], @Smp^.LocalPublic[0], Smp^.RemoteNonce, PasskeyBit(Smp), Expected);
        if not MemoryIsEqual(@Expected[0], @Smp^.RemoteConfirm[0], 16) then
        begin
          Fail(Connection, FailedConfirmValue);
          Exit;
        end;
        Inc(Smp^.PasskeyRound);
        if Smp^.PasskeyRound < 20 then
        begin
          SendScConfirmIfOurs(Connection);
          Exit;
        end;
        Smp^.UserConfirmed := True;
        Smp^.State := SmpWaitUser;
        TrySendCheck(Connection);
      end;
  else
    SmpF4(@Smp^.RemotePublic[0], @Smp^.LocalPublic[0], Smp^.RemoteNonce, 0, Expected);
    if not MemoryIsEqual(@Expected[0], @Smp^.RemoteConfirm[0], 16) then
    begin
      Fail(Connection, FailedConfirmValue);
      Exit;
    end;
    Smp^.State := SmpWaitUser;
    if Smp^.Method = MethodNumericComparison then
      PostQuestion(Connection, BluetoothEventConfirm,
        SmpG2(@Smp^.LocalPublic[0], @Smp^.RemotePublic[0], Smp^.LocalNonce, Smp^.RemoteNonce), 0)
    else if Connection^.UserInitiated then
      Smp^.UserConfirmed := True
    else
      PostQuestion(Connection, BluetoothEventConfirm, 0, BluetoothEventJustWorks);
    TrySendCheck(Connection);
  end;
end;

{ --- Legacy ------------------------------------------------------------------- }

procedure SendLegacyConfirm(Connection: PConnection);
var
  Smp: PSmpSession;
  Confirm: TSmpBlock;
  Local, Remote: array[0..6] of Byte;
begin
  Smp := Session(Connection);
  LocalAddress(@Local[0]);
  RemoteAddress(Connection, @Remote[0]);
  FillRandom(@Smp^.LocalNonce[0], 16);
  SmpC1(Smp^.TemporaryKey, Smp^.LocalNonce, @Smp^.Request[0], @Smp^.Response[0], Local[6], @Local[0], Remote[6],
    @Remote[0], Confirm);
  SendBlock(Connection, SmpPairingConfirm, Confirm);
  Smp^.State := SmpLegacyWaitConfirm;
end;

procedure StartLegacy(Connection: PConnection);
var
  Smp: PSmpSession;
begin
  Smp := Session(Connection);
  ZeroMemory(@Smp^.TemporaryKey, 16);
  case Smp^.Method of
    MethodPasskeyWeShow:
      begin
        FillRandom(@Smp^.Passkey, 4);
        Smp^.Passkey := Smp^.Passkey mod 1000000;
        WriteLongWordAt(@Smp^.TemporaryKey[0], Smp^.Passkey);
        PostQuestion(Connection, BluetoothEventPasskeyDisplay, Smp^.Passkey, 0);
        SendLegacyConfirm(Connection);
      end;
    MethodPasskeyWeEnter:
      begin
        Smp^.State := SmpLegacyWaitPasskey;
        PostQuestion(Connection, BluetoothEventPasskeyRequest, 0, 0);
      end;
  else
    if Connection^.UserInitiated then
      SendLegacyConfirm(Connection)
    else
    begin
      Smp^.State := SmpLegacyWaitPasskey;
      PostQuestion(Connection, BluetoothEventConfirm, 0, BluetoothEventJustWorks);
    end;
  end;
end;

procedure HandleLegacyRandom(Connection: PConnection);
var
  Smp: PSmpSession;
  Expected, ShortTermKey: TSmpBlock;
  Local, Remote: array[0..6] of Byte;
  KeySize: Byte;
  Index: Integer;
begin
  Smp := Session(Connection);
  LocalAddress(@Local[0]);
  RemoteAddress(Connection, @Remote[0]);
  SmpC1(Smp^.TemporaryKey, Smp^.RemoteNonce, @Smp^.Request[0], @Smp^.Response[0], Local[6], @Local[0], Remote[6],
    @Remote[0], Expected);
  if not MemoryIsEqual(@Expected[0], @Smp^.RemoteConfirm[0], 16) then
  begin
    Fail(Connection, FailedConfirmValue);
    Exit;
  end;
  SmpS1(Smp^.TemporaryKey, Smp^.RemoteNonce, Smp^.LocalNonce, ShortTermKey);
  { The key shortened to the agreed size. }
  KeySize := Smp^.Response[4];
  if KeySize < 16 then
    for Index := KeySize to 15 do
      ShortTermKey[Index] := 0;
  Smp^.State := SmpWaitEncryption;
  StartEncryption(Connection, ShortTermKey, 0, 0);
end;

{ --- Keys and the end ------------------------------------------------------------- }

procedure Finish(Connection: PConnection);
var
  Smp: PSmpSession;
  Device: PKnownDevice;
begin
  Smp := Session(Connection);
  Device := Connection^.Device;
  if (Device <> nil) and (Smp <> nil) then
  begin
    if Smp^.SecureConnections then
    begin
      Move(Smp^.LongTermKey[0], Device^.Key.LongTermKey[0], 16);
      Device^.Key.Rand := 0;
      Device^.Key.Ediv := 0;
      Device^.Key.Kinds := Device^.Key.Kinds or BluetoothKeyLongTerm;
      Device^.Key.LongTermFlags := 2;
    end;
    Device^.Key.KeySize := Smp^.Response[4];
    if Smp^.Method <> MethodJustWorks then
      Device^.Key.LongTermFlags := Device^.Key.LongTermFlags or 1;
    if (Device^.Key.Kinds and BluetoothKeyLongTerm) <> 0 then
    begin
      Device^.Flags := Device^.Flags or BluetoothDevicePaired;
      PrepareDeviceKey(Device);
      PostBluetoothKeyEvent(Device^.Key);
      WriteResult(Connection, 'bonded (LE)');
    end;
  end;
  if Smp <> nil then
    Smp^.State := SmpIdle;
end;

procedure SmpEncryptionChanged(Connection: PConnection; Status: Byte);
var
  Smp: PSmpSession;
begin
  Smp := Session(Connection);
  if Status <> 0 then
  begin
    if (Status = HciPinOrKeyMissing) and (Connection^.Device <> nil) then
    begin
      { The peripheral lost our bond: pair again. }
      Connection^.Device^.Key.Kinds := Connection^.Device^.Key.Kinds and not BluetoothKeyLongTerm;
      Connection^.SecurityPending := True;
      StartPairing(Connection);
      Exit;
    end;
    if Smp <> nil then
      Smp^.State := SmpIdle;
    FinishSecurity(Connection, Status);
    Exit;
  end;
  if (Smp <> nil) and (Smp^.State = SmpWaitEncryption) and (Smp^.Request[0] = SmpPairingRequest) then
  begin
    Smp^.KeysExpected := Smp^.Response[6] and (KeyDistributionEncryption or KeyDistributionIdentity);
    if Smp^.SecureConnections then
      Smp^.KeysExpected := Smp^.KeysExpected and not KeyDistributionEncryption;
    Smp^.State := SmpWaitKeys;
    if Smp^.KeysExpected = 0 then
      Finish(Connection);
  end
  else if Smp <> nil then
    Smp^.State := SmpIdle;
  FinishSecurity(Connection, 0);
end;

procedure TakeKey(Connection: PConnection; Code: Byte; Data: PByte; Length: LongWord);
var
  Smp: PSmpSession;
  Device: PKnownDevice;
begin
  Smp := Session(Connection);
  Device := Connection^.Device;
  if (Smp = nil) or (Smp^.State <> SmpWaitKeys) or (Device = nil) then
    Exit;
  case Code of
    SmpEncryptionInformation:
      if Length >= 16 then
        Move(Data^, Device^.Key.LongTermKey[0], 16);
    SmpCentralIdentification:
      if Length >= 10 then
      begin
        Device^.Key.Ediv := ReadWordAt(Data);
        Move(Data[2], Device^.Key.Rand, 8);
        Device^.Key.Kinds := Device^.Key.Kinds or BluetoothKeyLongTerm;
        Smp^.KeysExpected := Smp^.KeysExpected and not KeyDistributionEncryption;
      end;
    SmpIdentityInformation:
      if Length >= 16 then
        Move(Data^, Device^.Key.IdentityKey[0], 16);
    SmpIdentityAddressInformation:
      begin
        Device^.Key.Kinds := Device^.Key.Kinds or BluetoothKeyIdentity;
        Smp^.KeysExpected := Smp^.KeysExpected and not KeyDistributionIdentity;
      end;
  end;
  if Smp^.KeysExpected = 0 then
    Finish(Connection);
end;

procedure Fail(Connection: PConnection; Reason: Byte);
var
  Packet: array[0..1] of Byte;
  Smp: PSmpSession;
begin
  Packet[0] := SmpPairingFailed;
  Packet[1] := Reason;
  SendSmp(Connection, @Packet[0], 2);
  Smp := Session(Connection);
  if Smp <> nil then
    Smp^.State := SmpIdle;
  if WaitingForController = Connection then
    WaitingForController := nil;
  DebugBeginMessage;
  DebugWriteTag('bluetooth');
  DebugWrite('LE pairing failed, reason ');
  DebugWriteHex(Reason, 2);
  DebugWriteLine('');
  DebugEndMessage;
  FinishSecurity(Connection, HciAuthenticationFailure);
end;

{ --- Frames -------------------------------------------------------------------- }

procedure HandleResponse(Connection: PConnection; Data: PByte; Length: LongWord);
var
  Smp: PSmpSession;
begin
  Smp := Session(Connection);
  if (Smp = nil) or (Smp^.State <> SmpWaitResponse) or (Length < 7) then
    Exit;
  Move(Data^, Smp^.Response[0], 7);
  if Smp^.Response[4] < 7 then
  begin
    Fail(Connection, $06);
    Exit;
  end;
  Smp^.SecureConnections := ((Smp^.Request[3] and Smp^.Response[3]) and AuthSecureConnections) <> 0;
  Smp^.Method := ChooseMethod(Smp);
  if not Smp^.SecureConnections then
  begin
    StartLegacy(Connection);
    Exit;
  end;
  if (WaitingForController <> nil) and (WaitingForController <> Connection) then
  begin
    Fail(Connection, FailedUnspecified);
    Exit;
  end;
  WaitingForController := Connection;
  Smp^.State := SmpWaitLocalKey;
  QueueCommand(OpLeReadLocalP256PublicKey, nil, 0);
end;

procedure HandleLocalPublicKey(Status: Byte; Key: PByte);
var
  Connection: PConnection;
  Smp: PSmpSession;
  Packet: array[0..64] of Byte;
begin
  Connection := WaitingForController;
  if (Connection = nil) or not Connection^.InUse then
    Exit;
  Smp := Session(Connection);
  if (Smp = nil) or (Smp^.State <> SmpWaitLocalKey) then
    Exit;
  if Status <> 0 then
  begin
    Fail(Connection, FailedUnspecified);
    Exit;
  end;
  Move(Key^, Smp^.LocalPublic[0], 64);
  Packet[0] := SmpPairingPublicKey;
  Move(Key^, Packet[1], 64);
  SendSmp(Connection, @Packet[0], 65);
  Smp^.State := SmpWaitRemoteKey;
end;

procedure HandleRemotePublicKey(Connection: PConnection; Data: PByte; Length: LongWord);
var
  Smp: PSmpSession;
begin
  Smp := Session(Connection);
  if (Smp = nil) or (Smp^.State <> SmpWaitRemoteKey) or (Length < 64) then
    Exit;
  Move(Data^, Smp^.RemotePublic[0], 64);
  if MemoryIsEqual(@Smp^.RemotePublic[0], @Smp^.LocalPublic[0], 64) then
  begin
    Fail(Connection, FailedUnspecified);
    Exit;
  end;
  QueueCommand(OpLeGenerateDhKey, @Smp^.RemotePublic[0], 64);
  StartScAuthentication(Connection);
end;

procedure HandleDhKey(Status: Byte; Key: PByte);
var
  Connection: PConnection;
  Smp: PSmpSession;
begin
  Connection := WaitingForController;
  WaitingForController := nil;
  if (Connection = nil) or not Connection^.InUse then
    Exit;
  Smp := Session(Connection);
  if Smp = nil then
    Exit;
  if Status <> 0 then
  begin
    { An invalid public key. }
    Fail(Connection, $0B);
    Exit;
  end;
  Move(Key^, Smp^.DhKey[0], 32);
  Smp^.HaveDhKey := True;
  TrySendCheck(Connection);
end;

procedure HandleConfirm(Connection: PConnection; Data: PByte; Length: LongWord);
var
  Smp: PSmpSession;
begin
  Smp := Session(Connection);
  if (Smp = nil) or (Length < 16) then
    Exit;
  Move(Data^, Smp^.RemoteConfirm[0], 16);
  if Smp^.State = SmpWaitConfirm then
  begin
    { Our nonce answers their confirm. }
    if not (Smp^.Method in [MethodPasskeyWeEnter, MethodPasskeyWeShow]) then
      FillRandom(@Smp^.LocalNonce[0], 16);
    SendBlock(Connection, SmpPairingRandom, Smp^.LocalNonce);
    Smp^.State := SmpWaitRandom;
  end
  else if Smp^.State = SmpLegacyWaitConfirm then
  begin
    SendBlock(Connection, SmpPairingRandom, Smp^.LocalNonce);
    Smp^.State := SmpLegacyWaitRandom;
  end;
end;

procedure HandleRandom(Connection: PConnection; Data: PByte; Length: LongWord);
var
  Smp: PSmpSession;
begin
  Smp := Session(Connection);
  if (Smp = nil) or (Length < 16) then
    Exit;
  Move(Data^, Smp^.RemoteNonce[0], 16);
  if Smp^.State = SmpWaitRandom then
    HandleScRandom(Connection)
  else if Smp^.State = SmpLegacyWaitRandom then
    HandleLegacyRandom(Connection);
end;

procedure HandleSecurityRequest(Connection: PConnection);
var
  Smp: PSmpSession;
begin
  Smp := Session(Connection);
  if (Smp <> nil) and (Smp^.State <> SmpIdle) then
    Exit;
  if Connection^.Encrypted then
    Exit;
  Connection^.SecurityPending := False;
  SecureConnection(Connection);
end;

procedure HandleSmpFrame(Connection: PConnection; Data: PByte; Length: LongWord);
var
  Smp: PSmpSession;
begin
  if (Length = 0) or not Connection^.IsLe then
    Exit;
  case Data[0] of
    SmpPairingResponse:
      HandleResponse(Connection, Data, Length);
    SmpPairingConfirm:
      HandleConfirm(Connection, Data + 1, Length - 1);
    SmpPairingRandom:
      HandleRandom(Connection, Data + 1, Length - 1);
    SmpPairingPublicKey:
      HandleRemotePublicKey(Connection, Data + 1, Length - 1);
    SmpDhKeyCheck:
      begin
        Smp := Session(Connection);
        if (Smp <> nil) and (Length >= 17) then
        begin
          Move(Data[1], Smp^.RemoteCheck[0], 16);
          Smp^.HaveRemoteCheck := True;
          VerifyRemoteCheck(Connection);
        end;
      end;
    SmpPairingFailed:
      begin
        Smp := Session(Connection);
        if Smp <> nil then
          Smp^.State := SmpIdle;
        if WaitingForController = Connection then
          WaitingForController := nil;
        if Length >= 2 then
        begin
          DebugBeginMessage;
          DebugWriteTag('bluetooth');
          DebugWrite('the device refused LE pairing, reason ');
          DebugWriteHex(Data[1], 2);
          DebugWriteLine('');
          DebugEndMessage;
        end;
        FinishSecurity(Connection, HciAuthenticationFailure);
      end;
    SmpEncryptionInformation, SmpCentralIdentification, SmpIdentityInformation, SmpIdentityAddressInformation:
      TakeKey(Connection, Data[0], Data + 1, Length - 1);
    SmpSigningInformation:
      ;
    SmpSecurityRequest:
      HandleSecurityRequest(Connection);
    SmpPairingRequest:
      begin
        { We do not pair as peripheral. }
        Data[0] := SmpPairingFailed;
        Data[1] := FailedPairingNotSupported;
        SendSmp(Connection, Data, 2);
      end;
  end;
end;

function AnswerLeQuestion(const Answer: TAbiBluetoothAnswer): Boolean;
var
  Address: TBluetoothAddress;
  Connection: PConnection;
  Smp: PSmpSession;
begin
  Result := False;
  Move(Answer.Address[0], Address[0], 6);
  Connection := ConnectionByAddress(Address);
  if (Connection = nil) or not Connection^.IsLe then
    Exit;
  Smp := Session(Connection);
  if Smp = nil then
    Exit;
  Result := True;
  if Answer.Accept = 0 then
  begin
    if Smp^.Method = MethodNumericComparison then
      Fail(Connection, FailedNumericComparison)
    else
      Fail(Connection, FailedPasskeyEntry);
    Exit;
  end;
  case Smp^.State of
    SmpWaitUser:
      if Smp^.Method = MethodPasskeyWeEnter then
      begin
        Smp^.Passkey := Answer.Value mod 1000000;
        SendScConfirmIfOurs(Connection);
      end
      else
      begin
        Smp^.UserConfirmed := True;
        TrySendCheck(Connection);
      end;
    SmpLegacyWaitPasskey:
      begin
        ZeroMemory(@Smp^.TemporaryKey, 16);
        if Smp^.Method = MethodPasskeyWeEnter then
        begin
          Smp^.Passkey := Answer.Value mod 1000000;
          WriteLongWordAt(@Smp^.TemporaryKey[0], Smp^.Passkey);
        end;
        SendLegacyConfirm(Connection);
      end;
  else
    Result := False;
  end;
end;

procedure StopSmpOnConnection(Connection: PConnection);
begin
  if WaitingForController = Connection then
    WaitingForController := nil;
  if Connection^.Smp <> nil then
    FreeKernelMemory(Connection^.Smp);
  Connection^.Smp := nil;
end;

procedure CheckSmpTimeouts;
var
  Index: Integer;
  Smp: PSmpSession;
begin
  for Index := 0 to MaximumConnections - 1 do
    if Connections[Index].InUse and (Connections[Index].Smp <> nil) then
    begin
      Smp := PSmpSession(Connections[Index].Smp);
      if not (Smp^.State in [SmpIdle, SmpWaitUser, SmpLegacyWaitPasskey]) and
         (UptimeMilliseconds - Smp^.Started > SmpTimeoutMilliseconds) then
        Fail(@Connections[Index], FailedUnspecified)
      else if (Smp^.State in [SmpWaitUser, SmpLegacyWaitPasskey]) and
         (UptimeMilliseconds - Smp^.Started > 2 * SmpTimeoutMilliseconds) then
        Fail(@Connections[Index], FailedPasskeyEntry);
    end;
end;

end.
