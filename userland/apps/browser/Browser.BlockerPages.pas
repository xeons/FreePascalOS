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
  What the content blocker did on each page a tab shows, as the toolbar
  button and its pop-up tell it (uBO's page store): requests blocked and
  allowed, the domains the page connected to (with their counts), and
  the page's last events for the request logger. A new page (a
  navigation starting) starts the counts again.
}
unit Browser.BlockerPages;

{$mode objfpc}
{$H+}

interface

uses
  SysUtils,
  Classes,
  ContentBlocking.Events;

const
  { The events a page keeps for the logger. }
  PageEventLimit = 2000;

type
  TDomainCount = record
    Hostname: string;
    Allowed, Blocked: Integer;
  end;

  TBlockerPageStats = class
  private
    FOwner: TObject;
    FBlocked, FAllowed: Integer;
    FDomains: array of TDomainCount;
    FEvents: TBlockingEvents;
    FEventCount: Integer;
    procedure CountDomain(const Hostname: string; WasBlocked: Boolean);
  public
    constructor Create(Owner: TObject);
    procedure Reset;
    procedure Take(constref Event: TBlockingEvent);
    function DomainCount: Integer;
    function Domain(Index: Integer): TDomainCount;
    { The hostnames the page connected to, as the pop-up lists them. }
    function Hostnames: TStringArray;
    function EventCount: Integer;
    function Event(Index: Integer): TBlockingEvent;
    property Owner: TObject read FOwner;
    property Blocked: Integer read FBlocked;
    property Allowed: Integer read FAllowed;
  end;

  TBlockerPages = class
  private
    FPages: TList;
  public
    constructor Create;
    destructor Destroy; override;
    { The page stats of Owner (a web view), made when first asked. }
    function Find(Owner: TObject; MakeIt: Boolean): TBlockerPageStats;
    procedure Remove(Owner: TObject);
  end;

implementation

uses
  ContentBlocking.Hostnames;

constructor TBlockerPageStats.Create(Owner: TObject);
begin
  inherited Create;
  FOwner := Owner;
end;

procedure TBlockerPageStats.Reset;
begin
  FBlocked := 0;
  FAllowed := 0;
  FDomains := nil;
  FEvents := nil;
  FEventCount := 0;
end;

procedure TBlockerPageStats.CountDomain(const Hostname: string; WasBlocked: Boolean);
var
  Index: Integer;
begin
  if Hostname = '' then
    Exit;
  for Index := 0 to High(FDomains) do
    if FDomains[Index].Hostname = Hostname then
    begin
      if WasBlocked then
        Inc(FDomains[Index].Blocked)
      else
        Inc(FDomains[Index].Allowed);
      Exit;
    end;
  Index := Length(FDomains);
  SetLength(FDomains, Index + 1);
  FDomains[Index].Hostname := Hostname;
  FDomains[Index].Allowed := Ord(not WasBlocked);
  FDomains[Index].Blocked := Ord(WasBlocked);
end;

procedure TBlockerPageStats.Take(constref Event: TBlockingEvent);
var
  WasBlocked: Boolean;
begin
  if Event.Kind = EventRequest then
  begin
    WasBlocked := Event.Outcome = OutcomeBlocked;
    if WasBlocked then
      Inc(FBlocked)
    else
      Inc(FAllowed);
    CountDomain(HostnameFromUrl(Event.Url), WasBlocked);
  end;
  if FEventCount = PageEventLimit then
  begin
    { The oldest half goes. }
    FEvents := Copy(FEvents, PageEventLimit div 2, PageEventLimit - PageEventLimit div 2);
    FEventCount := Length(FEvents);
  end;
  if FEventCount = Length(FEvents) then
    SetLength(FEvents, FEventCount * 2 + 32);
  FEvents[FEventCount] := Event;
  Inc(FEventCount);
end;

function TBlockerPageStats.DomainCount: Integer;
begin
  Result := Length(FDomains);
end;

function TBlockerPageStats.Domain(Index: Integer): TDomainCount;
begin
  Result := FDomains[Index];
end;

function TBlockerPageStats.Hostnames: TStringArray;
var
  Index: Integer;
begin
  Result := nil;
  SetLength(Result, Length(FDomains));
  for Index := 0 to High(FDomains) do
    Result[Index] := FDomains[Index].Hostname;
end;

function TBlockerPageStats.EventCount: Integer;
begin
  Result := FEventCount;
end;

function TBlockerPageStats.Event(Index: Integer): TBlockingEvent;
begin
  Result := FEvents[Index];
end;

constructor TBlockerPages.Create;
begin
  inherited Create;
  FPages := TList.Create;
end;

destructor TBlockerPages.Destroy;
var
  Index: Integer;
begin
  for Index := 0 to FPages.Count - 1 do
    TBlockerPageStats(FPages[Index]).Free;
  FPages.Free;
  inherited Destroy;
end;

function TBlockerPages.Find(Owner: TObject; MakeIt: Boolean): TBlockerPageStats;
var
  Index: Integer;
begin
  for Index := 0 to FPages.Count - 1 do
    if TBlockerPageStats(FPages[Index]).Owner = Owner then
      Exit(TBlockerPageStats(FPages[Index]));
  Result := nil;
  if MakeIt then
  begin
    Result := TBlockerPageStats.Create(Owner);
    FPages.Add(Result);
  end;
end;

procedure TBlockerPages.Remove(Owner: TObject);
var
  Stats: TBlockerPageStats;
begin
  Stats := Find(Owner, False);
  if Stats <> nil then
  begin
    FPages.Remove(Stats);
    Stats.Free;
  end;
end;

end.
