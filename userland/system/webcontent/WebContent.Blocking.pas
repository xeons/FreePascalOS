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
  The content blocker in a content process, beside WebView.ContentBlocking:
  what the browser sends it (a new filter image as an open file, the
  user's policy as text) and what it tells the browser. Events come from
  any thread (fetchers judge requests where they run); they are kept
  until the end of the loop's turn, then each goes to the views showing
  its page (by the page's hostname) as IpcBlockingEvents.
}
unit WebContent.Blocking;

{$mode objfpc}
{$H+}

interface

uses
  SysUtils,
  Classes,
  ContentBlocking.Events,
  WebIpc.Messages;

type
  TBlockingReporter = class(TBlockingEventSink)
  private
    FLock: TRTLCriticalSection;
    FPending: TBlockingEvents;
    FCount: Integer;
  public
    constructor Create;
    destructor Destroy; override;
    procedure Report(constref Event: TBlockingEvent); override;
    function Take: TBlockingEvents;
  end;

{ Starts reporting (after StartContentBlocking). }
procedure StartBlockingReports;
procedure StopBlockingReports;
{ What was reported since, as text for each view given by the hostname
  of its page ('' for a view with nothing). }
function DistributeBlockingReports(const Hostnames: array of string): TStringArray;
{ A process message for the content blocker (image or policy); False
  when it is not one. }
function HandleBlockingMessage(Message: TIpcMessage): Boolean;

implementation

uses
  Sys.Objects,
  WebIpc.ViewMessages,
  WebView.ContentBlocking;

const
  { Kept for one turn at most; a storm of requests drops the rest. }
  PendingLimit = 4000;

var
  Reporter: TBlockingReporter = nil;

constructor TBlockingReporter.Create;
begin
  inherited Create;
  InitCriticalSection(FLock);
end;

destructor TBlockingReporter.Destroy;
begin
  DoneCriticalSection(FLock);
  inherited Destroy;
end;

procedure TBlockingReporter.Report(constref Event: TBlockingEvent);
begin
  EnterCriticalSection(FLock);
  try
    if FCount >= PendingLimit then
      Exit;
    if FCount = Length(FPending) then
      SetLength(FPending, FCount * 2 + 64);
    FPending[FCount] := Event;
    Inc(FCount);
  finally
    LeaveCriticalSection(FLock);
  end;
end;

function TBlockingReporter.Take: TBlockingEvents;
begin
  EnterCriticalSection(FLock);
  try
    Result := Copy(FPending, 0, FCount);
    FPending := nil;
    FCount := 0;
  finally
    LeaveCriticalSection(FLock);
  end;
end;

procedure StartBlockingReports;
begin
  if Reporter = nil then
    Reporter := TBlockingReporter.Create;
  if ContentBlocker <> nil then
    ContentBlocker.EventSink := Reporter;
end;

procedure StopBlockingReports;
begin
  if (ContentBlocker <> nil) and (ContentBlocker.EventSink = Reporter) then
    ContentBlocker.EventSink := nil;
  FreeAndNil(Reporter);
end;

function DistributeBlockingReports(const Hostnames: array of string): TStringArray;
var
  Events: TBlockingEvents;
  Index, Target: Integer;
  Matched: Boolean;
  Line: string;
begin
  Result := nil;
  SetLength(Result, Length(Hostnames));
  if (Reporter = nil) or (Length(Hostnames) = 0) then
    Exit;
  Events := Reporter.Take;
  for Index := 0 to High(Events) do
  begin
    Line := EncodeEvent(Events[Index]) + #10;
    Matched := False;
    for Target := 0 to High(Hostnames) do
      if Hostnames[Target] = Events[Index].TabHostname then
      begin
        Result[Target] := Result[Target] + Line;
        Matched := True;
      end;
    { A page whose address is not known yet (its document is coming):
      the first view. }
    if not Matched then
      Result[0] := Result[0] + Line;
  end;
end;

var
  { The last policy the browser sent. }
  PolicyText: string;

function HandleBlockingMessage(Message: TIpcMessage): Boolean;
begin
  Result := True;
  case Message.Kind of
    IpcSetBlockingImage:
      begin
        if Length(Message.Handles) > 0 then
        begin
          if not UseFilterImageHandle(Message.Handles[0]) then
            WriteLn(StdErr, 'webcontent: the new filter image does not map')
          else if (PolicyText <> '') and (ContentBlocker <> nil) then
            { A blocker made by this image (it was off when the process
              started) takes the policy that came before. }
            ContentBlocker.UsePolicyText(PolicyText);
          { The mapping outlives the handle. }
          CloseHandle(Message.Handles[0]);
          Message.Handles := nil;
          StartBlockingReports;
        end;
      end;
    IpcSetBlockingPolicy:
      begin
        PolicyText := DecodeText(Message.Payload);
        if ContentBlocker <> nil then
          ContentBlocker.UsePolicyText(PolicyText);
      end;
  else
    Result := False;
  end;
end;

end.
