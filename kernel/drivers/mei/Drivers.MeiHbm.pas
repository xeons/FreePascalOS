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
  The host bus messages (Linux 7.3.7's hbm.c): the version handshake,
  the capabilities request (HBM 2.2), the client enumeration and each
  client's properties, connect, disconnect and flow control, the
  firmware's own requests (stop, disconnect, add client) and the
  answers to them. Messages go to and come from address 0:0. The DMA
  ring is never set up (the PCH8 configuration gives it no memory, and
  Linux then goes on without it); notifications and client DMA are not
  asked for, so their answers find nobody waiting.
}
unit Drivers.MeiHbm;

{$mode objfpc}

interface

uses
  Drivers.MeiTypes;

procedure MeiHbmIdle(Device: PMeiDevice);
procedure MeiHbmReset(Device: PMeiDevice);
function MeiHbmStartRequest(Device: PMeiDevice): LongInt;
function MeiHbmStartWait(Device: PMeiDevice): LongInt;
function MeiHbmVersionIsSupported(Device: PMeiDevice): Boolean;
function MeiHbmConnectRequest(Device: PMeiDevice; Client: PMeiHostClient): LongInt;
function MeiHbmDisconnectRequest(Device: PMeiDevice; Client: PMeiHostClient): LongInt;
function MeiHbmDisconnectAnswer(Device: PMeiDevice; Client: PMeiHostClient): LongInt;
function MeiHbmFlowControlRequest(Device: PMeiDevice; Client: PMeiHostClient): LongInt;
{ mei_hbm_dispatch: reads the message Header announced and acts on it. }
function MeiHbmDispatch(Device: PMeiDevice; Header: LongWord): LongInt;

implementation

uses
  Runtime.Memory,
  Drivers.MeiHardware,
  Drivers.MeiClients,
  Drivers.MeiRequests;

function WriteBusMessage(Device: PMeiDevice; Data: PByte; Length: LongWord): LongInt;
var
  Header: LongWord;
begin
  Header := MeiHeader(0, 0, Length, True);
  Result := MeiWriteMessage(Device, @Header, 4, Data, Length);
end;

function WriteClientCommand(Device: PMeiDevice; Client: PMeiHostClient; Command: Byte; Length: LongWord): LongInt;
var
  Data: array[0..7] of Byte;
begin
  ZeroMemory(@Data, SizeOf(Data));
  Data[0] := Command;
  Data[1] := MeiClientMeId(Client);
  Data[2] := MeiClientHostAddress(Client);
  Result := WriteBusMessage(Device, @Data[0], Length);
end;

procedure MeiHbmIdle(Device: PMeiDevice);
begin
  Device^.InitClientsTimer := 0;
  Device^.HbmState := HbmIdle;
end;

procedure MeiHbmReset(Device: PMeiDevice);
begin
  MeiRemoveAllMeClients(Device);
  MeiHbmIdle(Device);
end;

procedure ArmInitTimer(Device: PMeiDevice);
begin
  Device^.InitClientsTimer := MeiClientsInitTicks;
  Device^.ScheduleTimer(Device);
end;

function HbmLeftStarting(Device: PMeiDevice; Context: Pointer): Boolean;
begin
  Result := Device^.HbmState <> HbmStarting;
end;

function MeiHbmStartWait(Device: PMeiDevice): LongInt;
begin
  if Device^.HbmState > HbmStarting then
    Exit(0);
  if not MeiWaitUntil(Device, @HbmLeftStarting, nil, MeiHbmMilliseconds) and (Device^.HbmState <= HbmStarting) then
  begin
    Device^.HbmState := HbmIdle;
    MeiSay(Device, 'waiting for mei start failed');
    Exit(MeiErrorTimerExpired);
  end;
  Result := 0;
end;

function MeiHbmStartRequest(Device: PMeiDevice): LongInt;
var
  Request: array[0..3] of Byte;
