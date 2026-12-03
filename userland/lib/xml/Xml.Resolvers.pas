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
  External resources: the external DTD subset and external entities.
  The parser loads none of them unless the caller sets a resolver
  (TXmlParserOptions.Resolver), which is asked for each by kind, public
  and system identifier and the base URI the system identifier is
  relative to; it hands back the bytes (in any encoding the decoder
  reads) and the URI they came from, or refuses.

  TXmlFileResolver is a resolver for files: system identifiers that are
  paths or file: URIs, relative ones resolved against the base, and
  optionally only below a root folder, so a document cannot reach the
  rest of the file system. Nothing is ever fetched from a network.
}
unit Xml.Resolvers;

{$mode objfpc}
{$H+}

interface

uses
  Classes,
  SysUtils;

type
  TXmlResourceKind = (xrExternalSubset, xrGeneralEntity, xrParameterEntity);

  TXmlEntityResolver = function(Kind: TXmlResourceKind; const PublicId, SystemId, BaseUri: string;
    out Content: RawByteString; out ResolvedUri: string): Boolean of object;

  TXmlFileResolver = class
  private
    FRootFolder: string;
    FMaximumSize: Int64;
  public
    { RootFolder: when not '', files outside it are refused. }
    constructor Create(const RootFolder: string = '');
    function Resolve(Kind: TXmlResourceKind; const PublicId, SystemId, BaseUri: string;
      out Content: RawByteString; out ResolvedUri: string): Boolean;
    { Bytes a file may have (64 MiB unless changed). }
    property MaximumSize: Int64 read FMaximumSize write FMaximumSize;
  end;

{ Reference resolved against BaseUri (RFC 3986's merge and dot segment
  removal, for the hierarchical URIs and paths documents use). }
function ResolveXmlUri(const BaseUri, Reference: string): string;
{ A file: URI or a path as a path ('' for other schemes). }
function XmlUriToPath(const Uri: string): string;
{ A path as the base URI of a document read from it. }
function XmlPathToUri(const Path: string): string;

implementation

function HasScheme(const Uri: string): Boolean;
var
  Index: Integer;
begin
  if (Uri = '') or not (Uri[1] in ['A'..'Z', 'a'..'z']) then
    Exit(False);
  for Index := 2 to Length(Uri) do
    case Uri[Index] of
      'A'..'Z', 'a'..'z', '0'..'9', '+', '-', '.': ;
      ':': Exit(Index > 2);
    else
      Exit(False);
    end;
  Result := False;
end;

function RemoveDotSegments(const Path: string): string;
var
  Parts: TStringList;
  Output: TStringList;
  Index: Integer;
  Part: string;
  Absolute, TrailingSlash: Boolean;
begin
  Absolute := (Path <> '') and (Path[1] = '/');
  TrailingSlash := (Path <> '') and ((Path[Length(Path)] = '/') or (Copy(Path, Length(Path) - 1, 2) = '/.') or
    (Copy(Path, Length(Path) - 2, 3) = '/..'));
  Parts := TStringList.Create;
  Output := TStringList.Create;
  try
    Parts.Delimiter := '/';
    Parts.StrictDelimiter := True;
    Parts.DelimitedText := Path;
    for Index := 0 to Parts.Count - 1 do
    begin
      Part := Parts[Index];
      if (Part = '') or (Part = '.') then
        Continue;
      if Part = '..' then
      begin
        if (Output.Count > 0) and (Output[Output.Count - 1] <> '..') then
          Output.Delete(Output.Count - 1)
        else if not Absolute then
          Output.Add('..');
      end
      else
        Output.Add(Part);
    end;
    Result := '';
    for Index := 0 to Output.Count - 1 do
    begin
      if Index > 0 then
        Result := Result + '/';
      Result := Result + Output[Index];
    end;
    if Absolute then
      Result := '/' + Result;
    if TrailingSlash and (Output.Count > 0) then
      Result := Result + '/';
  finally
    Parts.Free;
    Output.Free;
  end;
