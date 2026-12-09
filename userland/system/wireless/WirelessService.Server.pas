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
  The wireless service's loop: it waits at once on its notifications (a
  request to end), its port "wireless" and every connection to it, and
  each adapter's event queue (WirelessWatchEvents); events go to the
  adapter's station (WirelessService.Station), requests are carried out
  and answered (Sys.WirelessService), and at least once a second the
  stations' timers run.
}
unit WirelessService.Server;

{$mode objfpc}
{$H+}

interface

procedure RunWirelessService;

implementation

uses
  SysUtils,
  Classes,
  Abi.SystemCalls,
  Sys.Errors,
  Sys.Objects,
  Sys.Kernel,
  Sys.Notifications,
  Sys.ServiceControl,
  Sys.Wireless,
  Sys.WirelessService,
  WirelessService.Hotspot,
  WirelessService.MeshPoint,
  Wpa.Keys,
  Sys.LogRecords,
  Sys.Logging,
  Util.Accounts,
  Util.Passwords,
  WirelessService.Profiles,
  WirelessService.Station;

const
  RootUser = 0;
  WrongPasswordPauseMilliseconds = 1500;

var
  Stations: array of TStation;
  Hotspots: array of THotspot;
  MeshPoints: array of TMeshPoint;
  EventHandles: array of Int64;
  Port: Int64 = -1;
  Connections: array of Int64;
  Ending: Boolean;

procedure Say(const Text: string);
begin
  WriteLn('wireless: ', Text);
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

function StationFor(Index: LongWord): TStation;
begin
  if Index < LongWord(Length(Stations)) then
    Result := Stations[Index]
  else
    Result := nil;
end;

procedure FillReply(Station: TStation; var Reply: TWirelessServiceReply);
var
  Index: Integer;
  Count: Integer;
  Ssid: string;
begin
  if Station = nil then
    Reply.State := ServiceStateNoAdapter
  else
  begin
    Reply.State := Station.ServiceState;
    Ssid := Station.Profile.Ssid;
    Reply.SsidLength := Length(Ssid);
    if Ssid <> '' then
      Move(Ssid[1], Reply.Ssid[0], Length(Ssid));
    SetWirelessRequestText(Reply.Message, Station.Failure);
  end;
  if Length(StoredCountry) = 2 then
  begin
    Reply.Country[0] := StoredCountry[1];
    Reply.Country[1] := StoredCountry[2];
  end;
  Count := Length(Profiles);
  if Count > WirelessServiceMaximumProfiles then
    Count := WirelessServiceMaximumProfiles;
  Reply.ProfileCount := Count;
  for Index := 0 to Count - 1 do
  begin
    Reply.Profiles[Index].SsidLength := Length(Profiles[Index].Ssid);
    Move(Profiles[Index].Ssid[1], Reply.Profiles[Index].Ssid[0], Length(Profiles[Index].Ssid));
    Reply.Profiles[Index].Security := Profiles[Index].Security;
    Reply.Profiles[Index].Priority := Profiles[Index].Priority;
    Reply.Profiles[Index].Flags := Profiles[Index].Flags;
  end;
end;

function ReadPemFile(const Path: string; out Text: string): Boolean;
var
  Lines: TStringList;
begin
  Text := '';
  if Path = '' then
    Exit(True);
  Lines := TStringList.Create;
  try
    try
      Lines.LoadFromFile(Path);
      Text := Lines.Text;
      Result := Pos('-----BEGIN', Text) > 0;
    except
      Result := False;
    end;
  finally
    Lines.Free;
  end;
end;

{ The enterprise settings of a request into the profile: the files are
  read now and kept with the network. }
function TakeEapSettings(const Settings: TWirelessEapSettings; var Profile: TWirelessProfile): LongInt;
var
  Text: string;
