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
  Pages rendered on a thread of their own, so the window never waits
  for libpdf.

  The view says what it wants, in order (Want: the pages in view first,
  then a little ahead, then thumbnails); the list replaces what was
  queued before. A page being rendered that is no longer wanted (the
  zoom changed, it scrolled away) is told to stop through libpdf's
  Cancel flag. Each finished page reaches the window's thread with a
  message and is handed over (OnRendered: the raster is the receiver's
  from then on; nil when it failed or was cancelled).

  The document and the font cache are shared with the window's thread:
  libpdf locks what it resolves, and the font cache is thread-safe.
}
unit PdfViewer.RenderQueue;

{$mode objfpc}
{$H+}

interface

uses
  Classes,
  SysUtils,
  Windowing.Messages,
  Pdf.Document,
  Pdf.Raster,
  Pdf.Fonts;

const
  MessagePageRendered = MessageUser + 71;

type
  TRenderRequest = record
    PageIndex: LongInt;
    { Pixels per point. }
    Scale: Double;
    Rotation: LongInt;
    Thumbnail: Boolean;
  end;
  TRenderRequests = array of TRenderRequest;

  TRenderJob = class
  public
    Request: TRenderRequest;
    Cancel: Boolean;
    Raster: TPdfRaster;
    Failed: Boolean;
    destructor Destroy; override;
  end;

  TRenderedEvent = procedure(Job: TRenderJob) of object;

  TPageRenderer = class(TMessageReceiver)
  private
    FDocument: TPdfDocument;
    FFonts: TPdfFontCache;
    FLock: TRTLCriticalSection;
    FWake: Int64;
    FThread: Int64;
    FQueue: TList;
    FDone: TList;
    FRunning: TRenderJob;
    FStopping: Boolean;
    FMessagePosted: Boolean;
    FOnRendered: TRenderedEvent;
    procedure StartThread;
    procedure DeliverDone;
    function IsListed(List: TList; const Request: TRenderRequest): Boolean;
  public
    constructor Create(Document: TPdfDocument; Fonts: TPdfFontCache);
    destructor Destroy; override;
    procedure ReceiveMessage(var Message: TPostedMessage); override;
    { The pages wanted now, most wanted first. }
    procedure Want(const Requests: TRenderRequests);
    { (The thread.) Renders until stopped. }
    procedure Work;
    property OnRendered: TRenderedEvent read FOnRendered write FOnRendered;
  end;

function SameRequest(const First, Second: TRenderRequest): Boolean;
function RenderRequest(PageIndex: LongInt; Scale: Double; Rotation: LongInt; Thumbnail: Boolean): TRenderRequest;

implementation

uses
  Sys.Objects,
  Sys.Threads,
  Pdf.Renderer;

const
  WaitForever = -1;

function SameRequest(const First, Second: TRenderRequest): Boolean;
begin
  Result := (First.PageIndex = Second.PageIndex) and (First.Rotation = Second.Rotation) and
    (First.Thumbnail = Second.Thumbnail) and (Abs(First.Scale - Second.Scale) < 1e-6);
end;

function RenderRequest(PageIndex: LongInt; Scale: Double; Rotation: LongInt; Thumbnail: Boolean): TRenderRequest;
begin
  Result.PageIndex := PageIndex;
  Result.Scale := Scale;
  Result.Rotation := Rotation;
  Result.Thumbnail := Thumbnail;
end;

function RunRenderer(Argument: Pointer): LongInt;
begin
  TPageRenderer(Argument).Work;
  Result := 0;
end;

destructor TRenderJob.Destroy;
begin
  Raster.Free;
  inherited Destroy;
end;

constructor TPageRenderer.Create(Document: TPdfDocument; Fonts: TPdfFontCache);
begin
  inherited Create;
  FDocument := Document;
  FFonts := Fonts;
  InitCriticalSection(FLock);
  FQueue := TList.Create;
  FDone := TList.Create;
  FWake := CreateEvent(False, False);
  FThread := -1;
end;

destructor TPageRenderer.Destroy;
var
  ExitCode: LongInt;
  Index: LongInt;
begin
  EnterCriticalSection(FLock);
  FStopping := True;
  if FRunning <> nil then
    FRunning.Cancel := True;
  LeaveCriticalSection(FLock);
  if FThread >= 0 then
  begin
    SetEvent(FWake);
    WaitForThread(FThread, WaitForever, ExitCode);
    CloseThreadHandle(FThread);
  end;
  for Index := 0 to FQueue.Count - 1 do
    TRenderJob(FQueue[Index]).Free;
  for Index := 0 to FDone.Count - 1 do
    TRenderJob(FDone[Index]).Free;
  FQueue.Free;
  FDone.Free;
  if FWake >= 0 then
    CloseHandle(FWake);
  DoneCriticalSection(FLock);
  inherited Destroy;
