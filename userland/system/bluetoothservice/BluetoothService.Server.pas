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
  The Bluetooth service's loop: it holds /dev/bluetooth (root's, one
  open at a time), gives the kernel the stored bonds when a controller
  comes up, keeps the bonds the kernel makes, follows the pairing
  questions, routes sound to Bluetooth headphones, and answers its
  port "bluetooth" (Sys.BluetoothService).
}
unit BluetoothService.Server;

{$mode objfpc}
{$H+}

interface

procedure RunBluetoothService;

implementation

uses
  SysUtils,
  Abi.SystemCalls,
  PendingBluetoothAbi,
  Sys.Errors,
  Sys.Objects,
  Sys.Kernel,
  Sys.Files,
  Sys.Notifications,
  Sys.ServiceControl,
  Sys.LogRecords,
  Sys.Logging,
  Sys.BluetoothService,
  Util.Accounts,
  Util.Passwords,
  BluetoothService.Bonds,
  BluetoothService.AudioRoute,
  BluetoothService.Profiles;

const
  RootUser = 0;
  WrongPasswordPauseMilliseconds = 1500;
  DevicePath = '/dev/bluetooth';
  { Seconds of inquiry and LE scanning a scan request starts. }
  ScanSeconds = 12;

var
  Device: Int64 = -1;
  Port: Int64 = -1;
  Connections: array of Int64;
  Ending: Boolean;
  State: TAbiBluetoothState;
  Devices: TAbiBluetoothDeviceList;
  Question: TBluetoothQuestion;
  PairingSerial, PairingStatus: LongWord;
  PairingAddress: TAbiBluetoothAddress;
  { Who asked to pair with which device: its questions are theirs. }
  PairRequester: QWord;
  PairTarget: TAbiBluetoothAddress;
  { The controller's setup the last time it was looked at. }
  LastSetup: LongWord = $FFFFFFFF;
  LastPresent: LongWord = 0;

procedure Say(const Text: string);
begin
  WriteLn('bluetoothservice: ', Text);
  Flush(Output);
end;

function IsAdministrator(const Peer: TAbiChannelPeer; Password: PChar): Boolean;
var
  Name: string;
  Administrators, GroupId: LongWord;
  InGroup: Boolean;
begin
  if Peer.UserId = RootUser then
    Exit(True);
  if CheckPassword('root', Password) = PasswordAccepted then
    Exit(True);
  InGroup := False;
  if FindGroupId('wheel', Administrators) then
    for GroupId in GroupsOfUser(Peer.UserId) do
      if GroupId = Administrators then
        InGroup := True;
  Result := InGroup and FindUserName(Peer.UserId, Name) and (CheckPassword(Name, Password) = PasswordAccepted);
end;

function DeviceControl(Code: LongWord; Data: Pointer; Size: QWord; Direction: LongWord): LongInt;
begin
  if Device < 0 then
    Exit(ErrorNotFound);
  Result := ErrorCodeOf(KernelControlHandleWithData(Device, Code, Data, Size, Direction));
end;

function DeviceHandleOf: Int64;
begin
  Result := Device;
end;

function DeviceNumber(Code: LongWord; Value: QWord): LongInt;
begin
  if Device < 0 then
    Exit(ErrorNotFound);
  Result := ErrorCodeOf(KernelControlHandle(Device, Code, Value));
end;

function AddressRequest(Code: LongWord; const Request: TBluetoothServiceRequest): LongInt;
var
  Target: TAbiBluetoothAddressRequest;
begin
  FillChar(Target, SizeOf(Target), 0);
  Target.Address := Request.Address;
  Target.AddressType := Request.AddressType;
  Result := DeviceControl(Code, @Target, SizeOf(Target), ControlDataIn);
end;

procedure GiveBonds;
var
  Key: TAbiBluetoothKey;
  Given: Integer;
begin
  Given := 0;
  for Key in Bonds do
    if DeviceControl(ControlBluetoothLoadKey, @Key, SizeOf(Key), ControlDataIn) = ErrorNone then
      Inc(Given);
  if Length(Bonds) > 0 then
    Say(Format('%d of %d paired devices given to the controller', [Given, Length(Bonds)]));
end;

procedure RefreshState;
begin
  FillChar(State, SizeOf(State), 0);
  if (Device < 0) or (DeviceControl(ControlBluetoothGetState, @State, SizeOf(State), ControlDataOut) <> ErrorNone) then
    FillChar(State, SizeOf(State), 0);
  FillChar(Devices, SizeOf(Devices), 0);
  if Device >= 0 then
    if DeviceControl(ControlBluetoothListDevices, @Devices, SizeOf(Devices), ControlDataOut) <> ErrorNone then
      Devices.Count := 0;
  if Devices.Count > BluetoothMaximumDevices then
    Devices.Count := BluetoothMaximumDevices;
end;

{ A controller that came up (or back): the bonds again, and the power
  as it was left. }
procedure FollowController;
begin
  if (State.Present <> 0) and ((LastPresent = 0) or (LastSetup <> State.Setup)) then
  begin
    if (LastPresent = 0) or (LastSetup = BluetoothSetupNone) or (LastSetup = $FFFFFFFF) then
    begin
      Say('adapter: ' + StrPas(@State.Adapter[0]));
      GiveBonds;
    end;
    if State.Setup = BluetoothSetupReady then
    begin
      Say(Format('ready: %s, firmware %s', [BluetoothAddressText(State.Address), StrPas(@State.Firmware[0])]));
      ProfilesAdapterReady;
      if not PowerWanted and (State.Powered <> 0) then
        DeviceNumber(ControlBluetoothSetPower, 0);
    end
    else if State.Setup = BluetoothSetupFailed then
      Say('the adapter did not start: ' + StrPas(@State.Message[0]));
  end;
  LastPresent := State.Present;
  LastSetup := State.Setup;
end;

procedure OpenDevice;
begin
  if Device >= 0 then
    Exit;
  Device := KernelOpen(DevicePath, OpenRead or OpenWrite);
  if Device < 0 then
    Exit;
  LastPresent := 0;
  LastSetup := $FFFFFFFF;
  RefreshState;
  FollowController;
end;

function AnyAudioActive: Boolean;
var
  Index: Integer;
begin
  for Index := 0 to Integer(Devices.Count) - 1 do
    if (Devices.Devices[Index].Flags and BluetoothDeviceAudioActive) <> 0 then
      Exit(True);
  Result := False;
end;

procedure HandleEvent(const Event: TAbiBluetoothEvent);
begin
  case Event.Kind of
    BluetoothEventConfirm, BluetoothEventPasskeyDisplay, BluetoothEventPasskeyRequest, BluetoothEventPinRequest:
      begin
        FillChar(Question, SizeOf(Question), 0);
        Question.Kind := Event.Kind;
        Question.Flags := Event.Flags;
        Question.Address := Event.Address;
        Question.AddressType := Event.AddressType;
        Question.Value := Event.Value;
        if SameAddress(Event.Address, PairTarget) then
          Question.AskedBy := PairRequester;
        Move(Event.Text[0], Question.Name[0], SizeOf(Question.Name));
        Question.Name[High(Question.Name)] := #0;
      end;
    BluetoothEventPairingDone:
      begin
        if SameAddress(Question.Address, Event.Address) then
          FillChar(Question, SizeOf(Question), 0);
        if SameAddress(Event.Address, PairTarget) then
          PairRequester := 0;
        Inc(PairingSerial);
        PairingStatus := Event.Status;
        PairingAddress := Event.Address;
        if Event.Status = 0 then
          Say('paired with ' + BluetoothAddressText(Event.Address))
        else
          Say(Format('pairing with %s failed: %s', [BluetoothAddressText(Event.Address),
            BluetoothStatusText(Event.Status)]));
      end;
    BluetoothEventKeyCreated:
      StoreBond(Event.Key);
    BluetoothEventConnected, BluetoothEventHidDescriptorWanted, BluetoothEventVoiceWanted,
    BluetoothEventVoiceState, BluetoothEventMediaWanted:
      ProfilesEvent(Event);
    BluetoothEventDisconnected:
      begin
        if SameAddress(Question.Address, Event.Address) then
          FillChar(Question, SizeOf(Question), 0);
        ProfilesEvent(Event);
      end;
  end;
end;

procedure DrainEvents;
var
  Events: array[0..15] of TAbiBluetoothEvent;
  Count: Int64;
  Index: Integer;
begin
  if Device < 0 then
    Exit;
  repeat
    Count := ReadFile(Device, @Events[0], SizeOf(Events));
    if Count <= 0 then
    begin
      if (Count < 0) and (ErrorCodeOf(Count) <> ErrorWouldBlock) then
      begin
        CloseHandle(Device);
        Device := -1;
      end;
      Break;
    end;
    for Index := 0 to Integer(Count div SizeOf(TAbiBluetoothEvent)) - 1 do
      HandleEvent(Events[Index]);
  until False;
end;

procedure FillReply(var Reply: TBluetoothServiceReply);
var
  Index: Integer;
begin
  Reply.State := State;
  Reply.Question := Question;
  Reply.PairingSerial := PairingSerial;
  Reply.PairingStatus := PairingStatus;
  Reply.PairingAddress := PairingAddress;
  Reply.DeviceCount := Devices.Count;
  for Index := 0 to Integer(Devices.Count) - 1 do
    Reply.Devices[Index] := Devices.Devices[Index];
end;

function Answer(const Request: TBluetoothServiceRequest): LongInt;
var
  Given: TAbiBluetoothAnswer;
begin
  FillChar(Given, SizeOf(Given), 0);
  Given.Address := Request.Address;
  Given.AddressType := Request.AddressType;
  Given.Accept := Request.Accept;
  Given.Value := Request.Value;
  Move(Request.Text[0], Given.Text[0], SizeOf(Given.Text));
  Given.Text[High(Given.Text)] := #0;
  Result := DeviceControl(ControlBluetoothAnswer, @Given, SizeOf(Given), ControlDataIn);
  if SameAddress(Question.Address, Request.Address) and (Question.Kind <> BluetoothEventPasskeyDisplay) then
    FillChar(Question, SizeOf(Question), 0);
  if (Result = ErrorNone) and (Request.Accept = 0) then
    FillChar(Question, SizeOf(Question), 0);
end;

function CarryOut(const Peer: TAbiChannelPeer; const Request: TBluetoothServiceRequest): LongInt;
begin
  Result := ErrorNone;
  if (Device < 0) and (Request.Code <> BluetoothRequestStatus) then
    Exit(ErrorNotFound);
  case Request.Code of
    BluetoothRequestStatus: ;
    BluetoothRequestPower:
      begin
        Result := DeviceNumber(ControlBluetoothSetPower, Ord(Request.Value <> 0));
        if Result = ErrorNone then
        begin
          PowerWanted := Request.Value <> 0;
          SaveBonds;
        end;
      end;
    BluetoothRequestScan:
      if Request.Value <> 0 then
        Result := DeviceNumber(ControlBluetoothScan, ScanSeconds)
      else
        Result := DeviceNumber(ControlBluetoothScan, 0);
    BluetoothRequestDiscoverable:
      Result := DeviceNumber(ControlBluetoothSetDiscoverable, Ord(Request.Value <> 0));
    BluetoothRequestPair:
      begin
        Result := AddressRequest(ControlBluetoothPair, Request);
        if Result = ErrorNone then
        begin
          PairRequester := Peer.ProcessId;
          PairTarget := Request.Address;
        end;
      end;
    BluetoothRequestConnect:
      Result := AddressRequest(ControlBluetoothConnect, Request);
    BluetoothRequestDisconnect:
      Result := AddressRequest(ControlBluetoothDisconnect, Request);
    BluetoothRequestAnswer:
      Result := Answer(Request);
    BluetoothRequestRemove:
      begin
        if not IsAdministrator(Peer, @Request.Authorization[0]) then
        begin
          KernelSleep(WrongPasswordPauseMilliseconds);
          LogToChannel(ChannelSecurity, 'bluetooth', SeverityWarning, 2, Format('removing a device: user %d refused',
            [Peer.UserId]), ['User', IntToStr(Peer.UserId)]);
          Exit(ErrorAccessDenied);
        end;
        Result := AddressRequest(ControlBluetoothRemove, Request);
        if ForgetBond(Request.Address) and (Result = ErrorNotFound) then
          Result := ErrorNone;
        if Result = ErrorNone then
          Say('removed ' + BluetoothAddressText(Request.Address));
      end;
  else
    Result := ErrorInvalidArgument;
  end;
end;

procedure AcceptConnections;
var
  Channel: Int64;
begin
  repeat
    Channel := AcceptConnection(Port);
    if Channel < 0 then
      Exit;
    if Length(Connections) >= 32 then
      CloseHandle(Channel)
    else
    begin
      SetLength(Connections, Length(Connections) + 1);
      Connections[High(Connections)] := Channel;
    end;
  until False;
end;

procedure DropConnection(Index: Integer);
var
  Position: Integer;
begin
  CloseHandle(Connections[Index]);
  for Position := Index to High(Connections) - 1 do
    Connections[Position] := Connections[Position + 1];
  SetLength(Connections, Length(Connections) - 1);
end;

function ServeConnection(Index: Integer): Boolean;
var
  Request: TBluetoothServiceRequest;
  Reply: TBluetoothServiceReply;
  Peer: TAbiChannelPeer;
  Length: QWord;
  NoHandles: array[0..0] of Int64;
  HandleCount: QWord;
  Error: LongInt;
begin
  Error := ReceiveMessage(Connections[Index], @Request, SizeOf(Request), Length, NoHandles, HandleCount);
  if Error = ErrorWouldBlock then
    Exit(True);
  if (Error <> ErrorNone) or (Length < SizeOf(Request)) or (GetChannelPeer(Connections[Index], Peer) <> ErrorNone) then
    Exit(False);
  Request.Text[High(Request.Text)] := #0;
  Request.Authorization[High(Request.Authorization)] := #0;
  FillChar(Reply, SizeOf(Reply), 0);
  Reply.Error := CarryOut(Peer, Request);
  FillChar(Request, SizeOf(Request), 0);
  { What the request changed shows at once. }
  DrainEvents;
  RefreshState;
  FillReply(Reply);
  SendMessage(Connections[Index], @Reply, SizeOf(Reply), []);
  Result := True;
end;

procedure HandleNotifications;
var
  Notification: TAbiNotification;
begin
  while ReceiveNotification(Notification) do
    if Notification.Kind = NotificationEndRequested then
    begin
      Say('asked to end (' + string(EndReasonName(Notification.Reason)) + ')');
      Ending := True;
    end;
end;

procedure RunBluetoothService;
var
  Handles: array of Int64;
  Ready: Int64;
  Index, FirstConnection, DeviceSlot: Integer;
  LastLook: QWord;
  Channels: THandleList;
begin
  TakeNotifications(NotifyEndRequests);
  LoadBonds;
  OpenDevice;
  if Device < 0 then
    Say('no Bluetooth adapter yet; serving requests and looking again every few seconds')
  else
    Say(Format('%d paired devices', [Length(Bonds)]));
  Port := CreatePort(BluetoothServicePortName);
  if Port < 0 then
  begin
    Say('the port "bluetooth" could not be made');
    Halt(1);
  end;
  StartProfiles(@DeviceControl, @DeviceHandleOf, @Say);
  NotifyServiceReady;
  LastLook := 0;
  repeat
    Channels := ProfileHandles;
    SetLength(Handles, 2 + Length(Connections) + Ord(Device >= 0) + Length(Channels));
    Handles[0] := NotificationsHandle;
    Handles[1] := Port;
    FirstConnection := 2;
    for Index := 0 to High(Connections) do
      Handles[FirstConnection + Index] := Connections[Index];
    DeviceSlot := -1;
    if Device >= 0 then
    begin
      DeviceSlot := FirstConnection + Length(Connections);
      Handles[DeviceSlot] := Device;
    end;
    for Index := 0 to High(Channels) do
      Handles[2 + Length(Connections) + Ord(Device >= 0) + Index] := Channels[Index];
    Ready := WaitForHandles(Handles, 1000);
    if Ready = 0 then
      HandleNotifications
    else if Ready = 1 then
      AcceptConnections
    else if (Ready >= FirstConnection) and (Ready < FirstConnection + Length(Connections)) then
    begin
      if not ServeConnection(Ready - FirstConnection) then
        DropConnection(Ready - FirstConnection);
    end;
    DrainEvents;
    if Device < 0 then
    begin
      { A USB adapter may come later (or come back). }
      if GetTickCount64 - LastLook >= 5000 then
      begin
        LastLook := GetTickCount64;
        OpenDevice;
      end;
      if Device < 0 then
        FillChar(State, SizeOf(State), 0);
    end
    else
    begin
      RefreshState;
      FollowController;
      RouteAudio(AnyAudioActive);
    end;
    ServiceProfiles;
  until Ending;
  StopProfiles;
  RouteAudio(False);
  if Device >= 0 then
    CloseHandle(Device);
  AnswerEndRequest;
end;

end.
