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
  The content process as a whole: its options, its channel, its views
  and its loop. The loop is the page thread: it delivers the posted
  messages the engines wake themselves with, runs their timers (the
  shared kernel timer of Controls.Timers, watched like any handle),
  hands the browser's messages to the views (or to the network
  transport), lets each view paint a frame, and waits on the channel,
  the posted-message event and the watched handles. It ends when the
  browser says so (no views left) or its channel breaks (the browser is
  gone): a renderer never outlives its browser.
}
unit WebContent.Process;

{$mode objfpc}
{$H+}

interface

type
  TContentOptions = record
    Channel: Int64;
    Site: string;
    ScalePercent, Dpi: LongWord;
    ScriptRunLimitMilliseconds: QWord;
    MemoryLimitMegabytes: LongWord;
    ThemeKey: string;
    { The accent of a theme that follows one ("#rrggbb"), or ''. }
    Accent: string;
    Sandbox: Boolean;
    BlockContent: Boolean;
    { The user's filter image ('' the system's), mapped before the
      sandbox closes the files. }
    FilterImage: string;
  end;

{ Reads the command line; False (with a message) when it is not usable. }
function ParseContentOptions(out Options: TContentOptions; out Problem: string): Boolean;
{ Runs the process; returns its exit status. }
function RunContentProcess(constref Options: TContentOptions): LongInt;

implementation

uses
  SysUtils,
  Classes,
  Abi.SystemCalls,
  Sys.Kernel,
  Sys.Objects,
  Sys.Processes,
  Windowing.Messages,
  Windowing.HandleWatches,
  Windowing.Connection,
  Windowing.Theme,
  Windowing.Accents,
  Drawing.Colors,
  Web.Fetch.NetworkContexts,
  Web.Storage,
  Web.Script.Watchdog,
  Web.Script.CodeCache,
  WebContent.ScriptCode,
  Web.LongWork,
  WebIpc.Messages,
  WebIpc.ViewMessages,
  WebContent.Connection,
  WebContent.Transport,
  WebContent.Storage,
  WebContent.OriginData,
  Web.Storage.OriginData,
  WebContent.IndexedDb,
  Web.Workers.ServiceWorkers,
  WebView.ContentBlocking,
  Http.PublicSuffixes,
  WebContent.Blocking,
  WebContent.Views,
  WebContent.Sandbox,
  Web.Bindings.Context,
  Web.MemoryPressure,
  WebMedia.Contents,
  WebMedia.SystemAudio,
  WebContent.DeviceInfo,
  WebContent.Crashes;

const
  { Sound streams opened before the sandbox: as many players of a page
    as play sound at once (more play silently). }
  MediaAudioStreams = 4;

const
  { Eighths of the process's memory limit its pages' script heaps may hold. }
  ScriptHeapShareEighths = 5;
  CommitPageBytes = 4096;

{ What the process has committed, as its memory limit counts it. }
function CommittedBytes: Int64;
var
  Resources: TAbiProcessResources;
begin
  if KernelGetProcessResources(0, Resources) < 0 then
    Exit(-1);
  Result := Int64(Resources.CommitChargePages) * CommitPageBytes;
end;

function OptionValue(const Argument, Name: string; out Value: string): Boolean;
begin
  Result := Copy(Argument, 1, Length(Name) + 1) = Name + '=';
  if Result then
    Value := Copy(Argument, Length(Name) + 2, Length(Argument));
end;

function ParseContentOptions(out Options: TContentOptions; out Problem: string): Boolean;
var
  Index, Comma: Integer;
  Value: string;
