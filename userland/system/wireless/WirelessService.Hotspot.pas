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
  A hotspot: the adapter as an access point (Wireless.AccessPoint in the
  kernel) with WPA2-Personal or WPA3-Personal (SAE) run here with
  libwireless's access point side - SAE for each station, the 4-way
  handshake, the group keys - and a small DHCP server (RFC 2131) handing
  out 192.168.137.100-199 on the interface, whose address
  (192.168.137.1/24) the network service sets from the system settings
  written while the hotspot runs.

  Another connection is shared to the stations through
  WirelessService.Sharing (ShareUplink: forwarding, NAT and the network
  service's DNS forwarder on the hotspot's address, which the DHCP
  server names as router and DNS server).
}
unit WirelessService.Hotspot;

{$mode objfpc}
{$H+}
{$pointermath on}

interface

uses
  SysUtils,
  Abi.SystemCalls,
  Wpa.Keys,
  Wpa.Handshake,
  Wpa.Sae;

type
  THotspotStation = record
    Address: TMacAddress;
    Handshake: TAccessPointHandshake;
    Sae: TSaeSession;
    SaeDone: Boolean;
    Pmk: TPmk;
    Running: Boolean;
  end;

  THotspot = class
  private
    FAdapter: LongWord;
    FAddress: TMacAddress;
    FInterfaceName: string;
    FActive: Boolean;
    FSsid: string;
    FPassword: string;
    FWpa3: Boolean;
    FRsn: array[0..63] of Byte;
    FRsnLength: Integer;
    FGtk: array[0..15] of Byte;
    FIgtk: array[0..15] of Byte;
    FPskPmk: TPmk;
    FStations: array of THotspotStation;
    FDhcpSocket: Int64;
    FLeases: array of TMacAddress;
    FSavedMethod: string;
    function FindStation(const Address: TMacAddress; MakeNew: Boolean): Integer;
    procedure HandleAssociated(const Event: TAbiWirelessEvent);
    procedure HandleEapol(const Event: TAbiWirelessEvent);
    procedure HandleSae(const Event: TAbiWirelessEvent);
    procedure SendEapol(const Station: TMacAddress; Frame: PByte; Length: Integer);
    procedure InstallKey(Kind, Index, Cipher: LongWord; Key: PByte; Length: Integer; const Address: TMacAddress);
    procedure ConfigureInterface(Start: Boolean);
    procedure ServeDhcp;
  public
    constructor Create(AdapterIndex: LongWord; const Address: TMacAddress; const InterfaceName: string);
    destructor Destroy; override;
    function Start(const Ssid, Password: string; Wpa3: Boolean; Frequency: LongWord): LongInt;
    procedure Stop;
    procedure HandleEvent(const Event: TAbiWirelessEvent);
    procedure Tick;
    property Active: Boolean read FActive;
    property Ssid: string read FSsid;
  end;

implementation

uses
  Sys.Wireless,
  Sys.Sockets,
  Sys.InternetAddresses,
  Sys.Errors,
  Sys.NetworkInterfaces,
  Crypto.Random,
  WirelessService.InterfaceAddress,
  Wpa.RsnElements,
  WirelessService.Sharing;

const
  DhcpServerPort = 67;
  DhcpClientPort = 68;
  HotspotAddress: array[0..3] of Byte = (192, 168, 137, 1);
  FirstLease = 100;
  LeaseSeconds = 3600;

procedure Say(const Text: string);
begin
  WriteLn('wireless: ', Text);
  Flush(Output);
end;

constructor THotspot.Create(AdapterIndex: LongWord; const Address: TMacAddress; const InterfaceName: string);
begin
  inherited Create;
  FAdapter := AdapterIndex;
  FAddress := Address;
  FInterfaceName := InterfaceName;
  FDhcpSocket := -1;
end;

destructor THotspot.Destroy;
begin
  Stop;
  inherited Destroy;
end;

procedure THotspot.InstallKey(Kind, Index, Cipher: LongWord; Key: PByte; Length: Integer; const Address: TMacAddress);
var
  Record_: TAbiWirelessKey;
begin
  FillChar(Record_, SizeOf(Record_), 0);
  Record_.Kind := Kind;
  Record_.KeyIndex := Index;
  Record_.Cipher := Cipher;
  Record_.KeyLength := Length;
  Move(Key^, Record_.Key[0], Length);
  Move(Address[0], Record_.Address[0], 6);
  WirelessRequest(WirelessSetKey, FAdapter, @Record_, SizeOf(Record_), 0);
  FillChar(Record_, SizeOf(Record_), 0);
end;

