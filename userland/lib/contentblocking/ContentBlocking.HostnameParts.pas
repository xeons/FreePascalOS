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

  Translated from uBlock Origin (https://github.com/gorhill/uBlock,
  src/js/uri-utils.js and src/js/dynamic-net-filtering.js), Copyright
  (C) 2014-present Raymond Hill, under the GNU General Public License
  version 3.
}

{
  A hostname and the broader names dynamic rules and switches are looked
  up under, most specific first, ending with "*": "a.b.example.com",
  "b.example.com", "example.com", "com", "*". An IPv4 address broadens
  by dropping its last number ("10.1.2.3", "10.1.2", "10.1", "10", "*");
  an IPv6 address goes straight to "*".
}
unit ContentBlocking.HostnameParts;

{$mode objfpc}
{$H+}

interface

uses
  SysUtils;

{ Hostname then each broader name, ending with "*" ('' gives nothing,
  "*" gives just "*"). }
function DecomposeHostname(const Hostname: string): TStringArray;
{ The next broader name ('' after "*"). }
function BroaderHostname(const Hostname: string): string;
{ uBO's is3rdParty of dynamic filtering: Destination is not Source's
  registrable domain or under it ("*" on either side: never). }
function IsThirdPartyTo(const SourceHostname, DestinationHostname: string): Boolean;
{ Hostname is Suffix or one of its subdomains. }
function IsHostnameOrSubdomain(const Hostname, Suffix: string): Boolean;

implementation

uses
  ContentBlocking.Hostnames;

function LooksLikeName(const Hostname: string): Boolean;
var
  Index: Integer;
begin
  { uBO's very coarse test: a letter past "f", "_" or "-" make a name. }
  for Index := 1 to Length(Hostname) do
    if Hostname[Index] in ['g'..'z', 'G'..'Z', '_', '-'] then
      Exit(True);
  Result := False;
end;

function LooksLikeIpv4(const Hostname: string): Boolean;
var
  Index: Integer;
begin
  Index := Length(Hostname);
  if (Index = 0) or not (Hostname[Index] in ['0'..'9']) then
    Exit(False);
  while (Index > 0) and (Hostname[Index] in ['0'..'9']) do
    Dec(Index);
  Result := (Index > 0) and (Hostname[Index] = '.');
end;

function BroaderName(const Hostname: string): string;
var
  Dot: Integer;
begin
  Dot := Pos('.', Hostname);
  if Dot > 0 then
    Exit(Copy(Hostname, Dot + 1, Length(Hostname)));
  if (Hostname <> '*') and (Hostname <> '') then
    Result := '*'
  else
    Result := '';
end;

function BroaderIpv4(const Address: string): string;
var
  Dot: Integer;
begin
  if (Address = '*') or (Address = '') then
    Exit('');
  Dot := LastDelimiter('.', Address);
  if Dot = 0 then
    Exit('*');
  Result := Copy(Address, 1, Dot - 1);
end;

function BroaderIpv6(const Address: string): string;
begin
  if (Address <> '*') and (Address <> '') then
    Result := '*'
  else
    Result := '';
end;

type
  TBroadening = (BroadenName, BroadenIpv4, BroadenIpv6);

function BroadeningOf(const Hostname: string): TBroadening;
begin
  Result := BroadenName;
  if not LooksLikeName(Hostname) then
  begin
    if LooksLikeIpv4(Hostname) then
      Result := BroadenIpv4
    else if (Hostname <> '') and (Hostname[1] = '[') then
      Result := BroadenIpv6;
  end;
end;

function Broaden(const Hostname: string; Kind: TBroadening): string;
begin
  case Kind of
    BroadenIpv4: Result := BroaderIpv4(Hostname);
    BroadenIpv6: Result := BroaderIpv6(Hostname);
  else
    Result := BroaderName(Hostname);
  end;
end;

function BroaderHostname(const Hostname: string): string;
begin
  Result := Broaden(Hostname, BroadeningOf(Hostname));
end;

function DecomposeHostname(const Hostname: string): TStringArray;
var
  Kind: TBroadening;
  Name: string;
  Count: Integer;
begin
  Result := nil;
  if Hostname = '' then
    Exit;
  Kind := BroadeningOf(Hostname);
  SetLength(Result, 8);
  Count := 0;
  Name := Hostname;
  while Name <> '' do
  begin
    if Count = Length(Result) then
      SetLength(Result, Count * 2);
    Result[Count] := Name;
    Inc(Count);
    Name := Broaden(Name, Kind);
  end;
  SetLength(Result, Count);
end;

function IsThirdPartyTo(const SourceHostname, DestinationHostname: string): Boolean;
var
  SourceDomain: string;
  Before: Integer;
begin
  if (DestinationHostname = '*') or (SourceHostname = '*') or (SourceHostname = '') then
    Exit(False);
  SourceDomain := DomainOfHostname(SourceHostname);
  if SourceDomain = '' then
    SourceDomain := SourceHostname;
  if (Length(DestinationHostname) < Length(SourceDomain)) or
     (Copy(DestinationHostname, Length(DestinationHostname) - Length(SourceDomain) + 1, Length(SourceDomain)) <>
      SourceDomain) then
    Exit(True);
  if Length(DestinationHostname) = Length(SourceDomain) then
    Exit(False);
  Before := Length(DestinationHostname) - Length(SourceDomain);
  Result := DestinationHostname[Before] <> '.';
end;

function IsHostnameOrSubdomain(const Hostname, Suffix: string): Boolean;
begin
  Result := HostnameMatches(Hostname, Suffix);
end;

end.
