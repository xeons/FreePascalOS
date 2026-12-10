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
  What the matcher knows of a request: its URL (and that URL in lower
  case, where patterns are matched), the hostnames, domains and entities
  of the request and of the document making it, whether it is third
  party, its type and method; and, worked out once per request, the
  URL's tokens and the hashes of each hostname's parent domains.
}
unit ContentBlocking.RequestDetails;

{$mode objfpc}
{$H+}
{$R-}{$Q-}
{$modeswitch advancedrecords}

interface

uses
  ContentBlocking.RequestTypes;

const
  MaximumTokenizedLength = 2048;
  MaximumSuffixes = 16;

type
  TUrlToken = record
    Hash: LongWord;
    { 0-based place in the URL. }
    Position: Integer;
  end;

  TSuffixHashes = record
    Count: Integer;
    Hashes: array[0..MaximumSuffixes - 1] of QWord;
    { Where each suffix starts in its hostname (1-based). }
    Starts: array[0..MaximumSuffixes - 1] of Integer;
  end;

  TRequestDetails = record
    Url: string;
    LowerUrl: string;
    RequestType: TRequestType;
    MethodBit: LongWord;
    Hostname, Domain, Entity: string;
    DocumentHostname, DocumentDomain, DocumentEntity: string;
    ThirdParty: Boolean;
    { Where the hostname lies in the URL (0-based start and end), -1
      when it has none. }
    HostStart, HostEnd: Integer;
    Tokens: array of TUrlToken;
    TokenCount: Integer;
    HostSuffixes, EntitySuffixes: TSuffixHashes;
    DocumentSuffixes, DocumentEntitySuffixes: TSuffixHashes;
    { The sites above belong to Hostname and DocumentHostname (start
      from Default(TRequestDetails)). }
    FPrepared: Boolean;
    { Prepares everything from the URL, the document's URL ('' or
      about:blank for none: every request is then third-party), the type
      and the method. }
    procedure Prepare(const AUrl, DocumentUrl: string; AType: TRequestType; const Method: string);
    { The same with the document's hostname known. }
    procedure PrepareForHostname(const AUrl, ADocumentHostname: string; AType: TRequestType; const Method: string);
  end;

procedure ComputeSuffixHashes(const Hostname: string; out Suffixes: TSuffixHashes);

implementation

uses
  ContentBlocking.Hashing,
  ContentBlocking.Hostnames,
  ContentBlocking.NetworkFilters;

procedure ComputeSuffixHashes(const Hostname: string; out Suffixes: TSuffixHashes);
var
  Index: Integer;
begin
  Suffixes.Count := 0;
  if Hostname = '' then
    Exit;
  Index := 1;
  while (Index <= Length(Hostname)) and (Suffixes.Count < MaximumSuffixes) do
  begin
    Suffixes.Hashes[Suffixes.Count] := HashBytes64(@Hostname[Index], Length(Hostname) - Index + 1);
    Suffixes.Starts[Suffixes.Count] := Index;
    Inc(Suffixes.Count);
    while (Index <= Length(Hostname)) and (Hostname[Index] <> '.') do
      Inc(Index);
    Inc(Index);
  end;
end;

procedure Tokenize(var Details: TRequestDetails);
var
  Url: PChar;
  Count, Index, Start: Integer;
begin
  Url := PChar(Details.LowerUrl);
  Count := Length(Details.LowerUrl);
  if Count > MaximumTokenizedLength then
    Count := MaximumTokenizedLength;
  Details.TokenCount := 0;
  if Length(Details.Tokens) < 64 then
    SetLength(Details.Tokens, 64);
  Index := 0;
  while Index < Count do
  begin
    if TokenCharValues[Ord(Url[Index])] = 0 then
    begin
      Inc(Index);
      Continue;
    end;
    Start := Index;
    while (Index < Count) and (TokenCharValues[Ord(Url[Index])] <> 0) do
      Inc(Index);
    if Details.TokenCount = Length(Details.Tokens) then
      SetLength(Details.Tokens, Details.TokenCount * 2);
    Details.Tokens[Details.TokenCount].Hash := TokenHashOf(@Url[Start], Index - Start);
    Details.Tokens[Details.TokenCount].Position := Start;
    Inc(Details.TokenCount);
  end;
end;

procedure TRequestDetails.PrepareForHostname(const AUrl, ADocumentHostname: string; AType: TRequestType;
  const Method: string);
var
  Start, Count: Integer;
  PreviousHostname: string;
begin
  PreviousHostname := Hostname;
  Url := AUrl;
  LowerUrl := LowerAscii(AUrl);
  RequestType := AType;
  MethodBit := MethodBitOfRequest(Method);
  LocateHostname(LowerUrl, Start, Count);
  if Start > 0 then
  begin
    HostStart := Start - 1;
    HostEnd := Start - 1 + Count;
    Hostname := Copy(LowerUrl, Start, Count);
    if (Hostname <> '') and (Hostname[Length(Hostname)] = '.') then
      SetLength(Hostname, Length(Hostname) - 1);
  end
  else
  begin
    HostStart := -1;
    HostEnd := -1;
    Hostname := '';
  end;
  { The sites of the last request and document are kept: a page's
    requests share them and finding them costs most of preparing. }
  if not FPrepared or (Hostname <> PreviousHostname) then
  begin
    Domain := DomainOfHostname(Hostname);
    Entity := EntityOfHostname(Hostname, Domain);
    ComputeSuffixHashes(Hostname, HostSuffixes);
    ComputeSuffixHashes(Entity, EntitySuffixes);
  end;
  { No document hostname (about:blank, a request from nowhere): every
    request is third-party to it, as in uBO. A top-level document load
    passes its own URL as the document's. }
  if not FPrepared or (DocumentHostname <> ADocumentHostname) then
  begin
    DocumentHostname := ADocumentHostname;
    DocumentDomain := DomainOfHostname(DocumentHostname);
    DocumentEntity := EntityOfHostname(DocumentHostname, DocumentDomain);
    ComputeSuffixHashes(DocumentHostname, DocumentSuffixes);
    ComputeSuffixHashes(DocumentEntity, DocumentEntitySuffixes);
  end;
  FPrepared := True;
  ThirdParty := IsThirdParty(Hostname, Domain, DocumentHostname, DocumentDomain);
  Tokenize(Self);
end;

procedure TRequestDetails.Prepare(const AUrl, DocumentUrl: string; AType: TRequestType; const Method: string);
begin
  PrepareForHostname(AUrl, HostnameFromUrl(DocumentUrl), AType, Method);
end;

end.