begin
  Options := Default(TContentOptions);
  Options.Channel := -1;
  Options.ScalePercent := 100;
  Options.Dpi := 96;
  Options.ScriptRunLimitMilliseconds := DefaultScriptRunLimitMilliseconds;
  Options.Sandbox := True;
  Options.BlockContent := True;
  Problem := '';
  for Index := 1 to ParamCount do
  begin
    if OptionValue(ParamStr(Index), '--channel', Value) then
      Options.Channel := StrToInt64Def(Value, -1)
    else if OptionValue(ParamStr(Index), '--site', Value) then
      Options.Site := Value
    else if OptionValue(ParamStr(Index), '--scale', Value) then
    begin
      Comma := Pos(',', Value);
      if Comma > 0 then
      begin
        Options.ScalePercent := StrToIntDef(Copy(Value, 1, Comma - 1), 100);
        Options.Dpi := StrToIntDef(Copy(Value, Comma + 1, Length(Value)), 96);
      end;
    end
    else if OptionValue(ParamStr(Index), '--script-limit', Value) then
      Options.ScriptRunLimitMilliseconds := StrToQWordDef(Value, DefaultScriptRunLimitMilliseconds)
    else if OptionValue(ParamStr(Index), '--memory-limit', Value) then
      Options.MemoryLimitMegabytes := StrToIntDef(Value, 0)
    else if OptionValue(ParamStr(Index), '--theme', Value) then
      Options.ThemeKey := Value
    else if OptionValue(ParamStr(Index), '--accent', Value) then
      Options.Accent := Value
    else if ParamStr(Index) = '--no-sandbox' then
      Options.Sandbox := False
    else if ParamStr(Index) = '--sandbox' then
      Options.Sandbox := True
    else if ParamStr(Index) = '--block-content' then
      Options.BlockContent := True
    else if ParamStr(Index) = '--no-block-content' then
      Options.BlockContent := False
    else if OptionValue(ParamStr(Index), '--filter-image', Value) then
      Options.FilterImage := Value
    else
    begin
      Problem := 'unknown option ' + ParamStr(Index);
      Exit(False);
    end;
  end;
  if Options.Channel < 0 then
  begin
    Problem := 'no --channel: webcontent is started by the browser';
    Exit(False);
  end;
  Result := True;
end;

type
  TContentProcessRunner = class
  private
    FContext: TContentContext;
    FTransport: TContentTransport;
    FStorageBackend: TContentStorageBackend;
    FOriginData: TContentOriginData;
    FIndexedDbBackend: TContentIndexedDbBackend;
    FViews: TList;
    FShutdown: Boolean;
    FInterruptions: Integer;
    FReportedCodeUses: LongInt;
    FReportedCodeWrites: LongInt;
    function FindView(ViewId: LongWord): TContentView;
    procedure DispatchMessage(Message: TIpcMessage);
    procedure ServeChannel;
    procedure FinishTurn;
    procedure WaitForWork;
    { A step of the engine's long work (Web.LongWork): pings are
      answered. }
    procedure LongWorkStep;
  public
    constructor Create(constref Options: TContentOptions);
    destructor Destroy; override;
    procedure Run;
  end;

