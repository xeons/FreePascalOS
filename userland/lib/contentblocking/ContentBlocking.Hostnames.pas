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

  The filter semantics are translated from uBlock Origin
  (https://github.com/gorhill/uBlock), Copyright (C) 2014-present
  Raymond Hill, under the GNU General Public License version 3.
}

{
  Hostnames as the filters see them: taken from a URL string, their
  registrable domain (libhttp's public suffix rules), their entity (the
  domain's public suffix replaced by "*": "www.example.co.uk" is the
  entity "www.example.*", which "example.*" in a filter names), and
  whether one is the other or a subdomain of it.
}
unit ContentBlocking.Hostnames;

{$mode objfpc}
{$H+}

interface

{ The lower case host of an absolute URL ('' when it has none); a port,
  user info and IPv6 brackets are left out. }
function HostnameFromUrl(const Url: string): string;
{ Where the host starts and how long it is in Url (Start 0: none). }
procedure LocateHostname(const Url: string; out Start, Count: Integer);
{ The registrable domain, or the hostname itself when it has none (an
  IP address, localhost, a public suffix). }
function DomainOfHostname(const Hostname: string): string;
{ "www.example.*" for "www.example.co.uk"; '' when there is none. }
function EntityOfHostname(const Hostname, Domain: string): string;
{ Hostname is Suffix or one of its subdomains. }
function HostnameMatches(const Hostname, Suffix: string): Boolean;
function IsIpAddress(const Hostname: string): Boolean;
{ Not the same registrable domain (uBO's is3rdPartyToDoc). }
function IsThirdParty(const RequestHostname, RequestDomain, DocumentHostname, DocumentDomain: string): Boolean;

implementation

uses
  Http.PublicSuffixes;

procedure LocateHostname(const Url: string; out Start, Count: Integer);
var
  Index, Finish, Authority, LastAt: Integer;
begin
  Start := 0;
  Count := 0;
  Index := Pos('://', Url);
  if Index = 0 then
    Exit;
  Authority := Index + 3;
  Finish := Authority;
  LastAt := 0;
  while (Finish <= Length(Url)) and not (Url[Finish] in ['/', '?', '#', '\']) do
  begin
    if Url[Finish] = '@' then
      LastAt := Finish;
    Inc(Finish);
  end;
  if LastAt <> 0 then
    Authority := LastAt + 1;
  if (Authority <= Length(Url)) and (Url[Authority] = '[') then
  begin
    Index := Authority + 1;
    while (Index < Finish) and (Url[Index] <> ']') do
      Inc(Index);
    Start := Authority + 1;
    Count := Index - Start;
    Exit;
  end;
  Index := Authority;
  while (Index < Finish) and (Url[Index] <> ':') do
    Inc(Index);
  Start := Authority;
  Count := Index - Authority;
  if Count = 0 then
    Start := 0;
end;

function HostnameFromUrl(const Url: string): string;
var
  Start, Count, Index: Integer;
begin
  LocateHostname(Url, Start, Count);
  if Start = 0 then
    Exit('');
  Result := Copy(Url, Start, Count);
  for Index := 1 to Length(Result) do
    if Result[Index] in ['A'..'Z'] then
      Result[Index] := Chr(Ord(Result[Index]) + 32);
  if (Result <> '') and (Result[Length(Result)] = '.') then
    SetLength(Result, Length(Result) - 1);
end;

function IsIpAddress(const Hostname: string): Boolean;
var
  Index: Integer;
begin
  if Hostname = '' then
    Exit(False);
  if Pos(':', Hostname) <> 0 then
    Exit(True);
  for Index := 1 to Length(Hostname) do
    if not (Hostname[Index] in ['0'..'9', '.']) then
      Exit(False);
  Result := True;
end;

function DomainOfHostname(const Hostname: string): string;
begin
  if (Hostname = '') or IsIpAddress(Hostname) then
    Exit(Hostname);
  Result := RegistrableDomainOf(Hostname);
  if Result = '' then
    Result := Hostname;
end;

function EntityOfHostname(const Hostname, Domain: string): string;
var
  Dot: Integer;
begin
  Dot := Pos('.', Domain);
  if (Dot = 0) or (Length(Domain) > Length(Hostname)) then
    Exit('');
  Result := Copy(Hostname, 1, Length(Hostname) - Length(Domain)) + Copy(Domain, 1, Dot) + '*';
end;

function HostnameMatches(const Hostname, Suffix: string): Boolean;
var
  Offset: Integer;
begin
  Offset := Length(Hostname) - Length(Suffix);
  if (Offset < 0) or (Suffix = '') then
    Exit(False);
  if (Offset > 0) and (Hostname[Offset] <> '.') then
    Exit(False);
  Result := CompareByte(Hostname[Offset + 1], Suffix[1], Length(Suffix)) = 0;
end;

function IsThirdParty(const RequestHostname, RequestDomain, DocumentHostname, DocumentDomain: string): Boolean;
var
  Document: string;
begin
  Document := DocumentDomain;
  if Document = '' then
    Document := DocumentHostname;
  if RequestDomain <> '' then
    Exit(RequestDomain <> Document);
  Result := not HostnameMatches(RequestHostname, Document);
end;

end.
