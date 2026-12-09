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
  netshare: sharing this machine's connection with another network,
  and forwarding.

    netshare [status]            forwarding, the shares and their hosts' flows
    netshare start UPLINK INTERFACE [options]
                                 share UPLINK's connection with INTERFACE's
                                 network: INTERFACE gets a static address
                                 (10.42.0.1/24 unless it has one, or
                                 --address), DHCP and DNS for its hosts
        --address A/P            INTERFACE's address
        --no-dhcp, --no-dns      without the DHCP server, the DNS forwarder
        --allow-inbound          forward from UPLINK to INTERFACE's network too
        --ipv6                   forward IPv6 arriving on INTERFACE too
        --dns-server S[:PORT]    the forwarder asks S (again for more)
    netshare stop [INTERFACE]    stop sharing (with every interface if none)
    netshare forwarding [on|off] [--ipv6]
                                 forwarding between every interface
    netshare connections         the translated flows

  Changes are written to Network.settings (root only), which the network
  service applies and keeps across restarts; the status comes from the
  kernel (CallConnectionSharingRequest).
}
program netshare;

{$mode objfpc}
{$H+}

uses
  SysUtils,
  Abi.SystemCalls,
  Sys.Errors,
  Sys.Kernel,
  Sys.InternetAddresses,
  Sys.NetworkInterfaces,
  Sys.ConnectionSharing,
  Configuration.Settings,
  Configuration.Locations,
  Configuration.NetworkSettings,
  Configuration.SharingSettings;

const
  ApplyWaitMilliseconds = 10000;

procedure Fail(const Text: string);
begin
  WriteLn(StdErr, 'netshare: ', Text);
  Halt(1);
end;

procedure Usage;
begin
  WriteLn(StdErr, 'usage: netshare [status]');
  WriteLn(StdErr, '       netshare start UPLINK INTERFACE [--address A/P] [--no-dhcp] [--no-dns]');
  WriteLn(StdErr, '                [--allow-inbound] [--ipv6] [--dns-server S[:PORT]]...');
  WriteLn(StdErr, '       netshare stop [INTERFACE]');
  WriteLn(StdErr, '       netshare forwarding [on|off] [--ipv6]');
  WriteLn(StdErr, '       netshare connections');
  Halt(2);
end;

function NameOf(constref Field: array of Char): string;
begin
  Result := string(PChar(@Field[0]));
end;

function Ipv4Text(constref Bytes: array of Byte): string;
begin
  Result := Format('%d.%d.%d.%d', [Bytes[0], Bytes[1], Bytes[2], Bytes[3]]);
end;

function OnOff(Value: Boolean): string;
begin
  if Value then
    Result := 'on'
  else
    Result := 'off';
end;

{ --- Status ---------------------------------------------------------------- }

procedure ShowStatus;
var
  Forwarding: LongWord;
  Shares: TConnectionShareArray;
  Index: Integer;
  Error: LongInt;
begin
  Error := GetForwarding('', Forwarding);
  if Error <> ErrorNone then
    Fail('cannot read the forwarding switches: ' + string(ErrorMessage(Error)));
  WriteLn('forwarding: IPv4 ', OnOff((Forwarding and ForwardingIpv4) <> 0), ', IPv6 ',
    OnOff((Forwarding and ForwardingIpv6) <> 0));
  Error := ListConnectionShares(Shares);
  if Error <> ErrorNone then
    Fail('cannot list the shares: ' + string(ErrorMessage(Error)));
  if Length(Shares) = 0 then
  begin
    WriteLn('nothing shared');
    Exit;
  end;
  for Index := 0 to High(Shares) do
  begin
    Write(NameOf(Shares[Index].DownstreamName), ': shares ', NameOf(Shares[Index].UplinkName));
    if Shares[Index].OutsideAddress[0] <> 0 then
      Write(' (as ', Ipv4Text(Shares[Index].OutsideAddress), ')')
    else
      Write(' (no address yet)');
    if Shares[Index].Flags <> 0 then
      Write(', ', ShareFlagsText(Shares[Index].Flags));
    WriteLn;
    WriteLn(Format('  %d flows, %d datagrams out, %d in', [Shares[Index].TranslationCount,
      Shares[Index].PacketsOut, Shares[Index].PacketsIn]));
  end;
end;

function ProtocolText(Protocol: LongWord): string;
begin
  case Protocol of
    ProtocolTcp: Result := 'tcp';
    ProtocolUdp: Result := 'udp';
    ProtocolIcmp: Result := 'icmp';
  else
    Result := IntToStr(Protocol);
  end;
end;

function TcpStateText(State: LongWord): string;
begin
  case State of
    TcpStateSynSent: Result := 'SYN_SENT';
    TcpStateSynReceived: Result := 'SYN_RECEIVED';
    TcpStateEstablished: Result := 'ESTABLISHED';
    TcpStateFinWait1: Result := 'CLOSING';
    TcpStateLastAck: Result := 'LAST_ACK';
    TcpStateTimeWait: Result := 'TIME_WAIT';
    TcpStateClosed: Result := 'CLOSED';
  else
    Result := '';
  end;
