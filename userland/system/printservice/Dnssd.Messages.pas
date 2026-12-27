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
  DNS-SD over multicast DNS (RFC 6763, RFC 6762) for finding printers
  and scanners: the queries and what the answers say, without sockets
  (Dnssd.Browser sends them; print-test checks this unit).

  A browse asks PTR records of service types (_ipp._tcp.local and
  _ipps._tcp.local for printers, _uscan._tcp.local and _uscans._tcp.local
  for eSCL scanners), each question with the unicast-response bit. The
  answers name instances ("Office Printer._ipp._tcp.local"); an
  instance's SRV record gives its host and port, its TXT record the
  resource path (rp for IPP, rs for eSCL) and the model (ty), the
  host's A and AAAA records its addresses. Responders put them all in
  one answer as a rule; those missing are asked for (SRV and TXT of the
  instance, A of the host).
}
unit Dnssd.Messages;

{$mode objfpc}{$H+}

interface

uses
  SysUtils;

const
  MulticastDnsPort = 5353;
  MulticastDnsGroup = '224.0.0.251';
  DnssdTypeA = 1;
  DnssdTypePtr = 12;
  DnssdTypeTxt = 16;
  DnssdTypeAaaa = 28;
  DnssdTypeSrv = 33;
  DnssdClassInternet = 1;
  { The question's top bit: answer by unicast (RFC 6762 5.4); the
    record's: the cache flush bit. }
  DnssdUnicastResponse = $8000;

  PrinterServiceTypes: array[0..1] of string = ('_ipp._tcp.local', '_ipps._tcp.local');
  ScannerServiceTypes: array[0..1] of string = ('_uscan._tcp.local', '_uscans._tcp.local');

type
  TDnssdRecord = record
    Name: string;
    RecordType: Word;
    { PTR: the instance; SRV: the host. }
    Target: string;
    Port: Word;
    { TXT: "key=value" strings. }
    Texts: TStringArray;
    { A, AAAA: dotted or colon text. }
    Address: string;
  end;

  TDnssdRecords = array of TDnssdRecord;

  TDiscoveredService = record
    { "Office Printer._ipp._tcp.local" and its parts. }
    Instance: string;
    InstanceLabel: string;
    ServiceType: string;
    Host: string;
    Port: Word;
    Texts: TStringArray;
    Addresses: TStringArray;
    HasSrv: Boolean;
    HasTxt: Boolean;
  end;

  TDiscoveredServices = array of TDiscoveredService;

{ PTR questions for each service type. }
function BuildBrowseQuery(Id: Word; const ServiceTypes: array of string): TBytes;
{ Questions of RecordType for each name. }
function BuildRecordQuery(Id: Word; const Names: array of string; RecordType: Word): TBytes;
{ The answer, authority and additional records of a response; False if
  it is not a well formed response. }
function ParseDnssdResponse(const Data: TBytes; out Records: TDnssdRecords): Boolean;
{ Adds what Records say to Services (instances of ServiceTypes only). }
procedure MergeDnssdRecords(const Records: TDnssdRecords; const ServiceTypes: array of string;
  var Services: TDiscoveredServices);
{ A TXT value ('' if absent). }
function TextValue(const Service: TDiscoveredService; const Key: string): string;
{ ipp[s]://address:port/rp or http[s]://address:port/rs; '' while the
  host's address or port is not known. }
function ServiceUri(const Service: TDiscoveredService): string;
{ The instance's first label, its escapes undone ("\032" a space). }
function InstanceLabelOf(const Instance: string): string;
{ "name<TAB>uri<TAB>model" for each service, those with no URI yet as
  "name<TAB>(no address)<TAB>model". }
function DiscoveredLines(const Services: TDiscoveredServices): TStringArray;

implementation

function SameName(const First, Second: string): Boolean;
begin
  Result := SameText(First, Second);
end;

procedure AppendWord(var Data: TBytes; Value: Word);
var
  At: Integer;
begin
  At := Length(Data);
  SetLength(Data, At + 2);
  Data[At] := Byte(Value shr 8);
  Data[At + 1] := Byte(Value);
end;

{ A name's labels (no compression); "\." in a label is a dot. }
procedure AppendName(var Data: TBytes; const Name: string);
var
  Index, Start, At: Integer;
  Part: string;
begin
  Index := 1;
  while Index <= Length(Name) do
  begin
    Part := '';
    Start := Index;
    while (Index <= Length(Name)) and (Name[Index] <> '.') do
    begin
      if (Name[Index] = '\') and (Index < Length(Name)) then
        Inc(Index);
      Part := Part + Name[Index];
      Inc(Index);
    end;
    Inc(Index);
    if (Part = '') or (Length(Part) > 63) then
    begin
      if Start <= Length(Name) then
        Continue;
      Break;
    end;
    At := Length(Data);
    SetLength(Data, At + 1 + Length(Part));
    Data[At] := Length(Part);
    Move(Part[1], Data[At + 1], Length(Part));
  end;
  At := Length(Data);
  SetLength(Data, At + 1);
  Data[At] := 0;
end;

function BuildRecordQuery(Id: Word; const Names: array of string; RecordType: Word): TBytes;
var
  Name: string;
begin
  Result := nil;
  AppendWord(Result, Id);
  AppendWord(Result, 0);
  AppendWord(Result, Length(Names));
  AppendWord(Result, 0);
  AppendWord(Result, 0);
  AppendWord(Result, 0);
  for Name in Names do
  begin
    AppendName(Result, Name);
    AppendWord(Result, RecordType);
    AppendWord(Result, DnssdClassInternet or DnssdUnicastResponse);
  end;
end;

function BuildBrowseQuery(Id: Word; const ServiceTypes: array of string): TBytes;
begin
  Result := BuildRecordQuery(Id, ServiceTypes, DnssdTypePtr);
end;

function ReadWord(const Data: TBytes; At: Integer): Word;
begin
  Result := (Word(Data[At]) shl 8) or Data[At + 1];
end;

{ A label's text with dots and backslashes escaped, as names are written. }
function EscapedLabel(const Data: TBytes; At, Count: Integer): string;
var
  Index: Integer;
  Character: Char;
begin
  Result := '';
  for Index := At to At + Count - 1 do
  begin
    Character := Char(Data[Index]);
    if (Character = '.') or (Character = '\') then
      Result := Result + '\';
    Result := Result + Character;
  end;
end;

{ A name at Position (compression followed, at most 32 pointers);
  Position moves past it where it is written. }
function ReadName(const Data: TBytes; var Position: Integer; out Name: string): Boolean;
var
  At, Count, Jumps: Integer;
  Jumped: Boolean;
begin
  Name := '';
  Result := False;
  At := Position;
  Jumped := False;
  Jumps := 0;
  while True do
  begin
    if At >= Length(Data) then
      Exit;
    Count := Data[At];
    if Count = 0 then
    begin
      if not Jumped then
        Position := At + 1;
      Break;
    end;
    if (Count and $C0) = $C0 then
    begin
      if At + 1 >= Length(Data) then
        Exit;
      if not Jumped then
        Position := At + 2;
      Jumped := True;
      Inc(Jumps);
      if Jumps > 32 then
        Exit;
      At := ((Count and $3F) shl 8) or Data[At + 1];
      Continue;
    end;
    if (Count and $C0) <> 0 then
      Exit;
    if At + 1 + Count > Length(Data) then
      Exit;
    if Name <> '' then
      Name := Name + '.';
    Name := Name + EscapedLabel(Data, At + 1, Count);
    At := At + 1 + Count;
  end;
  Result := True;
end;

function Ipv6Text(const Data: TBytes; At: Integer): string;
var
  Index: Integer;
begin
  Result := '';
  for Index := 0 to 7 do
  begin
    if Index > 0 then
      Result := Result + ':';
    Result := Result + LowerCase(IntToHex(ReadWord(Data, At + 2 * Index), 1));
  end;
end;

function ParseDnssdResponse(const Data: TBytes; out Records: TDnssdRecords): Boolean;
var
  Position, Index, Total, DataStart, DataLength, TextAt, Count: Integer;
  Questions: Word;
  Entry: TDnssdRecord;
  Skipped: string;
begin
  Records := nil;
  Result := False;
  if Length(Data) < 12 then
    Exit;
  { A response (QR set), any opcode 0. }
  if (Data[2] and $F8) <> $80 then
    Exit;
  Questions := ReadWord(Data, 4);
  Total := ReadWord(Data, 6) + ReadWord(Data, 8) + ReadWord(Data, 10);
  Position := 12;
  for Index := 1 to Questions do
  begin
    if not ReadName(Data, Position, Skipped) or (Position + 4 > Length(Data)) then
      Exit;
    Inc(Position, 4);
  end;
  for Index := 1 to Total do
  begin
    Entry := Default(TDnssdRecord);
    if not ReadName(Data, Position, Entry.Name) or (Position + 10 > Length(Data)) then
      Exit;
    Entry.RecordType := ReadWord(Data, Position);
    DataLength := ReadWord(Data, Position + 8);
    DataStart := Position + 10;
    if DataStart + DataLength > Length(Data) then
      Exit;
    Position := DataStart + DataLength;
    case Entry.RecordType of
      DnssdTypePtr:
        begin
          TextAt := DataStart;
          if not ReadName(Data, TextAt, Entry.Target) then
            Exit;
        end;
      DnssdTypeSrv:
        begin
          if DataLength < 7 then
            Exit;
          Entry.Port := ReadWord(Data, DataStart + 4);
          TextAt := DataStart + 6;
          if not ReadName(Data, TextAt, Entry.Target) then
            Exit;
        end;
      DnssdTypeTxt:
        begin
          TextAt := DataStart;
          while TextAt < DataStart + DataLength do
          begin
            Count := Data[TextAt];
            if TextAt + 1 + Count > DataStart + DataLength then
              Exit;
            if Count > 0 then
            begin
              SetLength(Entry.Texts, Length(Entry.Texts) + 1);
              SetLength(Entry.Texts[High(Entry.Texts)], Count);
              Move(Data[TextAt + 1], Entry.Texts[High(Entry.Texts)][1], Count);
            end;
            Inc(TextAt, 1 + Count);
          end;
        end;
      DnssdTypeA:
        begin
          if DataLength <> 4 then
            Continue;
          Entry.Address := Format('%d.%d.%d.%d', [Data[DataStart], Data[DataStart + 1], Data[DataStart + 2],
            Data[DataStart + 3]]);
        end;
      DnssdTypeAaaa:
        begin
          if DataLength <> 16 then
            Continue;
          Entry.Address := Ipv6Text(Data, DataStart);
        end;
    else
      Continue;
    end;
    SetLength(Records, Length(Records) + 1);
    Records[High(Records)] := Entry;
  end;
  Result := True;
end;

function InstanceLabelOf(const Instance: string): string;
var
  Index: Integer;
  Code: Integer;
begin
  Result := '';
  Index := 1;
  while (Index <= Length(Instance)) and (Instance[Index] <> '.') do
  begin
    if (Instance[Index] = '\') and (Index < Length(Instance)) then
    begin
      Inc(Index);
      if (Index + 2 <= Length(Instance)) and (Instance[Index] in ['0'..'9']) and
         TryStrToInt(Copy(Instance, Index, 3), Code) and (Code < 256) then
      begin
        Result := Result + Char(Code);
        Inc(Index, 3);
        Continue;
      end;
    end;
    Result := Result + Instance[Index];
    Inc(Index);
  end;
end;

{ The service type an instance name ends with ('' none of them). }
function TypeOf(const Name: string; const ServiceTypes: array of string): string;
var
  ServiceType: string;
begin
  Result := '';
  for ServiceType in ServiceTypes do
    if (Length(Name) > Length(ServiceType) + 1) and
       SameName(Copy(Name, Length(Name) - Length(ServiceType) + 1, MaxInt), ServiceType) and
       (Name[Length(Name) - Length(ServiceType)] = '.') then
      Exit(ServiceType);
end;

function FindService(const Services: TDiscoveredServices; const Instance: string): Integer;
var
  Index: Integer;
begin
  for Index := 0 to High(Services) do
    if SameName(Services[Index].Instance, Instance) then
      Exit(Index);
  Result := -1;
end;

function AddInstance(var Services: TDiscoveredServices; const Instance, ServiceType: string): Integer;
begin
  Result := FindService(Services, Instance);
  if Result >= 0 then
    Exit;
  SetLength(Services, Length(Services) + 1);
  Result := High(Services);
  Services[Result] := Default(TDiscoveredService);
  Services[Result].Instance := Instance;
  Services[Result].InstanceLabel := InstanceLabelOf(Instance);
  Services[Result].ServiceType := ServiceType;
end;

procedure AddAddress(var Service: TDiscoveredService; const Address: string);
var
  Known: string;
begin
  for Known in Service.Addresses do
    if Known = Address then
      Exit;
  SetLength(Service.Addresses, Length(Service.Addresses) + 1);
  Service.Addresses[High(Service.Addresses)] := Address;
end;

procedure MergeDnssdRecords(const Records: TDnssdRecords; const ServiceTypes: array of string;
  var Services: TDiscoveredServices);
var
  Index, Found: Integer;
  ServiceType: string;
  Entry: TDnssdRecord;
begin
  { Instances first, then what is known of them, then the hosts. }
  for Entry in Records do
    if Entry.RecordType = DnssdTypePtr then
    begin
      ServiceType := TypeOf(Entry.Target, ServiceTypes);
      if (ServiceType <> '') and SameName(Entry.Name, ServiceType) then
        AddInstance(Services, Entry.Target, ServiceType);
    end;
  for Entry in Records do
  begin
    Found := FindService(Services, Entry.Name);
    if Found < 0 then
      Continue;
    case Entry.RecordType of
      DnssdTypeSrv:
        begin
          Services[Found].Host := Entry.Target;
          Services[Found].Port := Entry.Port;
          Services[Found].HasSrv := True;
        end;
      DnssdTypeTxt:
        begin
          Services[Found].Texts := Copy(Entry.Texts);
          Services[Found].HasTxt := True;
        end;
    end;
  end;
  for Entry in Records do
    if Entry.RecordType in [DnssdTypeA, DnssdTypeAaaa] then
      for Index := 0 to High(Services) do
        if SameName(Services[Index].Host, Entry.Name) then
          AddAddress(Services[Index], Entry.Address);
end;

function TextValue(const Service: TDiscoveredService; const Key: string): string;
var
  Item: string;
  Equals: Integer;
begin
  Result := '';
  for Item in Service.Texts do
  begin
    Equals := Pos('=', Item);
    if (Equals > 0) and SameText(Copy(Item, 1, Equals - 1), Key) then
      Exit(Copy(Item, Equals + 1, MaxInt));
  end;
end;

function ServiceUri(const Service: TDiscoveredService): string;
var
  Address, Scheme, Path: string;
  Index: Integer;
begin
  Result := '';
  if (Length(Service.Addresses) = 0) or (Service.Port = 0) then
    Exit;
  { An IPv4 address if there is one (link-local IPv6 needs a zone). }
  Address := Service.Addresses[0];
  for Index := 0 to High(Service.Addresses) do
    if Pos(':', Service.Addresses[Index]) = 0 then
    begin
      Address := Service.Addresses[Index];
      Break;
    end;
  if Pos(':', Address) > 0 then
    Address := '[' + Address + ']';
  if SameText(Service.ServiceType, '_ipp._tcp.local') then
  begin
    Scheme := 'ipp';
    Path := TextValue(Service, 'rp');
    if Path = '' then
      Path := 'ipp/print';
  end
  else if SameText(Service.ServiceType, '_ipps._tcp.local') then
  begin
    Scheme := 'ipps';
    Path := TextValue(Service, 'rp');
    if Path = '' then
      Path := 'ipp/print';
  end
  else
  begin
    if SameText(Service.ServiceType, '_uscans._tcp.local') then
      Scheme := 'https'
    else
      Scheme := 'http';
    Path := TextValue(Service, 'rs');
    if Path = '' then
      Path := 'eSCL';
  end;
  if (Path <> '') and (Path[1] = '/') then
    Delete(Path, 1, 1);
  Result := Format('%s://%s:%d/%s', [Scheme, Address, Service.Port, Path]);
end;

function DiscoveredLines(const Services: TDiscoveredServices): TStringArray;
var
  Index: Integer;
  Uri: string;
begin
  Result := nil;
  SetLength(Result, Length(Services));
  for Index := 0 to High(Services) do
  begin
    Uri := ServiceUri(Services[Index]);
    if Uri = '' then
      Uri := '(no address)';
    Result[Index] := Services[Index].InstanceLabel + #9 + Uri + #9 + TextValue(Services[Index], 'ty');
  end;
end;

end.