end;

procedure TPageRenderer.StartThread;
begin
  if (FThread >= 0) or (FWake < 0) then
    Exit;
  FThread := CreateThread(@RunRenderer, Self);
end;

function TPageRenderer.IsListed(List: TList; const Request: TRenderRequest): Boolean;
var
  Index: LongInt;
begin
  for Index := 0 to List.Count - 1 do
    if SameRequest(TRenderJob(List[Index]).Request, Request) then
      Exit(True);
  Result := False;
end;

procedure TPageRenderer.Want(const Requests: TRenderRequests);
var
  Index, Position: LongInt;
  Job: TRenderJob;
  StillWanted: Boolean;
  Fresh: TList;
begin
  Fresh := TList.Create;
  EnterCriticalSection(FLock);
  try
    for Index := 0 to High(Requests) do
    begin
      if IsListed(FDone, Requests[Index]) or IsListed(Fresh, Requests[Index]) then
        Continue;
      if (FRunning <> nil) and SameRequest(FRunning.Request, Requests[Index]) then
        Continue;
      { Kept if it was queued already. }
      Job := nil;
      for Position := 0 to FQueue.Count - 1 do
        if (FQueue[Position] <> nil) and SameRequest(TRenderJob(FQueue[Position]).Request, Requests[Index]) then
        begin
          Job := TRenderJob(FQueue[Position]);
          FQueue[Position] := nil;
          Break;
        end;
      if Job = nil then
      begin
        Job := TRenderJob.Create;
        Job.Request := Requests[Index];
      end;
      Fresh.Add(Job);
    end;
    for Index := 0 to FQueue.Count - 1 do
      TRenderJob(FQueue[Index]).Free;
    FQueue.Assign(Fresh);
    if FRunning <> nil then
    begin
      StillWanted := False;
      for Index := 0 to High(Requests) do
        if SameRequest(FRunning.Request, Requests[Index]) then
          StillWanted := True;
      if not StillWanted then
        FRunning.Cancel := True;
    end;
  finally
    LeaveCriticalSection(FLock);
    Fresh.Free;
  end;
  if Length(Requests) = 0 then
    Exit;
  StartThread;
  if FThread >= 0 then
    SetEvent(FWake);
end;

procedure TPageRenderer.Work;
var
  Job: TRenderJob;
  Page: TPdfPage;
begin
  while True do
  begin
    EnterCriticalSection(FLock);
    if FStopping then
    begin
      LeaveCriticalSection(FLock);
      Exit;
    end;
    Job := nil;
    if FQueue.Count > 0 then
    begin
      Job := TRenderJob(FQueue[0]);
      FQueue.Delete(0);
    end;
    FRunning := Job;
    LeaveCriticalSection(FLock);
    if Job = nil then
    begin
      WaitForHandle(FWake, WaitForever);
      Continue;
    end;
    try
      Page := FDocument.Pages[Job.Request.PageIndex];
      if Page <> nil then
        Job.Raster := RenderPageToRaster(FDocument, Page, Job.Request.Scale, Job.Request.Rotation, FFonts,
          @Job.Cancel);
    except
      on Exception do
      begin
        FreeAndNil(Job.Raster);
      end;
    end;
    if Job.Cancel then
      FreeAndNil(Job.Raster);
    Job.Failed := (Job.Raster = nil) and not Job.Cancel;
    EnterCriticalSection(FLock);
    FRunning := nil;
    if Job.Cancel then
      Job.Free
    else
    begin
      FDone.Add(Job);
      if not FMessagePosted then
        FMessagePosted := PostMessage(Self, MessagePageRendered);
    end;
    LeaveCriticalSection(FLock);
  end;
end;

procedure TPageRenderer.DeliverDone;
var
  Ready: TList;
  Index: LongInt;
  Job: TRenderJob;
begin
  Ready := TList.Create;
  try
    EnterCriticalSection(FLock);
    Ready.Assign(FDone);
    FDone.Clear;
    FMessagePosted := False;
    LeaveCriticalSection(FLock);
    for Index := 0 to Ready.Count - 1 do
    begin
      Job := TRenderJob(Ready[Index]);
      try
        if Assigned(FOnRendered) then
          FOnRendered(Job);
      finally
        Job.Free;
      end;
    end;
  finally
    Ready.Free;
  end;
end;

procedure TPageRenderer.ReceiveMessage(var Message: TPostedMessage);
begin
  if Message.Code = MessagePageRendered then
  begin
    DeliverDone;
    Exit;
  end;
  inherited ReceiveMessage(Message);
end;

end.
