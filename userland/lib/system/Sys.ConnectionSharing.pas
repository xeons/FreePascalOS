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
  Forwarding and connection sharing from user mode, through
  CallConnectionSharingRequest (Abi.ConnectionSharing.inc).

  ShareConnection('eth0', 'wlan0', ShareFlagDnsForwarder) makes this
  machine the router of wlan0's network: its hosts reach the world
  through eth0 with eth0's address, and the network service answers DNS
  on wlan0's address. StopSharing('wlan0') ends it. Both are root's;
  the shares last until the next boot (the network service makes those
  Network.settings asks for again at each start). Listing is anyone's.
}
unit Sys.ConnectionSharing;

{$mode objfpc}{$H+}

interface

uses
  Abi.SystemCalls;

type
  TConnectionShareArray = array of TAbiConnectionShare;
  TTranslationEntryArray = array of TAbiTranslationEntry;

{ Shares Uplink's connection with Downstream (ShareFlag*); replaces
  Downstream's share if it had one. Uplink '': the interface of the
  IPv4 default route (ErrorNetworkUnreachable without one). }
function ShareConnection(const Uplink, Downstream: string; Flags: LongWord): LongInt;
{ The interface the IPv4 default route leaves by ('' if there is none). }
function DefaultRouteInterface: string;
function StopSharing(const Downstream: string): LongInt;
function ListConnectionShares(out Shares: TConnectionShareArray): LongInt;
{ Downstream's share; False if it shares nothing. }
function FindConnectionShare(const Downstream: string; out Share: TAbiConnectionShare): Boolean;
function ListTranslations(out Entries: TTranslationEntryArray): LongInt;
{ Forwarding* for InterfaceName ('': the switch for every interface). }
function SetForwarding(const InterfaceName: string; Forwarding: LongWord): LongInt;
function GetForwarding(const InterfaceName: string; out Forwarding: LongWord): LongInt;
{ "dhcp, dns" for the flags (empty for none). }
function ShareFlagsText(Flags: LongWord): string;

implementation

uses
  SysUtils,
  Sys.NetworkInterfaces;

function Request(Operation: LongWord; Address: Pointer; Length: QWord): Int64;
begin
  Result := SystemCall(CallConnectionSharingRequest, Operation, QWord(Address), Length, 0, 0, 0);
end;

function Status(Value: Int64): LongInt;
begin
  if Value < 0 then
    Result := LongInt(-Value)
  else
    Result := ErrorNone;
end;

procedure PutName(var Field: array of Char; const Name: string);
var
  Index: Integer;
begin
  FillChar(Field[0], Length(Field), 0);
  for Index := 1 to Length(Name) do
    if Index <= High(Field) then
      Field[Index - 1] := Name[Index];
end;

function DefaultRouteInterface: string;
var
  Routes: TRouteList;
  Index: Integer;
  BestMetric: LongWord;
begin
  Result := '';
  BestMetric := High(LongWord);
  if ListRoutes(Routes) <> ErrorNone then
    Exit;
  for Index := 0 to High(Routes) do
    if (Routes[Index].Destination.Family = AddressFamilyIPv4) and (Routes[Index].Destination.PrefixLength = 0) and
       ((Routes[Index].Flags and RouteFlagUp) <> 0) and (Routes[Index].Metric < BestMetric) then
    begin
      Result := string(PChar(@Routes[Index].InterfaceName[0]));
      BestMetric := Routes[Index].Metric;
    end;
end;

function ShareConnection(const Uplink, Downstream: string; Flags: LongWord): LongInt;
var
  Share: TAbiConnectionShare;
  UplinkName: string;
begin
  UplinkName := Uplink;
  if UplinkName = '' then
    UplinkName := DefaultRouteInterface;
  if UplinkName = '' then
    Exit(ErrorNetworkUnreachable);
  FillChar(Share, SizeOf(Share), 0);
  PutName(Share.UplinkName, UplinkName);
  PutName(Share.DownstreamName, Downstream);
  Share.Flags := Flags;
  Result := Status(Request(SharingOperationShare, @Share, SizeOf(Share)));
end;

function StopSharing(const Downstream: string): LongInt;
var
  Share: TAbiConnectionShare;
begin
  FillChar(Share, SizeOf(Share), 0);
  PutName(Share.DownstreamName, Downstream);
  Result := Status(Request(SharingOperationStopSharing, @Share, SizeOf(Share)));
end;

function ListConnectionShares(out Shares: TConnectionShareArray): LongInt;
var
  Count: Int64;
begin
  Shares := nil;
  SetLength(Shares, MaximumConnectionShares);
  Count := Request(SharingOperationListShares, @Shares[0], Length(Shares));
  if Count < 0 then
  begin
    Shares := nil;
    Exit(LongInt(-Count));
  end;
  if Count < Length(Shares) then
    SetLength(Shares, Count);
  Result := ErrorNone;
end;

function FindConnectionShare(const Downstream: string; out Share: TAbiConnectionShare): Boolean;
var
  Shares: TConnectionShareArray;
  Index: Integer;
begin
  FillChar(Share, SizeOf(Share), 0);
  if ListConnectionShares(Shares) <> ErrorNone then
    Exit(False);
  for Index := 0 to High(Shares) do
    if string(PChar(@Shares[Index].DownstreamName[0])) = Downstream then
    begin
      Share := Shares[Index];
      Exit(True);
    end;
  Result := False;
end;

function ListTranslations(out Entries: TTranslationEntryArray): LongInt;
var
  Count: Int64;
begin
  Entries := nil;
  Count := Request(SharingOperationListTranslations, nil, 0);
  if Count < 0 then
    Exit(LongInt(-Count));
  if Count = 0 then
    Exit(ErrorNone);
  { Room for some that appear meanwhile. }
  SetLength(Entries, Count + 16);
  Count := Request(SharingOperationListTranslations, @Entries[0], Length(Entries));
  if Count < 0 then
  begin
    Entries := nil;
    Exit(LongInt(-Count));
  end;
  if Count < Length(Entries) then
    SetLength(Entries, Count);
  Result := ErrorNone;
end;

function SetForwarding(const InterfaceName: string; Forwarding: LongWord): LongInt;
var
  Settings: TAbiForwardingSettings;
begin
  FillChar(Settings, SizeOf(Settings), 0);
  PutName(Settings.InterfaceName, InterfaceName);
  Settings.Forwarding := Forwarding;
  Result := Status(Request(SharingOperationSetForwarding, @Settings, SizeOf(Settings)));
end;

function GetForwarding(const InterfaceName: string; out Forwarding: LongWord): LongInt;
var
  Settings: TAbiForwardingSettings;
begin
  FillChar(Settings, SizeOf(Settings), 0);
  PutName(Settings.InterfaceName, InterfaceName);
  Result := Status(Request(SharingOperationGetForwarding, @Settings, SizeOf(Settings)));
  Forwarding := Settings.Forwarding;
end;

function ShareFlagsText(Flags: LongWord): string;

  procedure Add(const Word: string);
  begin
    if Result <> '' then
      Result := Result + ', ';
    Result := Result + Word;
  end;

begin
  Result := '';
  if (Flags and ShareFlagDhcpServer) <> 0 then
    Add('dhcp');
  if (Flags and ShareFlagDnsForwarder) <> 0 then
    Add('dns');
  if (Flags and ShareFlagAllowInbound) <> 0 then
    Add('inbound');
  if (Flags and ShareFlagIpv6Forwarding) <> 0 then
    Add('ipv6');
end;

end.