begin
  Result := ErrorNone;
  if Settings.Method > WirelessEapTls then
    Exit(ErrorInvalidArgument);
  Profile.Security := ProfileSecurityEnterprise;
  Profile.EapMethod := Settings.Method;
  Profile.EapPhase2 := Settings.Phase2;
  Profile.Identity := string(PChar(@Settings.Identity[0]));
  Profile.AnonymousIdentity := string(PChar(@Settings.AnonymousIdentity[0]));
  Profile.ServerName := string(PChar(@Settings.ServerName[0]));
  { A file that does not read: an invalid argument (not found would read
    as the service missing). }
  if not ReadPemFile(string(PChar(@Settings.CaCertificate[0])), Text) then
    Exit(ErrorInvalidArgument);
  if Text <> '' then
    Profile.CaCertificate := Text;
  if not ReadPemFile(string(PChar(@Settings.ClientCertificate[0])), Text) then
    Exit(ErrorInvalidArgument);
  if Text <> '' then
    Profile.ClientCertificate := Text;
  if not ReadPemFile(string(PChar(@Settings.PrivateKey[0])), Text) then
    Exit(ErrorInvalidArgument);
  if Text <> '' then
    Profile.PrivateKey := Text;
end;

function DoConnect(Station: TStation; const Request: TWirelessServiceRequest): LongInt;
var
  Profile: TWirelessProfile;
  Ssid, Password: string;
  Known: Integer;
begin
  if (Request.SsidLength = 0) or (Request.SsidLength > 32) then
    Exit(ErrorInvalidArgument);
  SetString(Ssid, PChar(@Request.Ssid[0]), Request.SsidLength);
  Password := string(PChar(@Request.Password[0]));
  if (Request.Eap.Method = WirelessEapNone) and (Password <> '') and ((Length(Password) < 8) or
    (Length(Password) > 63)) then
    Exit(ErrorInvalidArgument);
  Known := FindProfile(Ssid);
  if Known >= 0 then
    Profile := Profiles[Known]
  else
  begin
    Profile := Default(TWirelessProfile);
    Profile.Ssid := Ssid;
    Profile.Password := '';
    Profile.Security := ProfileSecurityAutomatic;
    Profile.Priority := 0;
    Profile.Flags := WirelessServiceAutoConnect;
  end;
  if Password <> '' then
    Profile.Password := Password;
  if Request.Security <> ProfileSecurityAutomatic then
    Profile.Security := Request.Security;
  Profile.Flags := Request.Flags and (WirelessServiceAutoConnect or WirelessServiceHidden);
  if Request.Priority <> 0 then
    Profile.Priority := Request.Priority;
  if Request.Eap.Method <> WirelessEapNone then
  begin
    Result := TakeEapSettings(Request.Eap, Profile);
    if Result <> ErrorNone then
      Exit;
  end;
  if (Request.Flags and WirelessServiceStoreOnly) <> 0 then
  begin
    StoreProfile(Profile);
    Exit(ErrorNone);
  end;
  { Stored once it worked: a mistyped password does not replace a good
    one, nor is a network kept that was never joined. }
  Result := Station.Connect(Profile, (Request.Flags and WirelessServiceHidden) <> 0,
    (Request.Flags and WirelessServiceDoNotStore) = 0);
end;

function HotspotFor(AdapterIndex: LongWord): THotspot;
var
  Index: Integer;
begin
  for Index := 0 to High(Stations) do
    if Stations[Index].Adapter = AdapterIndex then
      Exit(Hotspots[Index]);
  Result := nil;
end;

function MeshPointFor(AdapterIndex: LongWord): TMeshPoint;
var
  Index: Integer;
begin
  for Index := 0 to High(Stations) do
    if Stations[Index].Adapter = AdapterIndex then
      Exit(MeshPoints[Index]);
  Result := nil;
end;

function AnyHotspot: Boolean;
var
  Index: Integer;
begin
  for Index := 0 to High(Hotspots) do
    if Hotspots[Index].Active then
      Exit(True);
  Result := False;
end;

function CarryOut(const Peer: TAbiChannelPeer; var Request: TWirelessServiceRequest;
  var Reply: TWirelessServiceReply): LongInt;
var
  Hotspot: THotspot;
  MeshPoint: TMeshPoint;
  Station: TStation;
  Ssid, Country: string;
  Index, Known: Integer;