end;

function ResolveXmlUri(const BaseUri, Reference: string): string;
var
  Base, Prefix, Path: string;
  Slash, Index, AuthorityEnd: Integer;
begin
  if (Reference <> '') and HasScheme(Reference) then
    Exit(Reference);
  Base := BaseUri;
  Index := Pos('#', Base);
  if Index > 0 then
    Base := Copy(Base, 1, Index - 1);
  Index := Pos('?', Base);
  if Index > 0 then
    Base := Copy(Base, 1, Index - 1);
  if Reference = '' then
    Exit(Base);
  { The scheme and authority stay; the path is merged. }
  Prefix := '';
  Path := Base;
  if HasScheme(Base) then
  begin
    Index := Pos(':', Base);
    Prefix := Copy(Base, 1, Index);
    Path := Copy(Base, Index + 1, MaxInt);
    if Copy(Path, 1, 2) = '//' then
    begin
      AuthorityEnd := 3;
      while (AuthorityEnd <= Length(Path)) and (Path[AuthorityEnd] <> '/') do
        Inc(AuthorityEnd);
      Prefix := Prefix + Copy(Path, 1, AuthorityEnd - 1);
      Path := Copy(Path, AuthorityEnd, MaxInt);
    end;
  end;
  if Copy(Reference, 1, 2) = '//' then
    Exit(Copy(Prefix, 1, Pos(':', Prefix)) + Reference);
  if Reference[1] = '/' then
    Exit(Prefix + RemoveDotSegments(Reference));
  Slash := 0;
  for Index := Length(Path) downto 1 do
    if Path[Index] = '/' then
    begin
      Slash := Index;
      Break;
    end;
  Result := Prefix + RemoveDotSegments(Copy(Path, 1, Slash) + Reference);
end;

function XmlUriToPath(const Uri: string): string;
begin
  if Copy(LowerCase(Uri), 1, 7) = 'file://' then
  begin
    Result := Copy(Uri, 8, MaxInt);
    if (Result <> '') and (Result[1] <> '/') then
      Result := '/' + Copy(Result, Pos('/', Result) + 1, MaxInt);
  end
  else if Copy(LowerCase(Uri), 1, 5) = 'file:' then
    Result := Copy(Uri, 6, MaxInt)
  else if HasScheme(Uri) then
    Result := ''
  else
    Result := Uri;
end;

function XmlPathToUri(const Path: string): string;
begin
  Result := Path;
end;

constructor TXmlFileResolver.Create(const RootFolder: string);
begin
  inherited Create;
  if RootFolder <> '' then
    FRootFolder := IncludeTrailingPathDelimiter(ExpandFileName(RootFolder));
  FMaximumSize := 64 * 1024 * 1024;
end;

function TXmlFileResolver.Resolve(Kind: TXmlResourceKind; const PublicId, SystemId, BaseUri: string;
  out Content: RawByteString; out ResolvedUri: string): Boolean;
var
  Path: string;
  Stream: TFileStream;
begin
  Content := '';
  ResolvedUri := ResolveXmlUri(BaseUri, SystemId);
  Path := XmlUriToPath(ResolvedUri);
  if Path = '' then
    Exit(False);
  Path := ExpandFileName(Path);
  if (FRootFolder <> '') and (Copy(Path, 1, Length(FRootFolder)) <> FRootFolder) then
    Exit(False);
  if not FileExists(Path) then
    Exit(False);
  try
    Stream := TFileStream.Create(Path, fmOpenRead or fmShareDenyNone);
    try
      if Stream.Size > FMaximumSize then
        Exit(False);
      SetLength(Content, Stream.Size);
      if Stream.Size > 0 then
        Stream.ReadBuffer(Content[1], Stream.Size);
    finally
      Stream.Free;
    end;
  except
    on EStreamError do
      Exit(False);
  end;
  Result := True;
end;

end.