constructor TContentProcessRunner.Create(constref Options: TContentOptions);
begin
  inherited Create;
  FViews := TList.Create;
  FContext := TContentContext.Create;
  FContext.Site := Options.Site;
  FContext.Connection := TContentConnection.Create(Options.Channel);
  FTransport := TContentTransport.Create(FContext.Connection);
  { The context owns the transport from now on. }
  FContext.Network := TNetworkContext.CreateForTransport(FTransport);
  FStorageBackend := TContentStorageBackend.Create(FContext.Connection);
  FContext.Storage := TWebStorageRegistry.Create('');
  FContext.Storage.Backend := FStorageBackend;
  { Caches and service worker registrations are the browser's to keep. }
  FOriginData := TContentOriginData.Create(FContext.Connection);
  OriginDataBackend := FOriginData;
  FIndexedDbBackend := TContentIndexedDbBackend.Create(FContext.Connection);
  FContext.IndexedDb := FIndexedDbBackend;
  { A service worker started before any page of its origin has the same
    storage service. }
  DefaultStorageBackend := FIndexedDbBackend;
  SetLongWorkStepHandler(@LongWorkStep);
end;

destructor TContentProcessRunner.Destroy;
var
  Index: Integer;
begin
  SetLongWorkStepHandler(nil);
  for Index := 0 to FViews.Count - 1 do
    TContentView(FViews[Index]).Free;
  FViews.Free;
  FContext.Storage.Free;
  FStorageBackend.Free;
  OriginDataBackend := nil;
  FOriginData.Free;
  DefaultStorageBackend := nil;
  FIndexedDbBackend.Free;
  FContext.Network.Free;
  FContext.Connection.Free;
  FContext.Free;
  inherited Destroy;
end;

function TContentProcessRunner.FindView(ViewId: LongWord): TContentView;
var
  Index: Integer;
begin
  for Index := 0 to FViews.Count - 1 do
    if TContentView(FViews[Index]).ViewId = ViewId then
      Exit(TContentView(FViews[Index]));
  Result := nil;
end;

procedure TContentProcessRunner.DispatchMessage(Message: TIpcMessage);
var
  View: TContentView;
begin
  if FTransport.Deliver(Message) then
    Exit;
  if HandleBlockingMessage(Message) then
    Exit;
  case Message.Kind of
    IpcShutdown: FShutdown := True;
    IpcIndexedDbNotice: FIndexedDbBackend.DeliverNotice(Message);
    IpcScriptCodeEntry:
      if ScriptCodeStore is TContentScriptCodeStore then
        TContentScriptCodeStore(ScriptCodeStore).Deliver(Message);
    IpcCreateView:
      if FindView(Message.ViewId) = nil then
        FViews.Add(TContentView.Create(FContext, Message.ViewId, DecodeViewSetup(Message.Payload)));
    IpcDestroyView:
      begin
        View := FindView(Message.ViewId);
        if View <> nil then
        begin
          FViews.Remove(View);
          View.Free;
        end;
      end;
  else
    begin
      View := FindView(Message.ViewId);
      if View <> nil then
        View.Handle(Message);
    end;
  end;
end;

procedure TContentProcessRunner.ServeChannel;
var
  Message: TIpcMessage;
begin
  while FContext.Connection.Next(Message) do
  begin
    try
      try
        DispatchMessage(Message);
      except
        { The memory limit reached: the process ends (WebContent.Crashes),
          it does not go on with half-made state. }
        on EOutOfMemory do
          raise;
        on Error: Exception do
        begin
          { Where it failed, module and offset per frame (symbolize.py
            names them): a fault the loop lives through says where. }
          WriteLn(StdErr, 'webcontent: ', IpcKindName(Message.Kind), ' failed: ', Error.ClassName, ': ',
            Error.Message);
          DumpExceptionBackTrace(StdErr);
        end;
      end;
    finally
      Message.Free;
    end;
    if FShutdown then
      Exit;
  end;
end;

procedure TContentProcessRunner.FinishTurn;
var
  Index, Count: Integer;
  AnyShown: Boolean;
  Hostnames, Reports: TStringArray;
begin
  { The code cache's work, on standard error (the browser's log). }
  if (ScriptCodeUses <> FReportedCodeUses) or (ScriptCodeWrites <> FReportedCodeWrites) then
  begin
    FReportedCodeUses := ScriptCodeUses;
    FReportedCodeWrites := ScriptCodeWrites;
    WriteLn(StdErr, 'webcontent: code cache: ', FReportedCodeUses, ' scripts ran from it, ', FReportedCodeWrites,
      ' written');
  end;
  { What the content blocker did, to the views of each page. }
  if FViews.Count > 0 then
  begin
    Hostnames := nil;
    SetLength(Hostnames, FViews.Count);
    for Index := 0 to FViews.Count - 1 do
      Hostnames[Index] := TContentView(FViews[Index]).PageHostname;
    Reports := DistributeBlockingReports(Hostnames);
    for Index := 0 to High(Reports) do
      if Reports[Index] <> '' then
        TContentView(FViews[Index]).SendBlockingEvents(Reports[Index]);
  end;
  AnyShown := False;
  Count := ScriptWatchdogInterruptions;
  for Index := 0 to FViews.Count - 1 do
  begin
    if Count <> FInterruptions then
      TContentView(FViews[Index]).ScriptInterrupted;
    TContentView(FViews[Index]).FinishTurn;
    if TContentView(FViews[Index]).Visible then
      AnyShown := True;
  end;
  FInterruptions := Count;
  SetShown(AnyShown);
  FContext.Connection.Endpoint.Flush;
end;

procedure TContentProcessRunner.WaitForWork;
var
  Handles: array[0..MaximumHandleWatches + 1] of Int64;
  Count, Index: Integer;
  Ready: Int64;
  Timeout: Int64;
begin
  Handles[0] := FContext.Connection.Endpoint.Channel;
  Handles[1] := PostedMessageEvent;
  Count := 2;
  for Index := 0 to WatchedHandleCount - 1 do
  begin
    Handles[Count] := WatchedHandle(Index);
    Inc(Count);
  end;
  if FContext.Connection.HasDeferred then
    { Put aside while pings were answered: handled at once. }
    Timeout := 0
  else if FContext.Connection.Endpoint.HasPending then
    Timeout := 5
  else
    Timeout := InfiniteWait;
  Ready := WaitForHandles(Slice(Handles, Count), Timeout);
  if (Ready >= 2) and (Ready < Count) then
    ReportHandleReady(Ready - 2);
