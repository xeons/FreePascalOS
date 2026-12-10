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
  What the content blocker did, for the browser's counts and its request
  logger: one event for each request judged (allowed, blocked, redirected)
  and for each cosmetic, scriptlet, HTML or response filter the engine
  applied. Whoever applies filters reports to a TBlockingEventSink (the
  content blocker's ReportEvent); a content process gathers the events of
  each page and sends them to the browser in batches, as text
  (EncodeEvents: a line an event, fields separated by tabs).
}
unit ContentBlocking.Events;

{$mode objfpc}
{$H+}

interface

uses
  SysUtils,
  ContentBlocking.RequestTypes;

type
  TBlockingEventKind = (EventRequest, EventCosmetic, EventProcedural, EventScriptlet, EventHtmlFilter,
    EventResponseModifier);

  TBlockingOutcome = (OutcomeAllowed, OutcomeBlocked, OutcomeRedirected, OutcomeModified, OutcomeApplied,
    OutcomeExcepted);

  { What decided: the filter lists, a dynamic rule, a per-site switch, a
    trusted site, or nothing. }
  TBlockingSource = (SourceNone, SourceStaticFilter, SourceDynamicRule, SourceSiteSwitch, SourceTrustedSite);

  TBlockingEvent = record
    Kind: TBlockingEventKind;
    Outcome: TBlockingOutcome;
    Source: TBlockingSource;
    RequestType: TRequestType;
    ThirdParty: Boolean;
    { The request's URL (or, for a cosmetic event, the page's). }
    Url: string;
    { The document it was made for, and the top-level page's hostname. }
    DocumentUrl: string;
    TabHostname: string;
    { The filter or rule as written ('' none). }
    Filter: string;
    { Milliseconds since the Unix epoch. }
    Time: Int64;
  end;

  TBlockingEvents = array of TBlockingEvent;

  TBlockingEventSink = class
  public
    procedure Report(constref Event: TBlockingEvent); virtual; abstract;
  end;

const
  BlockingEventKindNames: array[TBlockingEventKind] of string = ('request', 'cosmetic', 'procedural',
    'scriptlet', 'html', 'response');
  BlockingOutcomeNames: array[TBlockingOutcome] of string = ('allowed', 'blocked', 'redirected', 'modified',
    'applied', 'excepted');
  BlockingSourceNames: array[TBlockingSource] of string = ('', 'filter', 'rule', 'switch', 'trusted');

{ An event for a filter applied to the page at PageUrl (a cosmetic,
  procedural, scriptlet, HTML or response filter), stamped now. }
function AppliedFilterEvent(Kind: TBlockingEventKind; const PageUrl, Filter: string;
  Outcome: TBlockingOutcome = OutcomeApplied): TBlockingEvent;
function EncodeEvent(constref Event: TBlockingEvent): string;
function DecodeEvent(const Line: string; out Event: TBlockingEvent): Boolean;
function EncodeEvents(const Events: TBlockingEvents): string;
function DecodeEvents(const Text: string): TBlockingEvents;

implementation

uses
  DateUtils,
  ContentBlocking.Hostnames;

function AppliedFilterEvent(Kind: TBlockingEventKind; const PageUrl, Filter: string;
  Outcome: TBlockingOutcome): TBlockingEvent;
begin
  Result := Default(TBlockingEvent);
  Result.Kind := Kind;
  Result.Outcome := Outcome;
  Result.Source := SourceStaticFilter;
  Result.RequestType := RequestMainFrame;
  Result.Url := PageUrl;
  Result.DocumentUrl := PageUrl;
  Result.TabHostname := HostnameFromUrl(PageUrl);
  Result.Filter := Filter;
  Result.Time := DateTimeToUnix(Now, False) * 1000;
end;

function Escape(const Text: string): string;
var
  Index: Integer;
begin
  Result := '';
  for Index := 1 to Length(Text) do
    case Text[Index] of
      #9: Result := Result + '\t';
      #10: Result := Result + '\n';
      #13: Result := Result + '\r';
      '\': Result := Result + '\\';
    else
      Result := Result + Text[Index];
    end;
end;

function Unescape(const Text: string): string;
var
  Index: Integer;
begin
  Result := '';
  Index := 1;
  while Index <= Length(Text) do
  begin
    if (Text[Index] = '\') and (Index < Length(Text)) then
    begin
      Inc(Index);
      case Text[Index] of
        't': Result := Result + #9;
        'n': Result := Result + #10;
        'r': Result := Result + #13;
      else
        Result := Result + Text[Index];
      end;
    end
    else
      Result := Result + Text[Index];
    Inc(Index);
  end;
end;

function EncodeEvent(constref Event: TBlockingEvent): string;
begin
  Result := IntToStr(Ord(Event.Kind)) + #9 + IntToStr(Ord(Event.Outcome)) + #9 + IntToStr(Ord(Event.Source)) + #9 +
    IntToStr(Ord(Event.RequestType)) + #9 + IntToStr(Ord(Event.ThirdParty)) + #9 + IntToStr(Event.Time) + #9 +
    Escape(Event.Url) + #9 + Escape(Event.DocumentUrl) + #9 + Escape(Event.TabHostname) + #9 +
    Escape(Event.Filter);
end;

function DecodeEvent(const Line: string; out Event: TBlockingEvent): Boolean;
var
  Fields: TStringArray;
  Number: LongInt;
begin
  Event := Default(TBlockingEvent);
  Fields := Line.Split([#9]);
  if Length(Fields) < 10 then
    Exit(False);
  Number := StrToIntDef(Fields[0], -1);
  if (Number < Ord(Low(TBlockingEventKind))) or (Number > Ord(High(TBlockingEventKind))) then
    Exit(False);
  Event.Kind := TBlockingEventKind(Number);
  Number := StrToIntDef(Fields[1], -1);
  if (Number < Ord(Low(TBlockingOutcome))) or (Number > Ord(High(TBlockingOutcome))) then
    Exit(False);
  Event.Outcome := TBlockingOutcome(Number);
  Number := StrToIntDef(Fields[2], -1);
  if (Number < Ord(Low(TBlockingSource))) or (Number > Ord(High(TBlockingSource))) then
    Exit(False);
  Event.Source := TBlockingSource(Number);
  Number := StrToIntDef(Fields[3], -1);
  if (Number < Ord(Low(TRequestType))) or (Number > Ord(High(TRequestType))) then
    Exit(False);
  Event.RequestType := TRequestType(Number);
  Event.ThirdParty := Fields[4] = '1';
  Event.Time := StrToInt64Def(Fields[5], 0);
  Event.Url := Unescape(Fields[6]);
  Event.DocumentUrl := Unescape(Fields[7]);
  Event.TabHostname := Unescape(Fields[8]);
  Event.Filter := Unescape(Fields[9]);
  Result := True;
end;

function EncodeEvents(const Events: TBlockingEvents): string;
var
  Index: Integer;
begin
  Result := '';
  for Index := 0 to High(Events) do
    Result := Result + EncodeEvent(Events[Index]) + #10;
end;

function DecodeEvents(const Text: string): TBlockingEvents;
var
  Lines: TStringArray;
  Index, Count: Integer;
  Event: TBlockingEvent;
begin
  Result := nil;
  Lines := Text.Split([#10]);
  SetLength(Result, Length(Lines));
  Count := 0;
  for Index := 0 to High(Lines) do
    if DecodeEvent(Lines[Index], Event) then
    begin
      Result[Count] := Event;
      Inc(Count);
    end;
  SetLength(Result, Count);
end;

end.
