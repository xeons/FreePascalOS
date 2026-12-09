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
  The network service's side of connection sharing:

    - Network.settings' forwarding switches and [Sharing] section
      (Configuration.SharingSettings) are given to the kernel: the
      forwarding switch for every interface, and a share of the uplink
      with each downstream interface named (CallConnectionSharingRequest).
      Shares the settings no longer name and the service made are
      stopped; shares others made (the wireless service's hotspot) are
      left alone.
    - For every share the kernel has, whoever made it, the service runs
      what its flags ask on the downstream interface once it has an IPv4
      address: a DHCP server (NetworkService.DhcpServer) and the DNS
      forwarder (NetworkService.DnsForwarder). It looks again whenever
      the kernel's network changes.
  Asked to end, the service stops the shares it made.
}
unit NetworkService.Sharing;

{$mode objfpc}
{$H+}

interface

uses
  SysUtils,
  Abi.SystemCalls,
  Configuration.SharingSettings,
  NetworkService.DhcpServer,
  NetworkService.DnsForwarder;

type
  TSharingManager = class
  private
    FSettings: TSharingSettings;
    FHaveSettings: Boolean;
    { The downstream interfaces whose shares the service made. }
    FMadeShares: TStringArray;
    FForwarder: TDnsForwarder;
    FDhcpServers: array of TDhcpServer;
    procedure ApplyForwarding(const Settings: TSharingSettings);
    procedure ApplyShares(const Settings: TSharingSettings);
    procedure ApplyDnsServers(const Settings: TSharingSettings);
    function MadeShare(const Name: string): Boolean;
    procedure ForgetMadeShare(const Name: string);
  public
    constructor Create;
    destructor Destroy; override;
    procedure ApplySettings(const Settings: TSharingSettings);
    { Follows the kernel's shares and interfaces. }
    procedure Refresh;
    procedure CollectSockets(var Handles: array of Int64; var Count: Integer);
    { True if Socket was the sharing's. }
    function HandleReadable(Socket: Int64): Boolean;
    procedure HandleDeadlines;
    function NextDeadline: QWord;
    procedure StopAll;
  end;

implementation

uses
  Sys.Kernel,
  Sys.InternetAddresses,
  Sys.NetworkInterfaces,
  Sys.ConnectionSharing,
  NetworkService.Log;

const
  NoSharingDeadline = High(QWord);
  { The DHCP servers' leases are looked at once a minute. }
  PoolExpiryMilliseconds = 60000;

function UptimeMilliseconds: QWord;
begin
  Result := QWord(KernelGetTime(TimeUptimeMilliseconds));
end;

function NameOf(constref Field: array of Char): string;
begin
  Result := string(PChar(@Field[0]));
end;

constructor TSharingManager.Create;
begin
  inherited Create;
  FForwarder := TDnsForwarder.Create;
  FSettings := DefaultSharingSettings;
end;

destructor TSharingManager.Destroy;
var
  Index: Integer;
begin
  for Index := 0 to High(FDhcpServers) do
    FDhcpServers[Index].Free;
  FDhcpServers := nil;
  FForwarder.Free;
  inherited Destroy;
end;

function TSharingManager.MadeShare(const Name: string): Boolean;
var
  Index: Integer;
begin
  for Index := 0 to High(FMadeShares) do
    if FMadeShares[Index] = Name then
      Exit(True);
  Result := False;
end;

procedure TSharingManager.ForgetMadeShare(const Name: string);
var
  Index: Integer;
begin
  for Index := 0 to High(FMadeShares) do
    if FMadeShares[Index] = Name then
    begin
      FMadeShares[Index] := FMadeShares[High(FMadeShares)];
      SetLength(FMadeShares, Length(FMadeShares) - 1);
      Exit;
    end;
end;

procedure TSharingManager.ApplyForwarding(const Settings: TSharingSettings);
var
  Wanted: LongWord;
  Current: LongWord;
  Error: LongInt;
begin
  Wanted := 0;
  if Settings.Ipv4Forwarding then
    Wanted := Wanted or ForwardingIpv4;
  if Settings.Ipv6Forwarding then
    Wanted := Wanted or ForwardingIpv6;
  if (GetForwarding('', Current) = ErrorNone) and (Current = Wanted) then
    Exit;
  Error := SetForwarding('', Wanted);
  if Error <> ErrorNone then
    Say('forwarding: ' + ErrorText(Error))
  else
    Say('forwarding: IPv4 ' + BoolToStr(Settings.Ipv4Forwarding, 'on', 'off') + ', IPv6 ' +
      BoolToStr(Settings.Ipv6Forwarding, 'on', 'off'));
end;

function ShareFlagsOf(const Settings: TSharingSettings): LongWord;
begin
  Result := 0;
  if Settings.DhcpServer then
    Result := Result or ShareFlagDhcpServer;
  if Settings.DnsForwarder then
    Result := Result or ShareFlagDnsForwarder;
  if Settings.AllowInbound then
    Result := Result or ShareFlagAllowInbound;
  if Settings.ForwardIpv6 then
    Result := Result or ShareFlagIpv6Forwarding;
end;

function IsNamed(const Names: TStringArray; const Name: string): Boolean;
var
  Index: Integer;
begin
  for Index := 0 to High(Names) do
    if Names[Index] = Name then
      Exit(True);
  Result := False;
end;

procedure TSharingManager.ApplyShares(const Settings: TSharingSettings);
var
  Problem: string;
  Wanted: TStringArray;
  Flags: LongWord;
  Index: Integer;
  Existing: TAbiConnectionShare;
  Error: LongInt;
  Made: TStringArray;
begin
  Wanted := nil;
  Problem := CheckSharingSettings(Settings);
  if Problem <> '' then
    Say('sharing: ' + Problem + ' (nothing shared)')
  else if SharingIsOn(Settings) then
    Wanted := Settings.Interfaces;
  { Shares the service made that are no longer wanted. }
  Made := Copy(FMadeShares);
  for Index := 0 to High(Made) do
    if not IsNamed(Wanted, Made[Index]) then
    begin
      Error := StopSharing(Made[Index]);
      if (Error = ErrorNone) or (Error = ErrorNotFound) then
        Say(Made[Index] + ': no longer shares a connection');
      ForgetMadeShare(Made[Index]);
    end;
  Flags := ShareFlagsOf(Settings);
  for Index := 0 to High(Wanted) do
  begin
    if FindConnectionShare(Wanted[Index], Existing) and (NameOf(Existing.UplinkName) = Settings.Uplink) and
       (Existing.Flags = Flags) then
    begin
      if not MadeShare(Wanted[Index]) then
      begin
        SetLength(FMadeShares, Length(FMadeShares) + 1);
        FMadeShares[High(FMadeShares)] := Wanted[Index];
      end;
      Continue;
    end;
    Error := ShareConnection(Settings.Uplink, Wanted[Index], Flags);
    if Error <> ErrorNone then
    begin
      Say(Wanted[Index] + ': cannot share the connection of ' + Settings.Uplink + ': ' + ErrorText(Error));
      Continue;
    end;
    Say(Wanted[Index] + ': shares the connection of ' + Settings.Uplink + ' (' + ShareFlagsText(Flags) + ')');
    if not MadeShare(Wanted[Index]) then
    begin
      SetLength(FMadeShares, Length(FMadeShares) + 1);
      FMadeShares[High(FMadeShares)] := Wanted[Index];
    end;
  end;
end;

procedure TSharingManager.ApplyDnsServers(const Settings: TSharingSettings);
var
  Chosen: TSocketAddressArray;
  Index: Integer;
  Address: TInternetAddress;
  Port: Word;
begin
  Chosen := nil;
  for Index := 0 to High(Settings.DnsServers) do
    if ParseDnsServerText(Settings.DnsServers[Index], Address, Port) then
    begin
      SetLength(Chosen, Length(Chosen) + 1);
      Chosen[High(Chosen)] := MakeSocketAddress(Address, Port);
    end;
  FForwarder.SetServers(Chosen);
end;

procedure TSharingManager.ApplySettings(const Settings: TSharingSettings);
begin
  ApplyForwarding(Settings);
  ApplyShares(Settings);
  ApplyDnsServers(Settings);
  FSettings := Settings;
  FHaveSettings := True;
  Refresh;
end;

procedure TSharingManager.Refresh;
var
  Shares: TConnectionShareArray;
  Interfaces: TNetworkInterfaceList;
  ListenNames: array of string;
  ListenAddresses: array of TInternetAddress;
  Servers: array of TDhcpServer;
  Index: Integer;
  Position: Integer;
  Name: string;
  Description: TAbiNetworkInterface;
  InterfaceAddress: TAbiInterfaceAddress;
  Address: TInternetAddress;
  Server: TDhcpServer;
  Found: Boolean;
begin
  if (ListConnectionShares(Shares) <> ErrorNone) or (ListNetworkInterfaces(Interfaces) <> ErrorNone) then
    Exit;
  ListenNames := nil;
  ListenAddresses := nil;
  Servers := nil;
  for Index := 0 to High(Shares) do
  begin
    Name := NameOf(Shares[Index].DownstreamName);
    Found := False;
    for Position := 0 to High(Interfaces) do
      if NameOf(Interfaces[Position].Name) = Name then
      begin
        Description := Interfaces[Position];
        Found := True;
      end;
    if not Found or ((Description.Flags and InterfaceFlagUp) = 0) or
       not FindInterfaceIpv4Address(Description, InterfaceAddress) then
      Continue;
    Address := InterfaceAddressHost(InterfaceAddress);
    if (Shares[Index].Flags and ShareFlagDnsForwarder) <> 0 then
    begin
      SetLength(ListenNames, Length(ListenNames) + 1);
      ListenNames[High(ListenNames)] := Name;
      SetLength(ListenAddresses, Length(ListenAddresses) + 1);
      ListenAddresses[High(ListenAddresses)] := Address;
    end;
    if (Shares[Index].Flags and ShareFlagDhcpServer) <> 0 then
    begin
      Server := nil;
      for Position := 0 to High(FDhcpServers) do
        if (FDhcpServers[Position] <> nil) and (FDhcpServers[Position].InterfaceName = Name) and
           FDhcpServers[Position].Serves(Address, InterfaceAddress.PrefixLength) then
        begin
          Server := FDhcpServers[Position];
          FDhcpServers[Position] := nil;
        end;
      if Server = nil then
      begin
        Server := TDhcpServer.Create(Name, Description.Index, Address, InterfaceAddress.PrefixLength,
          FSettings.LeaseSeconds, '');
        if not Server.Start then
          FreeAndNil(Server);
      end;
      if Server <> nil then
      begin
        SetLength(Servers, Length(Servers) + 1);
        Servers[High(Servers)] := Server;
      end;
    end;
  end;
  for Position := 0 to High(FDhcpServers) do
    if FDhcpServers[Position] <> nil then
    begin
      Say(FDhcpServers[Position].InterfaceName + ': DHCP server stopped');
      FDhcpServers[Position].Free;
    end;
  FDhcpServers := Servers;
  FForwarder.ListenOn(ListenNames, ListenAddresses);
end;

procedure TSharingManager.CollectSockets(var Handles: array of Int64; var Count: Integer);
var
  Index: Integer;
begin
  for Index := 0 to High(FDhcpServers) do
    if (FDhcpServers[Index].Socket >= 0) and (Count <= High(Handles)) then
    begin
      Handles[Count] := FDhcpServers[Index].Socket;
      Inc(Count);
    end;
  FForwarder.CollectSockets(Handles, Count);
end;

function TSharingManager.HandleReadable(Socket: Int64): Boolean;
var
  Index: Integer;
begin
  for Index := 0 to High(FDhcpServers) do
    if FDhcpServers[Index].Socket = Socket then
    begin
      FDhcpServers[Index].HandleReadable;
      Exit(True);
    end;
  Result := FForwarder.HandleReadable(Socket);
end;

procedure TSharingManager.HandleDeadlines;
var
  Now: QWord;
  Index: Integer;
begin
  Now := UptimeMilliseconds;
  FForwarder.HandleDeadlines(Now);
  for Index := 0 to High(FDhcpServers) do
    FDhcpServers[Index].HandleDeadline(Now);
end;

function TSharingManager.NextDeadline: QWord;
begin
  Result := FForwarder.NextDeadline;
  if (Length(FDhcpServers) > 0) and (UptimeMilliseconds + PoolExpiryMilliseconds < Result) then
    Result := UptimeMilliseconds + PoolExpiryMilliseconds;
end;

procedure TSharingManager.StopAll;
var
  Index: Integer;
begin
  for Index := 0 to High(FMadeShares) do
    if StopSharing(FMadeShares[Index]) = ErrorNone then
      Say(FMadeShares[Index] + ': no longer shares a connection');
  FMadeShares := nil;
  for Index := 0 to High(FDhcpServers) do
    FDhcpServers[Index].Free;
  FDhcpServers := nil;
  FForwarder.StopAll;
end;

end.