begin
  Result := ErrorNone;
  Station := StationFor(Request.AdapterIndex);
  case Request.Code of
    WirelessRequestStatus, WirelessRequestListProfiles: ;
    WirelessRequestConnect:
      if Station = nil then
        Result := ErrorNotFound
      else
        Result := DoConnect(Station, Request);
    WirelessRequestDisconnect:
      if Station <> nil then
        Station.Disconnect;
    WirelessRequestHotspot:
      begin
        Hotspot := HotspotFor(Request.AdapterIndex);
        if Hotspot = nil then
          Result := ErrorNotFound
        else if (Request.Flags and WirelessServiceHotspotOn) <> 0 then
        begin
          if Request.SsidLength > 32 then
            Exit(ErrorInvalidArgument);
          SetString(Ssid, PChar(@Request.Ssid[0]), Request.SsidLength);
          if Station <> nil then
            Station.Disconnect;
          MeshPointFor(Request.AdapterIndex).Leave;
          Result := Hotspot.Start(Ssid, string(PChar(@Request.Password[0])), Request.Security = ProfileSecurityWpa3,
            LongWord(Request.Priority));
        end
        else
          Hotspot.Stop;
      end;
    WirelessRequestMesh:
      begin
        MeshPoint := MeshPointFor(Request.AdapterIndex);
        if MeshPoint = nil then
          Result := ErrorNotFound
        else if (Request.Flags and WirelessServiceMeshOn) <> 0 then
        begin
          if Request.SsidLength > 32 then
            Exit(ErrorInvalidArgument);
          SetString(Ssid, PChar(@Request.Ssid[0]), Request.SsidLength);
          if Station <> nil then
            Station.Disconnect;
          HotspotFor(Request.AdapterIndex).Stop;
          Result := MeshPoint.Join(Ssid, LongWord(Request.Priority), string(PChar(@Request.Password[0])));
        end
        else
          MeshPoint.Leave;
      end;
    WirelessRequestScan:
      if Station = nil then
        Result := ErrorNotFound
      else
        Result := ErrorCodeOf(StartWirelessScan(Station.Adapter));
    WirelessRequestSetRadio:
      if Station = nil then
        Result := ErrorNotFound
      else
        Result := ErrorCodeOf(SetWirelessRadio(Station.Adapter, (Request.Flags and WirelessServiceRadioOn) <> 0));
    WirelessRequestForget, WirelessRequestSetCountry, WirelessRequestSetProfile:
      begin
        if not IsAdministrator(Peer, @Request.Authorization[0]) then
        begin
          KernelSleep(WrongPasswordPauseMilliseconds);
          LogToChannel(ChannelSecurity, 'wireless', SeverityWarning, 2, Format('request %d of user %d refused',
            [Request.Code, Peer.UserId]), ['User', IntToStr(Peer.UserId)]);
          Exit(ErrorAccessDenied);
        end;
        if Request.SsidLength > 32 then
          Exit(ErrorInvalidArgument);
        SetString(Ssid, PChar(@Request.Ssid[0]), Request.SsidLength);
        case Request.Code of
          WirelessRequestForget:
            begin
              if not ForgetProfile(Ssid) then
                Result := ErrorNotFound;
              for Index := 0 to High(Stations) do
                if Stations[Index].Profile.Ssid = Ssid then
                  Stations[Index].Disconnect;
            end;
          WirelessRequestSetCountry:
            begin
              Country := UpperCase(Request.Country[0] + Request.Country[1]);
              Result := ErrorCodeOf(SetWirelessCountry(Country));
              if Result = ErrorNone then
              begin
                StoredCountry := Country;
                SaveProfiles;
              end;
            end;
          WirelessRequestSetProfile:
            begin
              Known := FindProfile(Ssid);
              if Known < 0 then
                Exit(ErrorNotFound);
              Profiles[Known].Priority := Request.Priority;
              Profiles[Known].Flags := Request.Flags and (WirelessServiceAutoConnect or WirelessServiceHidden);
              SaveProfiles;
            end;
        end;
      end;
  else
    Result := ErrorInvalidArgument;
  end;
  FillReply(Station, Reply);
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
  Request: TWirelessServiceRequest;
  Reply: TWirelessServiceReply;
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
  Request.Password[High(Request.Password)] := #0;
  Request.Authorization[High(Request.Authorization)] := #0;
  FillChar(Reply, SizeOf(Reply), 0);
  Reply.Error := CarryOut(Peer, Request, Reply);
  FillChar(Request, SizeOf(Request), 0);
  SendMessage(Connections[Index], @Reply, SizeOf(Reply), []);
  Result := True;