begin
  MeiHbmReset(Device);
  Request[0] := HbmHostStartRequest;
  Request[1] := 0;
  Request[2] := HbmMinorVersion;
  Request[3] := HbmMajorVersion;
  Device^.HbmState := HbmIdle;
  Result := WriteBusMessage(Device, @Request[0], 4);
  if Result <> 0 then
  begin
    MeiSayNumber(Device, 'version message write failed: ret = ', Result);
    Exit;
  end;
  Device^.HbmState := HbmStarting;
  ArmInitTimer(Device);
end;

function CapabilitiesRequest(Device: PMeiDevice): LongInt;
var
  Request: array[0..3] of Byte;
begin
  ZeroMemory(@Request, SizeOf(Request));
  Request[0] := HbmCapabilitiesRequest;
  if Device^.FeatureVtag then
    Request[1] := Request[1] or HbmCapabilityVtag;
  if Device^.FeatureClientDma then
    Request[1] := Request[1] or HbmCapabilityClientDma;
  if Device^.FeatureGsc then
    Request[1] := Request[1] or HbmCapabilityGsc;
  Result := WriteBusMessage(Device, @Request[0], 4);
  if Result <> 0 then
  begin
    MeiSayNumber(Device, 'capabilities request write failed: ret = ', Result);
    Exit;
  end;
  Device^.HbmState := HbmCapabilitySetup;
  ArmInitTimer(Device);
end;

function EnumerateRequest(Device: PMeiDevice): LongInt;
var
  Request: array[0..3] of Byte;
begin
  ZeroMemory(@Request, SizeOf(Request));
  Request[0] := HbmEnumerateRequest;
  if Device^.FeatureDynamicClients then
    Request[1] := Request[1] or HbmEnumerateAllowAdd;
  if Device^.FeatureImmediateEnumerate then
    Request[1] := Request[1] or HbmEnumerateImmediate;
  Result := WriteBusMessage(Device, @Request[0], 4);
  if Result <> 0 then
  begin
    MeiSayNumber(Device, 'enumeration request write failed: ret = ', Result);
    Exit;
  end;
  Device^.HbmState := HbmEnumerateClients;
  ArmInitTimer(Device);
end;

{ mei_host_client_init. }
procedure ClientsReady(Device: PMeiDevice);
begin
  MeiSetState(Device, MeiStateEnabled);
  Device^.ResetCount := 0;
  Device^.ScheduleWork(Device, MeiWorkRescan);
end;

function PropertiesRequest(Device: PMeiDevice; Start: Integer): LongInt;
var
  Address: Integer;
  Request: array[0..3] of Byte;