function THotspot.Start(const Ssid, Password: string; Wpa3: Boolean; Frequency: LongWord): LongInt;
var
  Settings: TAbiWirelessAccessPoint;
  Capabilities: Word;
  NoAddress: TMacAddress;
begin
  if (Ssid = '') or (Length(Ssid) > 32) or (Length(Password) < 8) or (Length(Password) > 63) then
    Exit(ErrorInvalidArgument);
  FSsid := Ssid;
  FPassword := Password;
  FWpa3 := Wpa3;
  SetLength(FStations, 0);
  SetLength(FLeases, 0);
  RandomBytes(@FGtk[0], 16);
  RandomBytes(@FIgtk[0], 16);
  PmkFromPassphrase(Password, PByte(PChar(Ssid)), Length(Ssid), FPskPmk);
  FillChar(Settings, SizeOf(Settings), 0);
  Settings.Size := SizeOf(Settings);
  Settings.SsidLength := Length(Ssid);
  Move(Ssid[1], Settings.Ssid[0], Length(Ssid));
  if Frequency = 0 then
    Frequency := 2437;
  Settings.Frequency := Frequency;
  Settings.BeaconInterval := 100;
  if Wpa3 then
  begin
    Capabilities := RsnCapabilityMfpCapable or RsnCapabilityMfpRequired;
    FRsnLength := BuildAccessPointRsnElement(CipherCcmp128, CipherCcmp128, [AkmSae], Capabilities, @FRsn[0]);
    Settings.KeyManagement := AkmSae;
    Settings.Flags := WirelessAccessPointSae or WirelessAccessPointManagementProtection;
  end
  else
  begin
    FRsnLength := BuildAccessPointRsnElement(CipherCcmp128, CipherCcmp128, [AkmPsk], 0, @FRsn[0]);
    Settings.KeyManagement := AkmPsk;
  end;
  Move(FRsn[0], Settings.Elements[0], FRsnLength);
  Settings.ElementsLength := FRsnLength;
  Result := ErrorCodeOf(WirelessRequest(WirelessStartAccessPoint, FAdapter, @Settings, SizeOf(Settings), 0));
  if Result <> ErrorNone then
    Exit;
  FillChar(NoAddress, SizeOf(NoAddress), 0);
  InstallKey(WirelessKeyGroup, 1, CipherCcmp128, @FGtk[0], 16, NoAddress);
  if Wpa3 then
    InstallKey(WirelessKeyManagementGroup, 4, CipherBipCmac128, @FIgtk[0], 16, NoAddress);
  FActive := True;
  ConfigureInterface(True);
  { The call point for sharing another connection to the stations. }
  ShareUplink('', FInterfaceName);
  Say(Format('hotspot "%s" started on %s (%s, %d MHz)', [Ssid, FInterfaceName,
    BoolToStr(Wpa3, 'WPA3-Personal', 'WPA2-Personal'), Frequency]));
end;

procedure THotspot.Stop;
begin
  if not FActive then
    Exit;
  WirelessRequest(WirelessStopAccessPoint, FAdapter, nil, 0, 0);
  FActive := False;
  if FDhcpSocket >= 0 then
    CloseSocket(FDhcpSocket);
  FDhcpSocket := -1;
  StopSharing(FInterfaceName);
  ConfigureInterface(False);
  Say(Format('hotspot "%s" stopped', [FSsid]));
end;

