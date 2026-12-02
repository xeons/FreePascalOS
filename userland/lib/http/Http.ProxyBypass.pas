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
  Which requests skip the proxy: the NO_PROXY list as curl reads it.
  Entries are separated by commas (or white space):

    *                 every host;
    example.com       that host and every name under it; a leading
                      dot (".example.com") means the same, and a
                      trailing dot is ignored;
    192.168.1.7       that address (names are not looked up, so a name
                      matches only names and an address only addresses);
    10.0.0.0/8        every address in the range (IPv6 too: fe80::/10);
    [::1], ::1        an IPv6 address, with or without brackets;
    host:8080         the entry only for that port ("[::1]:8080").

  Names compare without regard to case. Entries that are none of these
  are skipped.

  Plain Pascal (the RTL only), checked on the host by tools/HttpTest.
}
unit Http.ProxyBypass;

{$mode objfpc}
{$H+}

interface

uses
  Url.Records;

{ True when the URL's host (and port) is on the list. }
function ProxyBypassed(const NoProxy: string; constref Url: TUrlRecord): Boolean;

implementation

uses
  SysUtils,
  Url.IpAddresses;

type
  TBypassEntryKind = (EntryEverything, EntryName, EntryIpv4, EntryIpv6);

  TBypassEntry = record
    Kind: TBypassEntryKind;
    { Lower case, without leading and trailing dots. }
    Name: string;
    Ipv4: LongWord;
    Ipv6: TIpv6Groups;
    { How many leading bits must agree (the whole address unless a
      "/bits" range was given). }
    PrefixBits: Integer;
    { -1: any port. }
    Port: LongInt;
  end;

function SplitEntries(const NoProxy: string): TStringArray;
var
  Index: Integer;
  Current: string;

  procedure Flush;
  begin
    if Current <> '' then
    begin
      SetLength(Result, Length(Result) + 1);
      Result[High(Result)] := Current;
    end;
    Current := '';
  end;

begin
  Result := nil;
  Current := '';
  for Index := 1 to Length(NoProxy) do
    if NoProxy[Index] in [',', ' ', #9, #10, #13] then
      Flush
    else
      Current := Current + NoProxy[Index];
  Flush;
end;

{ "host:port", "[v6]:port", "[v6]" or "v6" (more than one colon: no
  port) into the host part and the port (-1 when none). }
function SplitPort(const Text: string; out Host: string; out Port: LongInt): Boolean;
var
  Close, Colon: Integer;
  PortText: string;
begin
  Port := -1;
  Host := Text;
  PortText := '';
  if (Text <> '') and (Text[1] = '[') then
  begin
    Close := Pos(']', Text);
    if Close = 0 then
      Exit(False);
    Host := Copy(Text, 2, Close - 2);
    if Close < Length(Text) then
    begin
      if Text[Close + 1] <> ':' then
        Exit(False);
      PortText := Copy(Text, Close + 2, MaxInt);
      if PortText = '' then
        Exit(False);
    end;
  end
  else
  begin
    Colon := Pos(':', Text);
    if (Colon > 0) and (Pos(':', Copy(Text, Colon + 1, MaxInt)) = 0) then
    begin
      Host := Copy(Text, 1, Colon - 1);
      PortText := Copy(Text, Colon + 1, MaxInt);
      if PortText = '' then
        Exit(False);
    end;
  end;
  if PortText <> '' then
  begin
    Port := StrToIntDef(PortText, -1);
    if (Port < 0) or (Port > 65535) then
      Exit(False);
  end;
  Result := Host <> '';
end;

function TrimDots(const Name: string): string;
begin
  Result := Name;
  while (Result <> '') and (Result[1] = '.') do
    Delete(Result, 1, 1);
  while (Result <> '') and (Result[Length(Result)] = '.') do
    Delete(Result, Length(Result), 1);
end;

function ParseEntry(const Text: string; out Entry: TBypassEntry): Boolean;
var
  Host, Bits: string;
  Slash, Limit: Integer;
begin
  Entry := Default(TBypassEntry);
  Entry.Port := -1;
  if Text = '*' then
  begin
    Entry.Kind := EntryEverything;
    Exit(True);
  end;
  if not SplitPort(Text, Host, Entry.Port) then
    Exit(False);
  Bits := '';
  Slash := Pos('/', Host);
  if Slash > 0 then
  begin
    Bits := Copy(Host, Slash + 1, MaxInt);
    Host := Copy(Host, 1, Slash - 1);
  end;
  if Pos(':', Host) > 0 then
  begin
    Entry.Kind := EntryIpv6;
    Limit := 128;
    if not ParseIpv6(Host, Entry.Ipv6) then
      Exit(False);
  end
  else if (Host <> '') and (Host[1] in ['0'..'9']) and EndsInNumber(Host) then
  begin
    Entry.Kind := EntryIpv4;
    Limit := 32;
    if not ParseIpv4(Host, Entry.Ipv4) then
      Exit(False);
  end
  else
  begin
    if Bits <> '' then
      Exit(False);
    Entry.Kind := EntryName;
    Entry.Name := TrimDots(LowerCase(Host));
    Exit(Entry.Name <> '');
  end;
  Entry.PrefixBits := Limit;
  if Bits <> '' then
  begin
    Entry.PrefixBits := StrToIntDef(Bits, -1);
    if (Entry.PrefixBits < 0) or (Entry.PrefixBits > Limit) then
      Exit(False);
  end;
  Result := True;
end;

function Ipv4InRange(Address, Network: LongWord; PrefixBits: Integer): Boolean;
var
  Mask: LongWord;
begin
  if PrefixBits = 0 then
    Exit(True);
  Mask := LongWord($FFFFFFFF) shl (32 - PrefixBits);
  Result := (Address and Mask) = (Network and Mask);
end;

function Ipv6InRange(constref Address, Network: TIpv6Groups; PrefixBits: Integer): Boolean;
var
  Group, Bits: Integer;
  Mask: Word;
begin
  Bits := PrefixBits;
  for Group := 0 to 7 do
  begin
    if Bits <= 0 then
      Exit(True);
    if Bits >= 16 then
      Mask := $FFFF
    else
      Mask := Word($FFFF shl (16 - Bits));
    if (Address[Group] and Mask) <> (Network[Group] and Mask) then
      Exit(False);
    Dec(Bits, 16);
  end;
  Result := True;
end;

{ Host is Name or a name under it. }
function NameUnder(const Host, Name: string): Boolean;
var
  Start: Integer;
begin
  if Host = Name then
    Exit(True);
  Start := Length(Host) - Length(Name);
  Result := (Start > 1) and (Host[Start] = '.') and (Copy(Host, Start + 1, Length(Name)) = Name);
end;

function EntryMatches(constref Entry: TBypassEntry; constref Url: TUrlRecord; const HostName: string): Boolean;
begin
  if (Entry.Port >= 0) and (Entry.Port <> UrlEffectivePort(Url)) then
    Exit(False);
  case Entry.Kind of
    EntryEverything:
      Result := True;
    EntryName:
      Result := (Url.Host.Kind in [UrlHostDomain, UrlHostOpaque]) and NameUnder(HostName, Entry.Name);
    EntryIpv4:
      Result := (Url.Host.Kind = UrlHostIpv4) and Ipv4InRange(Url.Host.Ipv4, Entry.Ipv4, Entry.PrefixBits);
    EntryIpv6:
      Result := (Url.Host.Kind = UrlHostIpv6) and Ipv6InRange(Url.Host.Ipv6, Entry.Ipv6, Entry.PrefixBits);
  else
    Result := False;
  end;
end;

function ProxyBypassed(const NoProxy: string; constref Url: TUrlRecord): Boolean;
var
  Text, HostName: string;
  Entry: TBypassEntry;
begin
  HostName := TrimDots(LowerCase(Url.Host.Name));
  for Text in SplitEntries(NoProxy) do
    if ParseEntry(Text, Entry) and EntryMatches(Entry, Url, HostName) then
      Exit(True);
  Result := False;
end;

end.