end;

procedure TContentProcessRunner.LongWorkStep;
begin
  if not FContext.Connection.Broken then
    FContext.Connection.AnswerWaitingPings;
end;

procedure TContentProcessRunner.Run;
begin
  repeat
    DeliverPostedMessages;
    ServeChannel;
    if FShutdown or FContext.Connection.Broken then
      Break;
    DeliverPostedMessages;
    FinishTurn;
    if FContext.CrashRequested then
      { A crash on purpose (about:crash): a fault nothing catches. }
      PLongWord(nil)^ := 1;
    if FContext.HangRequested then
      { A hang on purpose (about:hang): busy for ever, answering nothing. }
      while True do
        FContext.HangRequested := True;
    WaitForWork;
  until False;
end;

function RunContentProcess(constref Options: TContentOptions): LongInt;
var
  Runner: TContentProcessRunner;
  Hello: string;
  Accent: TColor;
  CodeBudget: Int64;
begin
  InstallCrashReports;
  UseScale(Options.ScalePercent, Options.Dpi);
  if Options.ThemeKey <> '' then
    LoadThemeByKey(Options.ThemeKey);
  if Theme.AccentFollowsSetting and ParseAccent(Options.Accent, Accent) then
    ApplyAccent(Theme, Accent);
  if Options.ScriptRunLimitMilliseconds = 0 then
    ScriptRunLimitMilliseconds := High(QWord) div 2
  else
    ScriptRunLimitMilliseconds := Options.ScriptRunLimitMilliseconds;
  { The script heap gets most of the memory the process may commit; the
    rest is for documents, layout, images and the program itself. }
  if Options.MemoryLimitMegabytes > 0 then
  begin
    ContextHeapLimit := Int64(Options.MemoryLimitMegabytes) * 1024 * 1024 * ScriptHeapShareEighths div 8;
    ProcessMemoryLimit := Int64(Options.MemoryLimitMegabytes) * 1024 * 1024;
    ProcessMemoryQuery := @CommittedBytes;
  end;
  { The device's memory and keyboard layout, while the system still
    tells them. }
  RememberDeviceInfo;
  { The content blocker's filter image is mapped (and the public
    suffixes it needs read) before the sandbox closes the files. }
  if Options.BlockContent then
  begin
    StartContentBlocking(Options.FilterImage);
    StartBlockingReports;
  end
  else
    { The blocker may be turned on later (its image comes as a handle):
      the public suffixes it needs cannot be read in the sandbox. }
    RegistrableDomainOf('example.com');
  { The sandbox opens no device: the media players' sound streams first. }
  PrepareMediaAudio(MediaAudioStreams);
  { The code cache: big scripts' compiled code, kept in memory for the
    process's next loads of them and by the browser across runs. }
  CodeBudget := DefaultScriptCodeMemoryBudget;
  if (Options.MemoryLimitMegabytes > 0) and (Int64(Options.MemoryLimitMegabytes) * 1024 * 1024 div 8 < CodeBudget) then
    CodeBudget := Int64(Options.MemoryLimitMegabytes) * 1024 * 1024 div 8;
  Hello := EnterSandbox(Options.Sandbox, Options.MemoryLimitMegabytes);
  WriteLn(StdErr, 'webcontent: ', CurrentProcessId, ' for ', Options.Site, ': ', Hello);
  Runner := TContentProcessRunner.Create(Options);
  ScriptCodeStore := TContentScriptCodeStore.Create(Runner.FContext.Connection, CodeBudget);
  try
    Runner.FContext.Connection.Send(IpcHello, 0,
      EncodeNumbers(WebIpcProtocolVersion, LongInt(CurrentProcessId)));
    try
      Runner.Run;
    except
      { Before the finally below frees what the process made (which
        would allocate again): reported, and ended as out of memory. }
      on EOutOfMemory do
        ReportCaughtException;
    end;
  finally
    Runner.Free;
    FreeAndNil(ScriptCodeStore);
  end;
  Result := 0;
end;

end.