begin
  Address := Start;
  while (Address < MeiClientsMaximum) and ((Device^.ClientMap[Address shr 3] and (1 shl (Address and 7))) = 0) do
    Inc(Address);
  if Address >= MeiClientsMaximum then
  begin
    { Every client's properties are in. }
    Device^.HbmState := HbmStarted;
    ClientsReady(Device);
    Exit(0);
  end;
  ZeroMemory(@Request, SizeOf(Request));
  Request[0] := HbmPropertiesRequest;
  Request[1] := Address;
  Result := WriteBusMessage(Device, @Request[0], 4);
  if Result <> 0 then
  begin
    MeiSayNumber(Device, 'properties request write failed: ret = ', Result);
    Exit;
  end;
  ArmInitTimer(Device);
end;

function StopRequest(Device: PMeiDevice): LongInt;
var
  Request: array[0..3] of Byte;
begin
  ZeroMemory(@Request, SizeOf(Request));
  Request[0] := HbmHostStopRequest;
  Request[1] := HbmStopReasonDriver;
  Result := WriteBusMessage(Device, @Request[0], 4);
end;

function MeiHbmConnectRequest(Device: PMeiDevice; Client: PMeiHostClient): LongInt;
begin
  Result := WriteClientCommand(Device, Client, HbmConnectRequest, 4);
end;

function MeiHbmDisconnectRequest(Device: PMeiDevice; Client: PMeiHostClient): LongInt;
begin
  Result := WriteClientCommand(Device, Client, HbmDisconnectRequest, 4);
end;

function MeiHbmDisconnectAnswer(Device: PMeiDevice; Client: PMeiHostClient): LongInt;
begin
  Result := WriteClientCommand(Device, Client, HbmDisconnectAnswer, 4);
end;

function MeiHbmFlowControlRequest(Device: PMeiDevice; Client: PMeiHostClient): LongInt;
begin
  Result := WriteClientCommand(Device, Client, HbmFlowControl, 8);
end;

function AtLeast(Device: PMeiDevice; Major, Minor: Byte): Boolean;
begin
  Result := (Device^.VersionMajor > Major) or ((Device^.VersionMajor = Major) and (Device^.VersionMinor >= Minor));
end;

procedure ConfigureFeatures(Device: PMeiDevice);
begin
  Device^.FeaturePowerGating := AtLeast(Device, HbmMajorVersionPgi, HbmMinorVersionPgi);
  Device^.FeatureDynamicClients := Device^.VersionMajor >= HbmMajorVersionDc;
  Device^.FeatureImmediateEnumerate := Device^.VersionMajor >= HbmMajorVersionIe;
  Device^.FeatureDisconnectOnTimeout := Device^.VersionMajor >= HbmMajorVersionDot;
  Device^.FeatureNotifications := Device^.VersionMajor >= HbmMajorVersionEv;
  Device^.FeatureFixedAddress := Device^.VersionMajor >= HbmMajorVersionFa;
  Device^.FeatureOsVersion := Device^.VersionMajor >= HbmMajorVersionOs;
  Device^.FeatureDmaRing := AtLeast(Device, HbmMajorVersionDr, HbmMinorVersionDr);
  Device^.FeatureVtag := AtLeast(Device, HbmMajorVersionVt, HbmMinorVersionVt);
  { Set, never cleared here (as hbm_f_gsc_supported). }
  if AtLeast(Device, HbmMajorVersionGsc, HbmMinorVersionGsc) then
    Device^.FeatureGsc := True;
  Device^.FeatureCapabilities := AtLeast(Device, HbmMajorVersionCap, HbmMinorVersionCap);
  Device^.FeatureClientDma := AtLeast(Device, HbmMajorVersionCd, HbmMinorVersionCd);
end;

function MeiHbmVersionIsSupported(Device: PMeiDevice): Boolean;
begin
  Result := (Device^.VersionMajor < HbmMajorVersion) or
    ((Device^.VersionMajor = HbmMajorVersion) and (Device^.VersionMinor <= HbmMinorVersion));
end;

{ The state check every handshake answer makes: 0 to go on, 1 to
  ignore it (shutting down), or -EPROTO. }
function CheckHandshake(Device: PMeiDevice; Expected: TMeiHbmState; Name: PChar): LongInt;
begin
  if (Device^.State = MeiStateInitClients) and (Device^.HbmState = Expected) then
    Exit(0);
  if Device^.State in [MeiStatePowerDown, MeiStatePoweringDown] then
    Exit(1);
  MeiSayNumber(Device, Name, Ord(Device^.State) * 100 + Ord(Device^.HbmState));
  Result := MeiErrorProtocol;
end;

function IgnoredOrError(Check: LongInt): LongInt;
begin
  Result := Check;
  if Result > 0 then
    Result := 0;
end;

{ The DMA ring is never allocated: on to the enumeration. }
function SkipDmaRing(Device: PMeiDevice): LongInt;
begin
  Device^.FeatureDmaRing := False;
  if EnumerateRequest(Device) <> 0 then
    Exit(MeiErrorIo);
  Result := 0;
end;

function StartAnswer(Device: PMeiDevice; Message: PByte): LongInt;
begin
  Device^.InitClientsTimer := 0;
  if Message[1] <> 0 then
  begin
    Device^.VersionMajor := HbmMajorVersion;
    Device^.VersionMinor := HbmMinorVersion;
  end
  else
  begin
    Device^.VersionMajor := Message[3];
    Device^.VersionMinor := Message[2];
  end;
  if not MeiHbmVersionIsSupported(Device) then
  begin
    MeiSay(Device, 'hbm: start: version mismatch - stopping the driver.');
    Device^.HbmState := HbmStopped;
    if StopRequest(Device) <> 0 then
    begin
      MeiSay(Device, 'hbm: start: failed to send stop request');
      Exit(MeiErrorIo);
    end;
    Exit(0);
  end;
  ConfigureFeatures(Device);
  Result := CheckHandshake(Device, HbmStarting, 'hbm: start: state mismatch, [dev, hbm] = ');
  if Result <> 0 then
    Exit(IgnoredOrError(Result));
  if Device^.FeatureCapabilities then
  begin
    if CapabilitiesRequest(Device) <> 0 then
      Exit(MeiErrorIo);
    Device^.Wake(Device);
    Exit(0);
  end;
  Result := SkipDmaRing(Device);
  if Result = 0 then
    Device^.Wake(Device);
end;

function CapabilitiesAnswer(Device: PMeiDevice; Message: PByte): LongInt;
begin
  Device^.InitClientsTimer := 0;
  Result := CheckHandshake(Device, HbmCapabilitySetup, 'hbm: capabilities response: state mismatch, [dev, hbm] = ');
  if Result <> 0 then
    Exit(IgnoredOrError(Result));
  if (Message[1] and HbmCapabilityVtag) = 0 then
    Device^.FeatureVtag := False;
  if (Message[1] and HbmCapabilityClientDma) = 0 then
    Device^.FeatureClientDma := False;
  if (Message[1] and HbmCapabilityGsc) = 0 then
    Device^.FeatureGsc := False;
  Result := SkipDmaRing(Device);
end;

function DmaSetupAnswer(Device: PMeiDevice; Message: PByte): LongInt;
begin
  Device^.InitClientsTimer := 0;
  Result := CheckHandshake(Device, HbmDmaRingSetup, 'hbm: dma setup response: state mismatch, [dev, hbm] = ');
  if Result <> 0 then
    Exit(IgnoredOrError(Result));
  if (Message[1] <> 0) and (Message[1] <> HbmStatusNotAllowed) then
    MeiSayNumber(Device, 'hbm: dma setup response: failure = ', Message[1]);
  Result := SkipDmaRing(Device);
end;

function PropertiesAnswer(Device: PMeiDevice; Message: PByte): LongInt;
begin
  Device^.InitClientsTimer := 0;
  Result := CheckHandshake(Device, HbmClientProperties, 'hbm: properties response: state mismatch, [dev, hbm] = ');
  if Result <> 0 then
    Exit(IgnoredOrError(Result));
  if Message[2] = HbmStatusClientNotFound then
    { Gone between the enumeration and now. }
  else if Message[2] <> 0 then
  begin
    MeiSayNumber(Device, 'hbm: properties response: wrong status = ', Message[2]);
    Exit(MeiErrorProtocol);
  end
  else
    MeiAddMeClient(Device, PMeiClientProperties(Message + 4)^, Message[1]);
  if PropertiesRequest(Device, Message[1] + 1) <> 0 then
    Exit(MeiErrorIo);
  Result := 0;
end;

function EnumerateAnswer(Device: PMeiDevice; Message: PByte): LongInt;
begin
  Device^.InitClientsTimer := 0;
  CopyMemory(@Device^.ClientMap[0], @Message[4], 32);
  Result := CheckHandshake(Device, HbmEnumerateClients, 'hbm: enumeration response: state mismatch, [dev, hbm] = ');
  if Result <> 0 then
    Exit(IgnoredOrError(Result));
  Device^.HbmState := HbmClientProperties;
  if PropertiesRequest(Device, 0) <> 0 then
    Exit(MeiErrorIo);
end;

{ mei_hbm_cl_res: the answer to a connect or disconnect a client waits
  for, found on ctrl_rd_list. As in Linux, without a match the answer
  goes to the client of the list's last request (whatever it is for). }
procedure ClientAnswer(Device: PMeiDevice; Message: PByte; Operation: TMeiOperation);
var
  Client: PMeiHostClient;
  Request, Next: PMeiRequest;
  Status: Byte;
begin
  Client := nil;
  Request := Device^.ControlReadList.First;
  while Request <> nil do
  begin
    Next := Request^.Next;
    Client := Request^.Client;
    if (Request^.Operation = Operation) and (MeiClientMeId(Client) = Message[1]) and
      (MeiClientHostAddress(Client) = Message[2]) then
    begin
      MeiTakeOffList(Request);
      Break;
    end;
    Request := Next;
  end;
  if Client = nil then
    Exit;
  Status := Message[3];
  if Operation = MeiOperationConnect then
  begin
    { mei_hbm_cl_connect_res. }
    if Status = HbmStatusSuccess then
      Client^.State := MeiFileConnected
    else
    begin
      Client^.State := MeiFileDisconnectReply;
      if Status = HbmStatusClientNotFound then
      begin
        if Client^.MeClient <> nil then
          MeiRemoveMeClient(Device, Client^.MeClient);
        if Device^.State = MeiStateEnabled then
          Device^.ScheduleWork(Device, MeiWorkRescan);
      end;
    end;
    case Status of
      HbmStatusSuccess: Client^.Status := 0;
      HbmStatusClientNotFound: Client^.Status := MeiErrorNotTty;
      HbmStatusAlreadyExists, HbmStatusRejected, HbmStatusNotAllowed: Client^.Status := MeiErrorBusy;
    else
      Client^.Status := MeiErrorInvalid;
    end;
  end
  else
  begin
    { mei_hbm_cl_disconnect_res. }
    if Status = HbmStatusSuccess then
      Client^.State := MeiFileDisconnectReply;
    Client^.Status := 0;
  end;
  Client^.TimerCount := 0;
  MeiWakeClient(Client);
end;

procedure FlowControlCredit(Device: PMeiDevice; Message: PByte);
var
  MeClient: PMeiMeClient;
  Client: PMeiHostClient;
begin
  if Message[2] = 0 then
  begin
    { A single receive buffer: the credit is the ME client's. }
    MeClient := MeiMeClientById(Device, Message[1]);
    if MeClient = nil then
    begin
      MeiSayNumber(Device, 'no such me client ', Message[1]);
      Exit;
    end;
    if (MeClient^.Properties.Flags and 1) <> 0 then
      Inc(MeClient^.TransmitCredits);
    Exit;
  end;
  Client := MeiFindClientByAddress(Device, Message[1], Message[2]);
  if Client <> nil then
    Inc(Client^.TransmitCredits);
end;

function AddClientRequest(Device: PMeiDevice; Message: PByte): LongInt;
var
  Answer: array[0..3] of Byte;
begin
  if (Device^.HbmState <= HbmEnumerateClients) or (Device^.HbmState >= HbmStopped) then
  begin
    MeiSayNumber(Device, 'hbm: add client: state mismatch, [dev, hbm] = ',
      Ord(Device^.State) * 100 + Ord(Device^.HbmState));
    Exit(MeiErrorProtocol);
  end;
  ZeroMemory(@Answer, SizeOf(Answer));
  Answer[0] := HbmAddClientAnswer;
  Answer[1] := Message[1];
  if MeiAddMeClient(Device, PMeiClientProperties(Message + 4)^, Message[1]) <> 0 then
    Answer[2] := 1;
  if Device^.State = MeiStateEnabled then
    Device^.ScheduleWork(Device, MeiWorkRescan);
  Result := WriteBusMessage(Device, @Answer[0], 4);
  if Result <> 0 then
  begin
    MeiSayNumber(Device, 'add client response write failed: ret = ', Result);
    MeiSayNumber(Device, 'hbm: add client: failed to send response ', Result);
    Exit(MeiErrorIo);
  end;
end;

{ mei_hbm_fw_disconnect_req: the answer is written by the interrupt
  thread (a DISCONNECT_RSP request on ctrl_wr_list). }
function FirmwareDisconnectRequest(Device: PMeiDevice; Message: PByte): LongInt;
var
  Client: PMeiHostClient;
begin
  Result := 0;
  Client := MeiFindClientByAddress(Device, Message[1], Message[2]);
  if Client = nil then
    Exit;
  MeiSay(Device, 'fw disconnect request received');
  Client^.State := MeiFileDisconnecting;
  Client^.TimerCount := 0;
  if MeiEnqueueControl(Client, 0, MeiOperationDisconnectAnswer, nil) = nil then
    Result := MeiErrorNoMemory;
end;

function MeiHbmDispatch(Device: PMeiDevice; Header: LongWord): LongInt;
var
  Length: LongWord;
  Message: PByte;
begin
  Length := MeiHeaderLength(Header);
  if Length >= MeiReadBufferBytes then
    Exit(MeiErrorBadMessage);
  Message := @Device^.ReadMessage[0];
  ZeroMemory(Message, 48);
  MeiReadSlots(Device, Message, Length);
  { Spurious, or a reset is under way. }
  if Device^.HbmState = HbmIdle then
    Exit(0);
  Result := 0;
  case Message[0] of
    HbmHostStartAnswer: Result := StartAnswer(Device, Message);
    HbmCapabilitiesAnswer: Result := CapabilitiesAnswer(Device, Message);
    HbmDmaSetupAnswer: Result := DmaSetupAnswer(Device, Message);
    HbmConnectAnswer: ClientAnswer(Device, Message, MeiOperationConnect);
    HbmDisconnectAnswer: ClientAnswer(Device, Message, MeiOperationDisconnect);
    HbmFlowControl: FlowControlCredit(Device, Message);
    HbmIsolationEntryAnswer:
      begin
        { No isolation entry is ever asked for. }
        MeiSay(Device, 'hbm: pg entry response: state mismatch');
        Result := MeiErrorProtocol;
      end;
    HbmIsolationExitRequest:
      begin
        { mei_hbm_pg_exit_res. Isolation is never entered here (no
          runtime power management), so the firmware's own exit (from
          IDLE, which Linux answers with a runtime resume) cannot come. }
        if (Device^.PowerGateState <> MeiPowerGateOn) or
          not (Device^.PowerGateEvent in [MeiPgEventWait, MeiPgEventIdle]) then
        begin
          MeiSay(Device, 'hbm: pg exit response: state mismatch');
          Result := MeiErrorProtocol;
        end
        else
        begin
          Device^.PowerGateEvent := MeiPgEventReceived;
          Device^.Wake(Device);
        end;
      end;
    HbmPropertiesAnswer: Result := PropertiesAnswer(Device, Message);
    HbmEnumerateAnswer: Result := EnumerateAnswer(Device, Message);
    HbmHostStopAnswer:
      begin
        Device^.InitClientsTimer := 0;
        if Device^.HbmState <> HbmStopped then
          MeiSayNumber(Device, 'hbm: stop response: state mismatch, [dev, hbm] = ',
            Ord(Device^.State) * 100 + Ord(Device^.HbmState))
        else
        begin
          MeiSetState(Device, MeiStatePowerDown);
          MeiSay(Device, 'hbm: stop response: resetting.');
        end;
        { The reset is forced. }
        Result := MeiErrorProtocol;
      end;
    HbmDisconnectRequest: Result := FirmwareDisconnectRequest(Device, Message);
    HbmMeStopRequest:
      begin
        Device^.HbmState := HbmStopped;
        if StopRequest(Device) <> 0 then
        begin
          MeiSay(Device, 'hbm: stop request: failed to send stop request');
          Result := MeiErrorIo;
        end;
      end;
    HbmAddClientRequest: Result := AddClientRequest(Device, Message);
    HbmNotifyAnswer, HbmNotification, HbmClientDmaMapAnswer, HbmClientDmaUnmapAnswer:
      { Nothing asks for these: nobody waits for them. };
  else
    MeiSayNumber(Device, 'hbm: wrong command ', Message[0]);
    Result := MeiErrorProtocol;
  end;
end;

end.