end;

procedure ShowConnections;
var
  Entries: TTranslationEntryArray;
  Index: Integer;
  Error: LongInt;
  State: string;
begin
  Error := ListTranslations(Entries);
  if Error <> ErrorNone then
    Fail('cannot list the flows: ' + string(ErrorMessage(Error)));
  WriteLn(Format('%-5s %-21s %-21s %-21s %-12s %7s', ['proto', 'inside', 'outside', 'remote', 'state',
    'expires']));
  for Index := 0 to High(Entries) do
  begin
    State := TcpStateText(Entries[Index].State);
    if (State = '') and (Entries[Index].Answered <> 0) then
      State := 'answered'
    else if State = '' then
      State := 'unanswered';
    WriteLn(Format('%-5s %-21s %-21s %-21s %-12s %6ds', [ProtocolText(Entries[Index].Protocol),
      Ipv4Text(Entries[Index].InsideAddress) + ':' + IntToStr(Entries[Index].InsidePort),
      Ipv4Text(Entries[Index].OutsideAddress) + ':' + IntToStr(Entries[Index].OutsidePort),
      Ipv4Text(Entries[Index].RemoteAddress) + ':' + IntToStr(Entries[Index].RemotePort),
      State, Entries[Index].ExpiresInSeconds]));
  end;
  WriteLn(Length(Entries), ' flows');
end;

{ --- Changing the settings -------------------------------------------------- }

procedure Save(Store: TSettings);
var
  Error: LongInt;
begin
  Error := Store.Flush;
  if Error <> ErrorNone then
    Fail('cannot write Network.settings: ' + string(ErrorMessage(Error)) + ' (root only)');
end;

function InterfaceExists(const Name: string): Boolean;
var
  Description: TAbiNetworkInterface;
begin
  Result := FindNetworkInterface(PChar(Name), Description);
end;

{ Waits for the network service to make (or end) the share. }
procedure WaitForShare(const Downstream: string; Wanted: Boolean);
var
  Deadline: QWord;
  Share: TAbiConnectionShare;
begin
  Deadline := QWord(KernelGetTime(TimeUptimeMilliseconds)) + ApplyWaitMilliseconds;
  repeat
    if FindConnectionShare(Downstream, Share) = Wanted then
      Exit;
    KernelSleep(200);
  until QWord(KernelGetTime(TimeUptimeMilliseconds)) >= Deadline;
  if Wanted then
    WriteLn(StdErr, 'netshare: the network service has not applied it yet (see /var/log/network.log)')
  else
    WriteLn(StdErr, 'netshare: ', Downstream, ' still shares (see /var/log/network.log)');
end;

procedure StartSharing(const Uplink, Downstream: string; const Options: array of string);
var
  Store: TSettings;
  Sharing: TSharingSettings;
  Interfaces: TInterfaceSettings;
  Address: string;
  Index: Integer;
  Problem: string;
  Found: Boolean;
  ServerAddress: TInternetAddress;
  ServerPort: Word;
