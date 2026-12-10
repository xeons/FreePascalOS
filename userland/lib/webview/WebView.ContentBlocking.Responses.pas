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

  Translated from uBlock Origin (https://github.com/gorhill/uBlock),
  Copyright (C) 2014-present Raymond Hill, under the GNU General Public
  License version 3 (traffic.js: onHeadersReceived, injectCSP,
  textResponseFilterer; httpheader-filtering.js).
}

{
  What the content blocker does to a response once its headers are in:

  - "$csp=" and "$permissions=": a document (or frame) gets a
    Content-Security-Policy / Permissions-Policy header with the values
    of the filters that apply.
  - "##^responseheader(name)": the header is removed (only the names uBO
    allows: location, refresh, report-to, set-cookie).
  - A body filter, when "$replace=" filters apply or the document has
    HTML filters: the body is gathered and changed at its end.
}
unit WebView.ContentBlocking.Responses;

{$mode objfpc}
{$H+}

interface

uses
  SysUtils,
  Http.HeaderFields,
  Web.Fetch.BlockingHook,
  ContentBlocking.Resources,
  ContentBlocking.CosmeticMatcher,
  ContentBlocking.Modifiers,
  ContentBlocking.Events,
  WebView.HtmlFilters;

type
  TBlockingBodyFilter = class(TResponseBodyFilter)
  private
    FReplacements: array of TRegexReplacement;
    FHtmlSelectors: array of string;
    FCharset: string;
    FPageUrl: string;
    FSink: TBlockingEventSink;
    procedure HtmlFilterApplied(const Selector: string);
  public
    procedure AddReplacement(constref Replacement: TRegexReplacement);
    procedure AddHtmlSelector(const Selector: string);
    property Charset: string read FCharset write FCharset;
    { The document's address, for the events of HTML filters. }
    property PageUrl: string read FPageUrl write FPageUrl;
    { Told of each HTML filter that removed something (on the page
      thread, in Finish; not owned). }
    property Sink: TBlockingEventSink read FSink write FSink;
    function Finish: string; override;
    function HasWork: Boolean;
    function HasHtmlSelectors: Boolean;
  end;

{ Adds a header carrying Values joined by ", " (none: nothing). }
procedure AddPolicyHeader(Headers: THttpHeaders; const Name: string; const Values: TCosmeticStringList);
{ Removes the headers "##^responseheader()" names; True when one went. }
function RemoveFilteredHeaders(Headers: THttpHeaders; const Names: TCosmeticStrings): Boolean;
{ The MIME type and charset of a Content-Type value. }
procedure SplitContentType(const Value: string; out MimeType, Charset: string);
{ Whether a body of this type is text "$replace=" may change. }
function IsFilterableText(const MimeType: string): Boolean;

implementation

procedure TBlockingBodyFilter.AddReplacement(constref Replacement: TRegexReplacement);
begin
  SetLength(FReplacements, Length(FReplacements) + 1);
  FReplacements[High(FReplacements)] := Replacement;
end;

procedure TBlockingBodyFilter.AddHtmlSelector(const Selector: string);
begin
  SetLength(FHtmlSelectors, Length(FHtmlSelectors) + 1);
  FHtmlSelectors[High(FHtmlSelectors)] := Selector;
end;

procedure TBlockingBodyFilter.HtmlFilterApplied(const Selector: string);
begin
  if FSink <> nil then
    FSink.Report(AppliedFilterEvent(EventHtmlFilter, FPageUrl, '##^' + Selector));
end;

function TBlockingBodyFilter.HasWork: Boolean;
begin
  Result := (Length(FReplacements) > 0) or (Length(FHtmlSelectors) > 0);
end;

function TBlockingBodyFilter.HasHtmlSelectors: Boolean;
begin
  Result := Length(FHtmlSelectors) > 0;
end;

function TBlockingBodyFilter.Finish: string;
var
  Index: Integer;
begin
  Result := TakeBody;
  for Index := 0 to High(FReplacements) do
    Result := ApplyRegexReplacement(Result, FReplacements[Index]);
  { The header said UTF-8 when HTML filters were to run: always the
    serialization then. }
  if Length(FHtmlSelectors) > 0 then
    Result := FilterHtmlDocument(Result, FHtmlSelectors, FCharset, True, @HtmlFilterApplied);
end;

procedure AddPolicyHeader(Headers: THttpHeaders; const Name: string; const Values: TCosmeticStringList);
var
  Joined: string;
  Index: Integer;
begin
  if Length(Values) = 0 then
    Exit;
  Joined := '';
  for Index := 0 to High(Values) do
  begin
    if Joined <> '' then
      Joined := Joined + ', ';
    Joined := Joined + Values[Index];
  end;
  Headers.Add(Name, Joined);
end;

function IsRemovableHeader(const Name: string): Boolean;
begin
  Result := (Name = 'location') or (Name = 'refresh') or (Name = 'report-to') or (Name = 'set-cookie');
end;

function RemoveFilteredHeaders(Headers: THttpHeaders; const Names: TCosmeticStrings): Boolean;
var
  Index: Integer;
  Name: string;
begin
  Result := False;
  for Index := 0 to High(Names) do
  begin
    Name := LowerCase(Trim(Names[Index]));
    if IsRemovableHeader(Name) and Headers.Has(Name) then
    begin
      Headers.Remove(Name);
      Result := True;
    end;
  end;
end;

procedure SplitContentType(const Value: string; out MimeType, Charset: string);
var
  Semicolon, Found: Integer;
  Rest: string;
begin
  Semicolon := Pos(';', Value);
  if Semicolon = 0 then
    Semicolon := Length(Value) + 1;
  MimeType := LowerCase(Trim(Copy(Value, 1, Semicolon - 1)));
  Charset := '';
  Rest := LowerCase(Copy(Value, Semicolon + 1, MaxInt));
  Found := Pos('charset=', Rest);
  if Found > 0 then
  begin
    Charset := Trim(Copy(Rest, Found + 8, MaxInt));
    Found := Pos(';', Charset);
    if Found > 0 then
      SetLength(Charset, Found - 1);
    Charset := Trim(StringReplace(Charset, '"', '', [rfReplaceAll]));
  end;
end;

function IsFilterableText(const MimeType: string): Boolean;
begin
  Result := (Copy(MimeType, 1, 5) = 'text/') or (Pos('json', MimeType) > 0) or (Pos('javascript', MimeType) > 0) or
    (Pos('xml', MimeType) > 0) or (MimeType = 'application/x-mpegurl') or
    (MimeType = 'application/vnd.apple.mpegurl') or (MimeType = 'application/dash+xml') or (MimeType = '');
end;

end.