end;

procedure DrainEvents;
var
  Event: TAbiWirelessEvent;
  Index: Integer;
begin
  for Index := 0 to High(Stations) do
    while ReadWirelessEvent(Stations[Index].Adapter, Event, 0) > 0 do
      if Hotspots[Index].Active then
        Hotspots[Index].HandleEvent(Event)
      else if MeshPoints[Index].Active then
        MeshPoints[Index].HandleEvent(Event)
      else
        Stations[Index].HandleEvent(Event);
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

procedure RunWirelessService;
var
  Adapters: TWirelessAdapterArray;
  Index: Integer;
  Handles: array of Int64;
  Ready: Int64;
  FirstConnection, FirstEvent: Integer;
begin
  TakeNotifications(NotifyEndRequests);
  LoadProfiles;
  if StoredCountry <> '' then
    SetWirelessCountry(StoredCountry);
  Adapters := ListWirelessAdapters;
  SetLength(Stations, Length(Adapters));
  SetLength(Hotspots, Length(Adapters));
  SetLength(MeshPoints, Length(Adapters));
  SetLength(EventHandles, Length(Adapters));
  for Index := 0 to High(Adapters) do
  begin
    Stations[Index] := TStation.Create(Adapters[Index].Index, Adapters[Index]);
    Hotspots[Index] := THotspot.Create(Adapters[Index].Index, TMacAddress(Adapters[Index].Address),
      StrPas(@Adapters[Index].InterfaceName[0]));
    MeshPoints[Index] := TMeshPoint.Create(Adapters[Index].Index, Adapters[Index].Address,
      StrPas(@Adapters[Index].InterfaceName[0]));
    EventHandles[Index] := WatchWirelessEvents(Adapters[Index].Index);
    Say(Format('%s: %s, %d stored networks', [StrPas(@Adapters[Index].InterfaceName[0]),
      StrPas(@Adapters[Index].Description[0]), Length(Profiles)]));
  end;
  if Length(Adapters) = 0 then
    Say('no wireless adapters; serving requests only');
  Port := CreatePort(WirelessServicePortName);
  if Port < 0 then
  begin
    Say('the port "wireless" could not be made');
    Halt(1);
  end;
  NotifyServiceReady;
  repeat
    SetLength(Handles, 2 + Length(Connections) + Length(EventHandles));
    Handles[0] := NotificationsHandle;
    Handles[1] := Port;
    FirstConnection := 2;
    for Index := 0 to High(Connections) do
      Handles[FirstConnection + Index] := Connections[Index];
    FirstEvent := FirstConnection + Length(Connections);
    for Index := 0 to High(EventHandles) do
      Handles[FirstEvent + Index] := EventHandles[Index];
    { A hotspot's DHCP server is looked at often. }
    if AnyHotspot then
      Ready := WaitForHandles(Handles, 200)
    else
      Ready := WaitForHandles(Handles, 1000);
    if Ready = 0 then
      HandleNotifications
    else if Ready = 1 then
      AcceptConnections
    else if (Ready >= FirstConnection) and (Ready < FirstEvent) then
    begin
      if not ServeConnection(Ready - FirstConnection) then
        DropConnection(Ready - FirstConnection);
    end;
    DrainEvents;
    for Index := 0 to High(Stations) do
      if Hotspots[Index].Active then
        Hotspots[Index].Tick
      else if not MeshPoints[Index].Active then
        Stations[Index].Tick;
  until Ending;
  for Index := 0 to High(Hotspots) do
  begin
    Hotspots[Index].Stop;
    MeshPoints[Index].Leave;
  end;
  for Index := 0 to High(Stations) do
    if Stations[Index].Phase in [StationConnected, StationHandshake] then
      Stations[Index].Disconnect;
  AnswerEndRequest;
end;

end.