begin
  if not InterfaceExists(Uplink) then
    Fail('there is no interface ' + Uplink);
  if not InterfaceExists(Downstream) then
    Fail('there is no interface ' + Downstream);
  Store := OpenSystemSettings;
  try
    Sharing := ReadSharingSettings(Store);
    if Sharing.Uplink <> Uplink then
    begin
      { One uplink: sharing another one starts afresh. }
      Sharing.Interfaces := nil;
      Sharing.DnsServers := nil;
    end;
    Sharing.Uplink := Uplink;
    Sharing.DhcpServer := True;
    Sharing.DnsForwarder := True;
    Sharing.AllowInbound := False;
    Sharing.ForwardIpv6 := False;
    Address := '';
    Index := 0;
    while Index <= High(Options) do
    begin
      if Options[Index] = '--no-dhcp' then
        Sharing.DhcpServer := False
      else if Options[Index] = '--no-dns' then
        Sharing.DnsForwarder := False
      else if Options[Index] = '--allow-inbound' then
        Sharing.AllowInbound := True
      else if Options[Index] = '--ipv6' then
        Sharing.ForwardIpv6 := True
      else if (Options[Index] = '--address') and (Index < High(Options)) then
      begin
        Inc(Index);
        Address := Options[Index];
      end
      else if (Options[Index] = '--dns-server') and (Index < High(Options)) then
      begin
        Inc(Index);
        if not ParseDnsServerText(Options[Index], ServerAddress, ServerPort) then
          Fail('"' + Options[Index] + '" is not an address (with a port)');
        SetLength(Sharing.DnsServers, Length(Sharing.DnsServers) + 1);
        Sharing.DnsServers[High(Sharing.DnsServers)] := Options[Index];
      end
      else
        Usage;
      Inc(Index);
    end;
    Found := False;
    for Index := 0 to High(Sharing.Interfaces) do
      if Sharing.Interfaces[Index] = Downstream then
        Found := True;
    if not Found then
    begin
      SetLength(Sharing.Interfaces, Length(Sharing.Interfaces) + 1);
      Sharing.Interfaces[High(Sharing.Interfaces)] := Downstream;
    end;
    Problem := CheckSharingSettings(Sharing);
    if Problem <> '' then
      Fail(Problem);
    { The downstream interface is its hosts' gateway: a static address. }
    Interfaces := ReadInterfaceSettings(Store, Downstream);
    if (Address <> '') or (Interfaces.Method <> NetworkMethodStatic) or (Interfaces.Address = '') then
    begin
      if Address = '' then
        Address := DefaultSharedInterfaceAddress;
      Interfaces.Method := NetworkMethodStatic;
      Interfaces.Address := Address;
      Interfaces.Gateway := '';
      Interfaces.Up := True;
      if CheckInterfaceSettings(Interfaces) <> NetworkSettingsValid then
        Fail(Address + ': ' + NetworkSettingsProblemText(CheckInterfaceSettings(Interfaces)));
      WriteInterfaceSettings(Store, Interfaces);
    end;
    WriteSharingSettings(Store, Sharing);
    Save(Store);
  finally
    Store.Free;
  end;
  WaitForShare(Downstream, True);
  ShowStatus;
end;

procedure StopSharingWith(const Downstream: string);
var
  Store: TSettings;
  Sharing: TSharingSettings;
  Kept: TStringArray;
  Index: Integer;
  Stopped: TStringArray;
begin
  Store := OpenSystemSettings;
  try
    Sharing := ReadSharingSettings(Store);
    Kept := nil;
    Stopped := nil;
    for Index := 0 to High(Sharing.Interfaces) do
      if (Downstream = '') or (Sharing.Interfaces[Index] = Downstream) then
      begin
        SetLength(Stopped, Length(Stopped) + 1);
        Stopped[High(Stopped)] := Sharing.Interfaces[Index];
      end
      else
      begin
        SetLength(Kept, Length(Kept) + 1);
        Kept[High(Kept)] := Sharing.Interfaces[Index];
      end;
    if Length(Stopped) = 0 then
    begin
      if Downstream = '' then
        Fail('nothing is shared in Network.settings');
      Fail(Downstream + ' is not shared in Network.settings');
    end;
    Sharing.Interfaces := Kept;
    if Length(Kept) = 0 then
      Sharing.Uplink := '';
    WriteSharingSettings(Store, Sharing);
    Save(Store);
  finally
    Store.Free;
  end;
  for Index := 0 to High(Stopped) do
    WaitForShare(Stopped[Index], False);
  ShowStatus;
end;

procedure ChangeForwarding(const Options: array of string);
var
  Store: TSettings;
  Sharing: TSharingSettings;
  TurnOn: Boolean;
  Ipv6: Boolean;
  Index: Integer;
  HasValue: Boolean;
begin
  Ipv6 := False;
  HasValue := False;
  TurnOn := False;
  for Index := 0 to High(Options) do
    if Options[Index] = 'on' then
    begin
      TurnOn := True;
      HasValue := True;
    end
    else if Options[Index] = 'off' then
    begin
      TurnOn := False;
      HasValue := True;
    end
    else if Options[Index] = '--ipv6' then
      Ipv6 := True
    else
      Usage;
  if not HasValue then
  begin
    ShowStatus;
    Exit;
  end;
  Store := OpenSystemSettings;
  try
    Sharing := ReadSharingSettings(Store);
    if Ipv6 then
      Sharing.Ipv6Forwarding := TurnOn
    else
      Sharing.Ipv4Forwarding := TurnOn;
    Store.WriteBoolean(Ipv4ForwardingSetting, Sharing.Ipv4Forwarding, ScopeSystem);
    Store.WriteBoolean(Ipv6ForwardingSetting, Sharing.Ipv6Forwarding, ScopeSystem);
    Save(Store);
  finally
    Store.Free;
  end;
  KernelSleep(500);
  ShowStatus;
end;

var
  Command: string;
  Options: array of string;
  Index: Integer;

begin
  Command := 'status';
  if ParamCount >= 1 then
    Command := ParamStr(1);
  Options := nil;
  for Index := 2 to ParamCount do
  begin
    SetLength(Options, Length(Options) + 1);
    Options[High(Options)] := ParamStr(Index);
  end;
  if Command = 'status' then
    ShowStatus
  else if Command = 'connections' then
    ShowConnections
  else if Command = 'start' then
  begin
    if Length(Options) < 2 then
      Usage;
    StartSharing(Options[0], Options[1], Copy(Options, 2, Length(Options)));
  end
  else if Command = 'stop' then
  begin
    if Length(Options) > 1 then
      Usage;
    if Length(Options) = 1 then
      StopSharingWith(Options[0])
    else
      StopSharingWith('');
  end
  else if Command = 'forwarding' then
    ChangeForwarding(Options)
  else
    Usage;
end.
