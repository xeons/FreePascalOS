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

  As an additional permission under section 7 of the GNU General Public
  License, version 3, this file is covered by the FreePascalOS Platform
  Linking Exception, version 1.0: independent applications targeting
  FreePascalOS may link with it under terms of their choice. See the
  LICENSE.exception file for the exact terms.
}

{
  Forwarding and connection sharing as Network.settings keeps them
  (the network service applies them at each start and change; netshare
  writes them):

    Ipv4Forwarding = false        forward IPv4 between every interface
    Ipv6Forwarding = false        forward IPv6 between every interface

    [Sharing]
    Uplink = "eth0"               the interface whose connection is shared
    Interfaces = ["eth1"]         the downstream interfaces (each needs a
                                  static address: its hosts' gateway)
    DhcpServer = true             serve DHCP on them
    DnsForwarder = true           answer DNS on their addresses
    AllowInbound = false          forward from the uplink to them too
    ForwardIpv6 = false           forward IPv6 arriving on them
    DnsServers = []               the servers the forwarder asks
                                  ("10.0.2.2:5353", "[fd00::1]:53");
                                  empty: the system's
    LeaseSeconds = 3600           the DHCP leases' length

  No Uplink, or no Interfaces: nothing is shared.
}
unit Configuration.SharingSettings;

{$mode objfpc}
{$H+}

interface

uses
  SysUtils,
  Sys.InternetAddresses,
  Configuration.Settings;

const
  SharingSection = 'Network/Sharing';
  Ipv4ForwardingSetting = 'Network/Ipv4Forwarding';
  Ipv6ForwardingSetting = 'Network/Ipv6Forwarding';
  DefaultSharingLeaseSeconds = 3600;
  MinimumSharingLeaseSeconds = 120;
  { The address netshare gives a downstream interface without one. }
  DefaultSharedInterfaceAddress = '10.42.0.1/24';

type
  TSharingSettings = record
    Uplink: string;
    Interfaces: TStringArray;
    DhcpServer: Boolean;
    DnsForwarder: Boolean;
    AllowInbound: Boolean;
    ForwardIpv6: Boolean;
    DnsServers: TStringArray;
    LeaseSeconds: LongWord;
    Ipv4Forwarding: Boolean;
    Ipv6Forwarding: Boolean;
  end;

function DefaultSharingSettings: TSharingSettings;
function ReadSharingSettings(Store: TSettings): TSharingSettings;
{ Writes to the system's scope (the caller flushes). }
procedure WriteSharingSettings(Store: TSettings; const Settings: TSharingSettings);
{ Something is shared. }
function SharingIsOn(const Settings: TSharingSettings): Boolean;
{ What is wrong, or '' if nothing. }
function CheckSharingSettings(const Settings: TSharingSettings): string;
{ "10.0.2.3", "10.0.2.2:5353", "fd00::1", "[fd00::1]:53": the address
  and the port (53 if none). }
function ParseDnsServerText(const Text: string; out Address: TInternetAddress; out Port: Word): Boolean;

implementation

function DefaultSharingSettings: TSharingSettings;
begin
  Result.Uplink := '';
  Result.Interfaces := nil;
  Result.DhcpServer := True;
  Result.DnsForwarder := True;
  Result.AllowInbound := False;
  Result.ForwardIpv6 := False;
  Result.DnsServers := nil;
  Result.LeaseSeconds := DefaultSharingLeaseSeconds;
  Result.Ipv4Forwarding := False;
  Result.Ipv6Forwarding := False;
end;

function ReadSharingSettings(Store: TSettings): TSharingSettings;
begin
  Result := DefaultSharingSettings;
  Result.Uplink := Store.ReadString(SharingSection + '/Uplink', '');
  Result.Interfaces := Store.ReadList(SharingSection + '/Interfaces', nil);
  Result.DhcpServer := Store.ReadBoolean(SharingSection + '/DhcpServer', True);
  Result.DnsForwarder := Store.ReadBoolean(SharingSection + '/DnsForwarder', True);
  Result.AllowInbound := Store.ReadBoolean(SharingSection + '/AllowInbound', False);
  Result.ForwardIpv6 := Store.ReadBoolean(SharingSection + '/ForwardIpv6', False);
  Result.DnsServers := Store.ReadList(SharingSection + '/DnsServers', nil);
  Result.LeaseSeconds := LongWord(Store.ReadIntegerWithin(SharingSection + '/LeaseSeconds',
    DefaultSharingLeaseSeconds, MinimumSharingLeaseSeconds, 7 * 24 * 3600));
  Result.Ipv4Forwarding := Store.ReadBoolean(Ipv4ForwardingSetting, False);
  Result.Ipv6Forwarding := Store.ReadBoolean(Ipv6ForwardingSetting, False);
end;

procedure WriteSharingSettings(Store: TSettings; const Settings: TSharingSettings);
begin
  Store.WriteString(SharingSection + '/Uplink', Settings.Uplink, ScopeSystem);
  Store.WriteList(SharingSection + '/Interfaces', Settings.Interfaces, ScopeSystem);
  Store.WriteBoolean(SharingSection + '/DhcpServer', Settings.DhcpServer, ScopeSystem);
  Store.WriteBoolean(SharingSection + '/DnsForwarder', Settings.DnsForwarder, ScopeSystem);
  Store.WriteBoolean(SharingSection + '/AllowInbound', Settings.AllowInbound, ScopeSystem);
  Store.WriteBoolean(SharingSection + '/ForwardIpv6', Settings.ForwardIpv6, ScopeSystem);
  Store.WriteList(SharingSection + '/DnsServers', Settings.DnsServers, ScopeSystem);
  Store.WriteInteger(SharingSection + '/LeaseSeconds', Settings.LeaseSeconds, ScopeSystem);
  Store.WriteBoolean(Ipv4ForwardingSetting, Settings.Ipv4Forwarding, ScopeSystem);
  Store.WriteBoolean(Ipv6ForwardingSetting, Settings.Ipv6Forwarding, ScopeSystem);
end;

function SharingIsOn(const Settings: TSharingSettings): Boolean;
begin
  Result := (Settings.Uplink <> '') and (Length(Settings.Interfaces) > 0);
end;

function ParseDnsServerText(const Text: string; out Address: TInternetAddress; out Port: Word): Boolean;
var
  Host: string;
  PortText: string;
  Closing: Integer;
  Colons: Integer;
  Index: Integer;
  Value: Integer;
begin
  Port := 53;
  Address := AnyIpv4Address;
  Host := Trim(Text);
  PortText := '';
  if (Host <> '') and (Host[1] = '[') then
  begin
    Closing := Pos(']', Host);
    if Closing = 0 then
      Exit(False);
    if Closing < Length(Host) then
    begin
      if Host[Closing + 1] <> ':' then
        Exit(False);
      PortText := Copy(Host, Closing + 2, Length(Host));
    end;
    Host := Copy(Host, 2, Closing - 2);
  end
  else
  begin
    Colons := 0;
    for Index := 1 to Length(Host) do
      if Host[Index] = ':' then
        Inc(Colons);
    if Colons = 1 then
    begin
      PortText := Copy(Host, Pos(':', Host) + 1, Length(Host));
      Host := Copy(Host, 1, Pos(':', Host) - 1);
    end;
  end;
  if PortText <> '' then
  begin
    if not TryStrToInt(PortText, Value) or (Value < 1) or (Value > 65535) then
      Exit(False);
    Port := Word(Value);
  end;
  Result := TextToAddress(Host, Address) and not AddressIsUnspecified(Address) and
    not AddressIsMulticast(Address);
end;

function CheckSharingSettings(const Settings: TSharingSettings): string;
var
  Index: Integer;
  Other: Integer;
  Address: TInternetAddress;
  Port: Word;
begin
  Result := '';
  if not SharingIsOn(Settings) then
    Exit;
  for Index := 0 to High(Settings.Interfaces) do
  begin
    if Settings.Interfaces[Index] = Settings.Uplink then
      Exit('the uplink ' + Settings.Uplink + ' cannot also be shared with');
    if (Settings.Interfaces[Index] = 'lo') or (Settings.Uplink = 'lo') then
      Exit('the loopback interface cannot be shared');
    for Other := 0 to Index - 1 do
      if Settings.Interfaces[Other] = Settings.Interfaces[Index] then
        Exit(Settings.Interfaces[Index] + ' is named twice');
  end;
  for Index := 0 to High(Settings.DnsServers) do
    if not ParseDnsServerText(Settings.DnsServers[Index], Address, Port) then
      Exit('the DNS server "' + Settings.DnsServers[Index] + '" is not an address (with a port)');
end;

end.