{ The interface's address while the hotspot runs: 192.168.137.1/24. }
procedure THotspot.ConfigureInterface(Start: Boolean);
begin
  if Start then
    SetStaticAddress(FInterfaceName, '192.168.137.1/24', FSavedMethod)
  else
    RestoreAddress(FInterfaceName, FSavedMethod);
end;

function THotspot.FindStation(const Address: TMacAddress; MakeNew: Boolean): Integer;
var
  Index: Integer;
begin
  for Index := 0 to High(FStations) do
    if CompareByte(FStations[Index].Address[0], Address[0], 6) = 0 then
      Exit(Index);
  Result := -1;
  if MakeNew then
  begin
    SetLength(FStations, Length(FStations) + 1);
    Result := High(FStations);
    FillChar(FStations[Result], SizeOf(THotspotStation), 0);
    FStations[Result].Address := Address;
  end;
end;

procedure THotspot.SendEapol(const Station: TMacAddress; Frame: PByte; Length: Integer);
var
  Buffer: array[0..1499] of Byte;
begin
  Move(Station[0], Buffer[0], 6);
  Move(Frame^, Buffer[6], Length);
  WirelessRequest(WirelessSendStationEapol, FAdapter, @Buffer[0], Length + 6, 0);
end;

procedure THotspot.HandleSae(const Event: TAbiWirelessEvent);
var
  Index: Integer;
  Station: TMacAddress;
  Sequence, Status, Group: Word;
  Body: PByte;
  BodyLength: Integer;
  Frame: TAbiWirelessAuthentication;
  Pt: TSaePt;
begin
  Move(Event.Bssid[0], Station[0], 6);
  Index := FindStation(Station, True);
  if Event.DataLength < 6 then
    Exit;
  Sequence := Event.Data[2] or (Event.Data[3] shl 8);
  Status := Event.Data[4] or (Event.Data[5] shl 8);
  Body := @Event.Data[6];
  BodyLength := Event.DataLength - 6;
  FillChar(Frame, SizeOf(Frame), 0);
  Move(Station[0], Frame.Bssid[0], 6);
  Frame.Algorithm := WirelessAuthenticationSae;
  Frame.Sequence := Sequence;
  if Sequence = 1 then
  begin
    FStations[Index].SaeDone := False;
    Group := 0;
    if BodyLength >= 2 then
      Group := Body[0] or (Body[1] shl 8);
    if not SaeGroupSupported(Group) then
    begin
      Frame.Status := SaeStatusUnsupportedGroup;
      WirelessRequest(WirelessSendAuthentication, FAdapter, @Frame, SizeOf(Frame), 0);
      Exit;
    end;
    BeginSae(FStations[Index].Sae, Group);
    if Status = SaeStatusHashToElement then
    begin
      DeriveSaePt(Group, PByte(PChar(FSsid)), Length(FSsid), FPassword, '', Pt);
      DeriveSaePweFromPt(FStations[Index].Sae, Pt, FAddress, Station);
    end
    else
      DeriveSaePweHuntAndPeck(FStations[Index].Sae, FAddress, Station, FPassword);
    MakeSaeCommit(FStations[Index].Sae);
    if (ParseSaeCommit(FStations[Index].Sae, Body, BodyLength) <> 0) or not ProcessSaeCommit(FStations[Index].Sae) then
    begin
      Frame.Status := 1;
      WirelessRequest(WirelessSendAuthentication, FAdapter, @Frame, SizeOf(Frame), 0);
      Exit;
    end;
    Frame.Status := Status;
    Frame.BodyLength := WriteSaeCommit(FStations[Index].Sae, @Frame.Body[0]);
    WirelessRequest(WirelessSendAuthentication, FAdapter, @Frame, SizeOf(Frame), 0);
  end
  else if Sequence = 2 then
  begin
    if not CheckSaeConfirm(FStations[Index].Sae, Body, BodyLength) then
    begin
      Frame.Status := 15;
      WirelessRequest(WirelessSendAuthentication, FAdapter, @Frame, SizeOf(Frame), 0);
      Say('hotspot: a station''s SAE confirm did not match (wrong password)');
      Exit;
    end;
    Frame.BodyLength := WriteSaeConfirm(FStations[Index].Sae, @Frame.Body[0]);
    WirelessRequest(WirelessSendAuthentication, FAdapter, @Frame, SizeOf(Frame), 0);
    Move(FStations[Index].Sae.Pmk[0], FStations[Index].Pmk[0], 32);
    FStations[Index].SaeDone := True;
  end;
end;

procedure THotspot.HandleAssociated(const Event: TAbiWirelessEvent);
var
  Index: Integer;
  Station: TMacAddress;
  Configuration: THandshakeConfiguration;
  Actions: THandshakeActions;
  Rsn, Extension: PByte;
begin
  Move(Event.Bssid[0], Station[0], 6);
  Index := FindStation(Station, True);
  Rsn := FindElement(@Event.Data[0], Event.DataLength, 48);
  if Rsn = nil then
  begin
    WirelessRequest(WirelessDisconnectStation, FAdapter, @Station[0], 6, 13);
    Exit;
  end;
  if FWpa3 and not FStations[Index].SaeDone then
  begin
    WirelessRequest(WirelessDisconnectStation, FAdapter, @Station[0], 6, 2);
    Exit;
  end;
  FillChar(Configuration, SizeOf(Configuration), 0);
  if FWpa3 then
  begin
    Configuration.Akm := AkmSae;
    Move(FStations[Index].Pmk[0], Configuration.Pmk[0], 32);
  end
  else
  begin
    Configuration.Akm := AkmPsk;
    Move(FPskPmk[0], Configuration.Pmk[0], 32);
  end;
  Configuration.PairwiseCipher := CipherCcmp128;
  Configuration.GroupCipher := CipherCcmp128;
  Configuration.PmkLength := 32;
  Configuration.AuthenticatorAddress := FAddress;
  Configuration.SupplicantAddress := Station;
  Configuration.StationRsnLength := Rsn[1] + 2;
  Move(Rsn^, Configuration.StationRsn[0], Rsn[1] + 2);
  Extension := FindElement(@Event.Data[0], Event.DataLength, 244);
  if Extension <> nil then
  begin
    Move(Extension^, Configuration.StationRsn[Configuration.StationRsnLength], Extension[1] + 2);
    Inc(Configuration.StationRsnLength, Extension[1] + 2);
  end;
  Configuration.AccessPointRsnLength := FRsnLength;
  Move(FRsn[0], Configuration.AccessPointRsn[0], FRsnLength);
  if FWpa3 then
    BeginAccessPointHandshake(FStations[Index].Handshake, Configuration, 1, @FGtk[0], 16, @FIgtk[0])
  else
    BeginAccessPointHandshake(FStations[Index].Handshake, Configuration, 1, @FGtk[0], 16, nil);
  StartAccessPointHandshake(FStations[Index].Handshake, Actions);
  FStations[Index].Running := True;
  SendEapol(Station, @Actions.Reply[0], Actions.ReplyLength);
  Say('hotspot: station ' + BssidText(Event.Bssid) + ' associated; the 4-way handshake begins');
end;

procedure THotspot.HandleEapol(const Event: TAbiWirelessEvent);
var
  Index: Integer;
  Station: TMacAddress;
  Actions: THandshakeActions;
begin
  Move(Event.Bssid[0], Station[0], 6);
  Index := FindStation(Station, False);
  if (Index < 0) or not FStations[Index].Running then
    Exit;
  HandleAccessPointFrame(FStations[Index].Handshake, @Event.Data[0], Event.DataLength, Actions);
  if Actions.Failure <> '' then
  begin
    Say('hotspot: ' + BssidText(Event.Bssid) + ': ' + Actions.Failure);
    Exit;
  end;
  if Actions.ReplyLength > 0 then
    SendEapol(Station, @Actions.Reply[0], Actions.ReplyLength);
  if Actions.Completed then
  begin
    InstallKey(WirelessKeyPairwise, 0, CipherCcmp128, @FStations[Index].Handshake.Ptk.Tk[0],
      FStations[Index].Handshake.Ptk.TkLength, Station);
    WirelessRequest(WirelessAuthorizeStation, FAdapter, @Station[0], 6, 1);
    FStations[Index].Running := False;
    Say('hotspot: station ' + BssidText(Event.Bssid) + ' connected');
  end;
end;

procedure THotspot.HandleEvent(const Event: TAbiWirelessEvent);
begin
  if not FActive then
    Exit;
  case Event.Kind of
    WirelessEventAuthenticationFrame: HandleSae(Event);
    WirelessEventStationAssociated: HandleAssociated(Event);
    WirelessEventEapol: HandleEapol(Event);
    WirelessEventStationLeft:
      Say('hotspot: station ' + BssidText(Event.Bssid) + ' left (reason ' + IntToStr(Event.Status) + ')');
  end;
end;

{ --- DHCP ---------------------------------------------------------------- }

function OptionValue(Message: PByte; Length: Integer; Code: Byte; out Value: PByte; out ValueLength: Integer): Boolean;
var
  Position: Integer;
begin
  Result := False;
  Position := 240;
  while Position < Length do
  begin
    if Message[Position] = 255 then
      Exit;
    if Message[Position] = 0 then
    begin
      Inc(Position);
      Continue;
    end;
    if Position + 2 > Length then
      Exit;
    if Message[Position] = Code then
    begin
      Value := Message + Position + 2;
      ValueLength := Message[Position + 1];
      Exit(Position + 2 + ValueLength <= Length);
    end;
    Inc(Position, 2 + Message[Position + 1]);
  end;
end;

procedure THotspot.ServeDhcp;
var
  Request, Reply: array[0..575] of Byte;
  Received: Int64;
  Value: PByte;
  ValueLength, Lease, Index, Position: Integer;
  Client: TMacAddress;
  Kind: Byte;
  Broadcast: TInternetAddress;
  InterfaceIndex: LongWord;
  Description: TAbiNetworkInterface;

  procedure PutOption(Code: Byte; const Bytes: array of Byte);
  var
    Item: Integer;
  begin
    Reply[Position] := Code;
    Reply[Position + 1] := System.Length(Bytes);
    for Item := 0 to High(Bytes) do
      Reply[Position + 2 + Item] := Bytes[Item];
    Inc(Position, 2 + System.Length(Bytes));
  end;

begin
  if FDhcpSocket < 0 then
  begin
    if not FindNetworkInterface(PChar(FInterfaceName), Description) then
      Exit;
    InterfaceIndex := Description.Index;
    FDhcpSocket := CreateSocket(AddressFamilyIPv4, SocketKindDatagram or SocketKindNonBlocking, ProtocolUdp);
    if FDhcpSocket < 0 then
      Exit;
    SetSocketOption(FDhcpSocket, SocketOptionInterface, InterfaceIndex);
    SetSocketOption(FDhcpSocket, SocketOptionBroadcast, 1);
    if BindSocket(FDhcpSocket, MakeSocketAddress(AnyIpv4Address, DhcpServerPort)) <> ErrorNone then
    begin
      CloseSocket(FDhcpSocket);
      FDhcpSocket := -1;
      Exit;
    end;
  end;
  repeat
    Received := ReceiveOnSocket(FDhcpSocket, @Request[0], SizeOf(Request), SocketFlagDontWait);
    if Received < 240 then
      Exit;
    if (Request[0] <> 1) or (Request[236] <> 99) or (Request[237] <> 130) or (Request[238] <> 83) or
      (Request[239] <> 99) or not OptionValue(@Request[0], Received, 53, Value, ValueLength) then
      Continue;
    Kind := Value[0];
    if not (Kind in [1, 3]) then
      Continue;
    Move(Request[28], Client[0], 6);
    { A request naming another server is that server's. }
    if (Kind = 3) and OptionValue(@Request[0], Received, 54, Value, ValueLength) and (ValueLength = 4) and
      (CompareByte(Value^, HotspotAddress[0], 4) <> 0) then
      Continue;
    Lease := -1;
    for Index := 0 to High(FLeases) do
      if CompareByte(FLeases[Index][0], Client[0], 6) = 0 then
        Lease := Index;
    if Lease < 0 then
    begin
      if Length(FLeases) >= 100 then
        Continue;
      SetLength(FLeases, Length(FLeases) + 1);
      Lease := High(FLeases);
      FLeases[Lease] := Client;
    end;
    FillChar(Reply, SizeOf(Reply), 0);
    Reply[0] := 2;
    Reply[1] := 1;
    Reply[2] := 6;
    Move(Request[4], Reply[4], 4);
    Move(Request[10], Reply[10], 2);
    Reply[16] := 192;
    Reply[17] := 168;
    Reply[18] := 137;
    Reply[19] := FirstLease + Lease;
    Move(HotspotAddress[0], Reply[20], 4);
    Move(Request[28], Reply[28], 16);
    Reply[236] := 99;
    Reply[237] := 130;
    Reply[238] := 83;
    Reply[239] := 99;
    Position := 240;
    { A request for an address that is not the station's here (a lease
      from another network) gets a NAK: the station starts over. }
    if (Kind = 3) and OptionValue(@Request[0], Received, 50, Value, ValueLength) and (ValueLength = 4) and
      ((Value[0] <> 192) or (Value[1] <> 168) or (Value[2] <> 137) or (Value[3] <> FirstLease + Lease)) then
    begin
      FillChar(Reply[12], 8, 0);
      PutOption(53, [6]);
      PutOption(54, HotspotAddress);
      Reply[Position] := 255;
      Inc(Position);
      SendSocketTo(FDhcpSocket, @Reply[0], Position, 0, MakeSocketAddress(BroadcastIpv4Address, DhcpClientPort));
      Say('hotspot: DHCP NAK to ' + BssidText(Client) + ' (an address from another network)');
      Continue;
    end;
    if Kind = 1 then
      PutOption(53, [2])
    else
      PutOption(53, [5]);
    PutOption(54, HotspotAddress);
    PutOption(51, [0, 0, LeaseSeconds shr 8, LeaseSeconds and $FF]);
    PutOption(1, [255, 255, 255, 0]);
    PutOption(3, HotspotAddress);
    PutOption(6, HotspotAddress);
    Reply[Position] := 255;
    Inc(Position);
    Broadcast := BroadcastIpv4Address;
    SendSocketTo(FDhcpSocket, @Reply[0], Position, 0, MakeSocketAddress(Broadcast, DhcpClientPort));
    if Kind = 3 then
      Say(Format('hotspot: 192.168.137.%d given to %s', [FirstLease + Lease, BssidText(Client)]))
    else
      Say(Format('hotspot: 192.168.137.%d offered to %s', [FirstLease + Lease, BssidText(Client)]));
  until False;
end;

procedure THotspot.Tick;
begin
  if FActive then
    ServeDhcp;
end;

end.
