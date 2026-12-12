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
  The test bed: a script context over a document, with a test
  environment (timers fired by runTimers(), external scripts served from
  a table, navigation recorded) and the natives the test scripts use:

    check(name, condition)   one check
    gc()                     the engine's collection, then the DOM's
    liveNodes()              how many node objects exist
    wrapperCount()           how many node wrappers exist
    consoleText()            what went to the console so far
    clearConsole()
    runTimers()              fires the due timers in order, returns how
                             many ran
    lastNavigation()         the URL the last navigation asked for
    screenModeAnswer(text)   how the host answers fullscreen and pointer
                             lock requests: granted (the default),
                             denied or unsupported
    endScreenMode(kind)      the host leaves fullscreen or the pointer
                             lock by itself (kind: fullscreen, pointerlock)
    mediaSessionState()      the media session's state as the host was
                             last told it (its lines), or ''
    mediaSessionAction(name) the host's media controls ask for an action
    userEvent(target, event) dispatches event as trusted (user input)
    transientActivationDuration(ms)
                             how long user activation stays transient
    autoplayPolicy(allowed)  whether media with sound may play before
                             the user activated the window
    contentSecurityPolicy(text)
                             the document is under the CSP (enforced)

  A script file may define after(): it is called once the script, its
  microtasks and the timers it left (each a task of its own) have run.

  IndexedDB, the Cache API and navigator.storage use a storage service
  in memory per bed (the origin https://example.test); its notices are
  tasks run before the timers.
}
unit WebScriptTest.Harness;

{$mode objfpc}
{$H+}

interface

uses
  SysUtils,
  Classes,
  Js.Values,
  Js.Objects,
  Js.Functions,
  Js.Engine,
  Web.Dom,
  Web.Html.Parser,
  Web.ScriptEnvironment,
  Web.Storage,
  Web.IndexedDb.Service,
  Web.Script.Context,
  Web.Fetch.Requests,
  Web.Fetch.ContentSecurityPolicy;

type
  TTestTimer = record
    Context: TObject;
    Id: Integer;
    Due: Int64;
    Interval: Integer;
    Repeating: Boolean;
    Active: Boolean;
  end;

  { A fetch the environment answers in a later turn: /data.json is JSON,
    /module.wasm a small WebAssembly module (application/wasm),
    /module-as-text.wasm the same as text/plain, a path under FileRoot
    (when set) that file, /missing a 404, other hosts a network error. }
  TTestDelivery = class
  public
    Sink: TScriptFetchSink;
    Url: string;
    Canceled: Boolean;
  end;

  TTestEnvironment = class;

  TTestStorageClient = class(TIndexedDbClient)
  public
    Environment: TTestEnvironment;
    procedure Notice(const Payload: TBytes); override;
  end;

  TTestEnvironment = class(TScriptEnvironment)
  private
    FStorage: TWebStorageRegistry;
    FIndexedDb: TIndexedDbService;
    FStorageClient: TTestStorageClient;
    FNotices: array of TBytes;
    FDeliveries: TList;
    procedure Deliver(Delivery: TTestDelivery);
  public
    Timers: array of TTestTimer;
    Clock: Int64;
    Scripts: TStringList;
    Navigations: TStringList;
    ScreenModeAnswer: TScriptPermission;
    { The autoplay policy (autoplayPolicy()): media with sound may play
      before the user activated the window. }
    AudibleAutoplay: Boolean;
    { The clipboard navigator.clipboard reads and writes. }
    ClipboardText: string;
    { The media session as last told (MediaSessionChanged). }
    MediaSession: string;
    { The cookie jar: name=value per cookie, in the order set (paths and
      domains are not kept; an Expires in the past deletes). }
    Cookies: TStringList;
    { Files served for https://example.test/<path> ('': none). }
    FileRoot: string;
    constructor Create;
    destructor Destroy; override;
    function SupportsTimers: Boolean; override;
    procedure StartTimer(Context: TObject; TimerId: Integer; Milliseconds: Integer; Repeating: Boolean); override;
    procedure StopTimer(Context: TObject; TimerId: Integer); override;
    procedure FetchClassicScript(Context: TObject; Element: TElement; const Url, Charset: string;
      Mode: TScriptFetchMode); override;
    procedure Navigate(Context: TObject; const Url: string; ReplaceEntry: Boolean); override;
    procedure HistoryChangeUrl(Context: TObject; const Url: string; ReplaceEntry: Boolean); override;
    function RequestFullscreen(Context: TObject; Enter: Boolean): TScriptPermission; override;
    function RequestPointerLock(Context: TObject; Lock: Boolean): TScriptPermission; override;
    function AudibleAutoplayAllowed(Context: TObject): Boolean; override;
    function ReadClipboard(Context: TObject; out Text: string): Boolean; override;
    function GetCookies(Context: TObject; const Url: string): string; override;
    procedure SetCookie(Context: TObject; const Url, Cookie: string); override;
    function WriteClipboard(Context: TObject; const Text: string): Boolean; override;
    procedure MediaSessionChanged(Context: TObject; const State: string); override;
    function ViewportWidth: Integer; override;
    function ViewportHeight: Integer; override;
    function StorageArea(Context: TObject; Session: Boolean): TWebStorageArea; override;
    function IndexedDbAccess(Context: TObject): Integer; override;
    function IndexedDbExecute(Context: TObject; const Request: TBytes; out Reply: TBytes): Boolean; override;
    function StartFetch(Context: TObject; const Request: TScriptFetchRequest; Sink: TScriptFetchSink): TObject;
      override;
    procedure CancelFetch(Context: TObject; Handle: TObject); override;
    { Fires the earliest due timer; False when none is left. }
    function RunNextTimer(Context: TScriptContext): Boolean;
  end;

  TTestBed = class
  private
    FConsole: TStringList;
    procedure ConsoleMessage(const Level, Text: string);
  public
    Document: TDocument;
    Environment: TTestEnvironment;
    Context: TScriptContext;
    Name: string;
    { The document's CSP list, once contentSecurityPolicy() set one. }
    Client: TFetchClient;
    constructor Create(const AName: string; const Html: string = ''; const Url: string = 'https://example.test/dir/page.html');
    destructor Destroy; override;
    { Runs Source as a classic script, then after() if it was defined. }
    procedure Run(const Source: string);
    function ConsoleText: string;
    function Evaluate(const Source: string): string;
  end;

const
  DefaultHtml = '<!DOCTYPE html><html><head><title>test</title></head><body></body></html>';

var
  { The bed the natives report to. }
  CurrentBed: TTestBed;

function ReadTextFile(const Path: string): string;

implementation

uses
  TestChecks,
  Web.Dom.Events,
  Web.Bindings.Types,
  Web.Bindings.Context,
  Web.Bindings.Strings,
  Web.UserActivation,
  Web.Script.Natives;

function ReadTextFile(const Path: string): string;
var
  Stream: TFileStream;
begin
  Result := '';
  Stream := TFileStream.Create(Path, fmOpenRead or fmShareDenyNone);
  try
    SetLength(Result, Stream.Size);
    if Stream.Size > 0 then
      Stream.ReadBuffer(Result[1], Stream.Size);
  finally
    Stream.Free;
  end;
end;

{ TTestEnvironment }

constructor TTestEnvironment.Create;
begin
  inherited Create;
  Scripts := TStringList.Create;
  Navigations := TStringList.Create;
  FStorage := TWebStorageRegistry.Create('');
  FDeliveries := TList.Create;
  FIndexedDb := TIndexedDbService.Create('');
  FStorageClient := TTestStorageClient.Create;
  FStorageClient.Environment := Self;
  AudibleAutoplay := True;
end;

destructor TTestEnvironment.Destroy;
var
  Index: Integer;
begin
  for Index := 0 to FDeliveries.Count - 1 do
    TTestDelivery(FDeliveries[Index]).Free;
  FDeliveries.Free;
  Cookies.Free;
  FIndexedDb.ClientClosed(FStorageClient);
  FIndexedDb.Free;
  FStorageClient.Free;
  FStorage.Free;
  Scripts.Free;
  Navigations.Free;
  inherited Destroy;
end;

function TTestEnvironment.SupportsTimers: Boolean;
begin
  Result := True;
end;

procedure TTestEnvironment.StartTimer(Context: TObject; TimerId: Integer; Milliseconds: Integer; Repeating: Boolean);
var
  Timer: TTestTimer;
begin
  Timer.Context := Context;
  Timer.Id := TimerId;
  Timer.Due := Clock + Milliseconds;
  Timer.Interval := Milliseconds;
  Timer.Repeating := Repeating;
  Timer.Active := True;
  SetLength(Timers, Length(Timers) + 1);
  Timers[High(Timers)] := Timer;
end;

procedure TTestEnvironment.StopTimer(Context: TObject; TimerId: Integer);
var
  Index: Integer;
begin
  for Index := 0 to High(Timers) do
    if (Timers[Index].Id = TimerId) and (Timers[Index].Context = Context) then
      Timers[Index].Active := False;
end;

function TTestEnvironment.StorageArea(Context: TObject; Session: Boolean): TWebStorageArea;
begin
  if Session then
    Result := FStorage.SessionArea('https://example.test')
  else
    Result := FStorage.LocalArea('https://example.test');
end;

procedure TTestStorageClient.Notice(const Payload: TBytes);
begin
  SetLength(Environment.FNotices, Length(Environment.FNotices) + 1);
  Environment.FNotices[High(Environment.FNotices)] := Copy(Payload);
end;

function TTestEnvironment.IndexedDbAccess(Context: TObject): Integer;
begin
  Result := IndexedDbAllowed;
end;

function TTestEnvironment.IndexedDbExecute(Context: TObject; const Request: TBytes; out Reply: TBytes): Boolean;
begin
  Reply := FIndexedDb.Execute(FStorageClient, 'https://example.test', Request);
  Result := True;
end;

function TTestEnvironment.StartFetch(Context: TObject; const Request: TScriptFetchRequest;
  Sink: TScriptFetchSink): TObject;
var
  Delivery: TTestDelivery;
begin
  Delivery := TTestDelivery.Create;
  Delivery.Sink := Sink;
  Delivery.Url := Request.Url;
  FDeliveries.Add(Delivery);
  Result := Delivery;
end;

procedure TTestEnvironment.CancelFetch(Context: TObject; Handle: TObject);
begin
  TTestDelivery(Handle).Canceled := True;
end;

{ A module exporting add(i32, i32) -> i32. }
const
  SmallModule: array[0..40] of Byte = (0, 97, 115, 109, 1, 0, 0, 0, 1, 7, 1, 96, 2, 127, 127, 1, 127, 3, 2, 1, 0, 7,
    7, 1, 3, 97, 100, 100, 0, 0, 10, 9, 1, 7, 0, 32, 0, 32, 1, 106, 11);

function MediaTypeOfPath(const Path: string): string;
var
  Extension: string;
begin
  Extension := LowerCase(ExtractFileExt(Path));
  if Extension = '.wasm' then
    Result := 'application/wasm'
  else if Extension = '.js' then
    Result := 'text/javascript'
  else if Extension = '.json' then
    Result := 'application/json'
  else if (Extension = '.html') or (Extension = '.htm') then
    Result := 'text/html'
  else
    Result := 'text/plain';
end;

procedure TTestEnvironment.Deliver(Delivery: TTestDelivery);
const
  Json = '{"ok":true}';
  Origin = 'https://example.test';
var
  Headers: TScriptFetchHeaders;
  Body, Path: string;
begin
  Headers := nil;
  SetLength(Headers, 1);
  Headers[0].Name := 'Content-Type';
  Path := Copy(Delivery.Url, Length(Origin) + 1, MaxInt);
  if Pos('?', Path) > 0 then
    Path := Copy(Path, 1, Pos('?', Path) - 1);
  if Pos(Origin + '/', Delivery.Url) <> 1 then
    Delivery.Sink.Finished(False, 'no route')
  else
  begin
    if Pos('/data.json', Delivery.Url) > 0 then
    begin
      Headers[0].Value := 'application/json';
      Body := Json;
      Delivery.Sink.ResponseArrived(200, 'OK', Delivery.Url, 'basic', False, Headers);
    end
    else if (Path = '/module.wasm') or (Path = '/module-as-text.wasm') then
    begin
      if Path = '/module.wasm' then
        Headers[0].Value := 'application/wasm'
      else
        Headers[0].Value := 'text/plain';
      SetLength(Body, Length(SmallModule));
      Move(SmallModule[0], Body[1], Length(SmallModule));
      Delivery.Sink.ResponseArrived(200, 'OK', Delivery.Url, 'basic', False, Headers);
    end
    else if (FileRoot <> '') and (Pos('..', Path) = 0) and FileExists(FileRoot + Path) then
    begin
      Headers[0].Value := MediaTypeOfPath(Path);
      Body := ReadTextFile(FileRoot + Path);
      Delivery.Sink.ResponseArrived(200, 'OK', Delivery.Url, 'basic', False, Headers);
    end
    else
    begin
      Headers[0].Value := 'text/plain';
      Body := 'not found';
      Delivery.Sink.ResponseArrived(404, 'Not Found', Delivery.Url, 'basic', False, Headers);
    end;
    if not Delivery.Canceled and (Body <> '') then
      Delivery.Sink.DataArrived(@Body[1], Length(Body));
    if not Delivery.Canceled then
      Delivery.Sink.Finished(True, '');
  end;
end;

function TTestEnvironment.RunNextTimer(Context: TScriptContext): Boolean;
var
  Notice: TBytes;
  Index, Best: Integer;
  Delivery: TTestDelivery;
begin
  { Storage notices, then network results, come before timers. }
  if Length(FNotices) > 0 then
  begin
    Notice := FNotices[0];
    Delete(FNotices, 0, 1);
    Context.CallPlatform('onIndexedDbNotice', [Context.Engine.NewUint8Array(@Notice[0], Length(Notice))]);
    Context.PerformMicrotaskCheckpoint;
    Exit(True);
  end;
  if FDeliveries.Count > 0 then
  begin
    Delivery := TTestDelivery(FDeliveries[0]);
    FDeliveries.Delete(0);
    if not Delivery.Canceled then
      Deliver(Delivery);
    Delivery.Free;
    Context.PerformMicrotaskCheckpoint;
    Exit(True);
  end;
  Best := -1;
  for Index := 0 to High(Timers) do
    if Timers[Index].Active and ((Best < 0) or (Timers[Index].Due < Timers[Best].Due)) then
      Best := Index;
  if Best < 0 then
    Exit(False);
  Clock := Timers[Best].Due;
  if Timers[Best].Repeating then
    Timers[Best].Due := Clock + Timers[Best].Interval + 1
  else
    Timers[Best].Active := False;
  if Timers[Best].Context is TScriptContext then
    TScriptContext(Timers[Best].Context).FireTimer(Timers[Best].Id)
  else
    Context.FireTimer(Timers[Best].Id);
  Context.PerformMicrotaskCheckpoint;
  Result := True;
end;

procedure TTestEnvironment.FetchClassicScript(Context: TObject; Element: TElement; const Url, Charset: string;
  Mode: TScriptFetchMode);
var
  Index: Integer;
begin
  Index := Scripts.IndexOfName(Url);
  if Index < 0 then
  begin
    TScriptContext(Context).ScriptFetchFailed(Element);
    Exit;
  end;
  { Served at once (a parser-blocking one before the parser resumes). }
  TScriptContext(Context).ExecuteClassicScript(Scripts.ValueFromIndex[Index], Url, Element);
end;

procedure TTestEnvironment.Navigate(Context: TObject; const Url: string; ReplaceEntry: Boolean);
begin
  Navigations.Add(Url);
end;

procedure TTestEnvironment.HistoryChangeUrl(Context: TObject; const Url: string; ReplaceEntry: Boolean);
begin
  Navigations.Add('history ' + Url);
end;

function TTestEnvironment.ViewportWidth: Integer;
begin
  Result := 800;
end;

function TTestEnvironment.ViewportHeight: Integer;
begin
  Result := 600;
end;

{ The natives }

function TextArgument(R: TJsRealm; Args: PJsValueArray; ArgCount, Index: Integer): string;
begin
  if Index >= ArgCount then
    Exit('');
  Result := CurrentBed.Context.Engine.ToText(Args^[Index]);
end;

function NativeCheck(R: TJsRealm; const This: TJsValue; Args: PJsValueArray; ArgCount: Integer;
  Callee: TJsNativeFunction; const NewTarget: TJsValue): TJsValue;
var
  Passed: Boolean;
begin
  Passed := (ArgCount >= 2) and (Args^[1] = JsTrue);
  Check(Passed, CurrentBed.Name + ': ' + TextArgument(R, Args, ArgCount, 0));
  Result := JsUndefined;
end;

function NativeGc(R: TJsRealm; const This: TJsValue; Args: PJsValueArray; ArgCount: Integer;
  Callee: TJsNativeFunction; const NewTarget: TJsValue): TJsValue;
begin
  CurrentBed.Context.Engine.CollectGarbage;
  Web.Dom.CollectGarbage;
  Result := JsUndefined;
end;

{ The script heap's bytes in use (of every realm of the runtime). }
function NativeScriptHeapBytes(R: TJsRealm; const This: TJsValue; Args: PJsValueArray; ArgCount: Integer;
  Callee: TJsNativeFunction; const NewTarget: TJsValue): TJsValue;
begin
  Result := JsNumber(CurrentBed.Context.Engine.HeapBytes);
end;

function NativeLiveNodes(R: TJsRealm; const This: TJsValue; Args: PJsValueArray; ArgCount: Integer;
  Callee: TJsNativeFunction; const NewTarget: TJsValue): TJsValue;
begin
  Result := JsNumber(LiveNodeCount);
end;

function NativeWrapperCount(R: TJsRealm; const This: TJsValue; Args: PJsValueArray; ArgCount: Integer;
  Callee: TJsNativeFunction; const NewTarget: TJsValue): TJsValue;
begin
  Result := JsInteger(CurrentBed.Context.NodeWrapperCount);
end;

function NativeConsoleText(R: TJsRealm; const This: TJsValue; Args: PJsValueArray; ArgCount: Integer;
  Callee: TJsNativeFunction; const NewTarget: TJsValue): TJsValue;
begin
  Result := CurrentBed.Context.TextValue(CurrentBed.ConsoleText);
end;

function NativeClearConsole(R: TJsRealm; const This: TJsValue; Args: PJsValueArray; ArgCount: Integer;
  Callee: TJsNativeFunction; const NewTarget: TJsValue): TJsValue;
begin
  CurrentBed.FConsole.Clear;
  Result := JsUndefined;
end;

function TTestEnvironment.RequestFullscreen(Context: TObject; Enter: Boolean): TScriptPermission;
begin
  Result := ScreenModeAnswer;
end;

function TTestEnvironment.RequestPointerLock(Context: TObject; Lock: Boolean): TScriptPermission;
begin
  Result := ScreenModeAnswer;
end;

function TTestEnvironment.AudibleAutoplayAllowed(Context: TObject): Boolean;
begin
  Result := AudibleAutoplay;
end;

function TTestEnvironment.GetCookies(Context: TObject; const Url: string): string;
var
  Index: Integer;
begin
  Result := '';
  if Cookies = nil then
    Exit;
  for Index := 0 to Cookies.Count - 1 do
  begin
    if Result <> '' then
      Result := Result + '; ';
    if Cookies.Names[Index] = '' then
      Result := Result + Cookies.ValueFromIndex[Index]
    else
      Result := Result + Cookies[Index];
  end;
end;

procedure TTestEnvironment.SetCookie(Context: TObject; const Url, Cookie: string);
var
  Pair, Name, Value: string;
  Index: Integer;
  Expired: Boolean;
begin
  if Cookies = nil then
    Cookies := TStringList.Create;
  Pair := Cookie;
  if Pos(';', Pair) > 0 then
    Pair := Copy(Pair, 1, Pos(';', Pair) - 1);
  Pair := Trim(Pair);
  if Pos('=', Pair) > 0 then
  begin
    Name := Copy(Pair, 1, Pos('=', Pair) - 1);
    Value := Copy(Pair, Pos('=', Pair) + 1, MaxInt);
  end
  else
  begin
    Name := '';
    Value := Pair;
  end;
  Expired := Pos('1970', Cookie) > 0;
  Index := Cookies.IndexOfName(Name);
  if Expired then
  begin
    if Index >= 0 then
      Cookies.Delete(Index);
  end
  else if Index >= 0 then
    Cookies.ValueFromIndex[Index] := Value
  else
    Cookies.Add(Name + '=' + Value);
end;

function TTestEnvironment.ReadClipboard(Context: TObject; out Text: string): Boolean;
begin
  Text := ClipboardText;
  Result := True;
end;

function TTestEnvironment.WriteClipboard(Context: TObject; const Text: string): Boolean;
begin
  ClipboardText := Text;
  Result := True;
end;

procedure TTestEnvironment.MediaSessionChanged(Context: TObject; const State: string);
begin
  MediaSession := State;
end;

{ userEvent(target, event): Event dispatched at Target as the user's
  input would be (trusted: a keydown or mousedown activates the window).
  Either may be another realm's (a frame's); returns dispatchEvent's
  answer, undefined when they are not wrappers. }
function NativeUserEvent(R: TJsRealm; const This: TJsValue; Args: PJsValueArray; ArgCount: Integer;
  Callee: TJsNativeFunction; const NewTarget: TJsValue): TJsValue;
var
  TargetWrapper, EventWrapper: TBindingWrapper;
  Target: TEventTarget;
  Event: TEvent;
begin
  Result := JsUndefined;
  if ArgCount < 2 then
    Exit;
  TargetWrapper := CurrentBed.Context.WrapperOf(Args^[0]);
  EventWrapper := CurrentBed.Context.WrapperOf(Args^[1]);
  if (TargetWrapper = nil) or (EventWrapper = nil) then
    Exit;
  Target := TEventTarget(TargetWrapper.Binding.Context.Unwrap(Args^[0], InterfaceEventTarget));
  Event := TEvent(EventWrapper.Binding.Context.Unwrap(Args^[1], InterfaceEvent));
  if (Target = nil) or (Event = nil) then
    Exit;
  Event.Retain;
  try
    Event.IsTrusted := True;
    Result := JsBoolean(Target.DispatchEvent(Event));
  finally
    Event.Release;
  end;
end;

{ transientActivationDuration(milliseconds): how long an activation
  stays transient (5000 by default). }
function NativeTransientActivationDuration(R: TJsRealm; const This: TJsValue; Args: PJsValueArray;
  ArgCount: Integer; Callee: TJsNativeFunction; const NewTarget: TJsValue): TJsValue;
begin
  TransientActivationMilliseconds := StrToInt64Def(TextArgument(R, Args, ArgCount, 0), 5000);
  Result := JsUndefined;
end;

{ contentSecurityPolicy(text): the document is under the policy (as
  from a header, enforced). }
function NativeContentSecurityPolicy(R: TJsRealm; const This: TJsValue; Args: PJsValueArray; ArgCount: Integer;
  Callee: TJsNativeFunction; const NewTarget: TJsValue): TJsValue;
begin
  if CurrentBed.Client = nil then
  begin
    CurrentBed.Client := TFetchClient.Create;
    CurrentBed.Document.SecurityPolicy := CurrentBed.Client;
  end;
  CurrentBed.Client.Csp.AddFromField(TextArgument(R, Args, ArgCount, 0), CspEnforce);
  Result := JsUndefined;
end;

{ autoplayPolicy(allowed): whether media with sound may play before the
  user activated the window. }
function NativeAutoplayPolicy(R: TJsRealm; const This: TJsValue; Args: PJsValueArray; ArgCount: Integer;
  Callee: TJsNativeFunction; const NewTarget: TJsValue): TJsValue;
begin
  CurrentBed.Environment.AudibleAutoplay := (ArgCount > 0) and (Args^[0] = JsTrue);
  Result := JsUndefined;
end;

function NativeScreenModeAnswer(R: TJsRealm; const This: TJsValue; Args: PJsValueArray; ArgCount: Integer;
  Callee: TJsNativeFunction; const NewTarget: TJsValue): TJsValue;
var
  Answer: string;
begin
  Answer := TextArgument(R, Args, ArgCount, 0);
  if Answer = 'denied' then
    CurrentBed.Environment.ScreenModeAnswer := ScriptPermissionDenied
  else if Answer = 'unsupported' then
    CurrentBed.Environment.ScreenModeAnswer := ScriptPermissionUnsupported
  else
    CurrentBed.Environment.ScreenModeAnswer := ScriptPermissionGranted;
  Result := JsUndefined;
end;

function NativeEndScreenMode(R: TJsRealm; const This: TJsValue; Args: PJsValueArray; ArgCount: Integer;
  Callee: TJsNativeFunction; const NewTarget: TJsValue): TJsValue;
begin
  if TextArgument(R, Args, ArgCount, 0) = 'pointerlock' then
    CallPlatformCallback(CurrentBed.Context, 'onPointerLockEnded', [])
  else
    CallPlatformCallback(CurrentBed.Context, 'onFullscreenEnded', []);
  Result := JsUndefined;
end;

function NativeMediaSessionState(R: TJsRealm; const This: TJsValue; Args: PJsValueArray; ArgCount: Integer;
  Callee: TJsNativeFunction; const NewTarget: TJsValue): TJsValue;
begin
  Result := CurrentBed.Context.TextValue(CurrentBed.Environment.MediaSession);
end;

function NativeMediaSessionAction(R: TJsRealm; const This: TJsValue; Args: PJsValueArray; ArgCount: Integer;
  Callee: TJsNativeFunction; const NewTarget: TJsValue): TJsValue;
begin
  CallPlatformCallback(CurrentBed.Context, 'onMediaSessionAction',
    [CurrentBed.Context.TextValue(TextArgument(R, Args, ArgCount, 0))]);
  Result := JsUndefined;
end;

function NativeRunTimers(R: TJsRealm; const This: TJsValue; Args: PJsValueArray; ArgCount: Integer;
  Callee: TJsNativeFunction; const NewTarget: TJsValue): TJsValue;
var
  Count, Limit: Integer;
begin
  Count := 0;
  Limit := 1000;
  if ArgCount > 0 then
    Limit := Trunc(CurrentBed.Context.Engine.ToNumber(Args^[0]));
  while (Count < Limit) and CurrentBed.Environment.RunNextTimer(CurrentBed.Context) do
    Inc(Count);
  Result := JsInteger(Count);
end;

function NativeLastNavigation(R: TJsRealm; const This: TJsValue; Args: PJsValueArray; ArgCount: Integer;
  Callee: TJsNativeFunction; const NewTarget: TJsValue): TJsValue;
var
  Navigations: TStringList;
begin
  Navigations := CurrentBed.Environment.Navigations;
  if Navigations.Count = 0 then
    Exit(JsNull);
  Result := CurrentBed.Context.TextValue(Navigations[Navigations.Count - 1]);
end;

{ TTestBed }

constructor TTestBed.Create(const AName: string; const Html: string; const Url: string);
var
  Engine: TJsEngine;
  Global: TJsObject;
begin
  inherited Create;
  Name := AName;
  FConsole := TStringList.Create;
  Environment := TTestEnvironment.Create;
  Document := TDocument.CreateDocument(True);
  Document.Url := Url;
  Context := TScriptContext.Create(Document, Environment);
  Context.OnConsoleMessage := @ConsoleMessage;
  CurrentBed := Self;
  Engine := Context.Engine;
  Global := Engine.GlobalObject;
  Engine.DefineFunction(Global, 'check', @NativeCheck, 2);
  Engine.DefineFunction(Global, 'gc', @NativeGc, 0);
  Engine.DefineFunction(Global, 'liveNodes', @NativeLiveNodes, 0);
  Engine.DefineFunction(Global, 'scriptHeapBytes', @NativeScriptHeapBytes, 0);
  Engine.DefineFunction(Global, 'wrapperCount', @NativeWrapperCount, 0);
  Engine.DefineFunction(Global, 'consoleText', @NativeConsoleText, 0);
  Engine.DefineFunction(Global, 'clearConsole', @NativeClearConsole, 0);
  Engine.DefineFunction(Global, 'runTimers', @NativeRunTimers, 0);
  Engine.DefineFunction(Global, 'screenModeAnswer', @NativeScreenModeAnswer, 1);
  Engine.DefineFunction(Global, 'endScreenMode', @NativeEndScreenMode, 1);
  Engine.DefineFunction(Global, 'mediaSessionState', @NativeMediaSessionState, 0);
  Engine.DefineFunction(Global, 'mediaSessionAction', @NativeMediaSessionAction, 1);
  Engine.DefineFunction(Global, 'lastNavigation', @NativeLastNavigation, 0);
  Engine.DefineFunction(Global, 'userEvent', @NativeUserEvent, 2);
  Engine.DefineFunction(Global, 'transientActivationDuration', @NativeTransientActivationDuration, 1);
  Engine.DefineFunction(Global, 'autoplayPolicy', @NativeAutoplayPolicy, 1);
  Engine.DefineFunction(Global, 'contentSecurityPolicy', @NativeContentSecurityPolicy, 1);
  if Html = '' then
    Context.ParseDocument(DefaultHtml)
  else
    Context.ParseDocument(Html);
end;

destructor TTestBed.Destroy;
begin
  Context.Free;
  if Client <> nil then
    Document.SecurityPolicy := nil;
  Client.Free;
  Document.Release;
  Web.Dom.CollectGarbage;
  Environment.Free;
  FConsole.Free;
  if CurrentBed = Self then
    CurrentBed := nil;
  inherited Destroy;
end;

procedure TTestBed.ConsoleMessage(const Level, Text: string);
begin
  FConsole.Add(Level + ': ' + Text);
end;

function TTestBed.ConsoleText: string;
begin
  Result := FConsole.Text;
end;

procedure TTestBed.Run(const Source: string);
var
  After: TJsValue;
begin
  CurrentBed := Self;
  Context.ExecuteClassicScript(Source, Name, nil);
  { The event loop: the timers the script left, one task each. }
  while Environment.RunNextTimer(Context) do
    ;
  After := Context.Engine.GlobalObject.GetValue(Context.Engine.Realm, Context.Engine.Realm.Intern('after'));
  if JsIsCallable(After) then
  begin
    Context.CallFunction(After, JsUndefined, [], After, 'after');
    Context.PerformMicrotaskCheckpoint;
  end;
end;

function TTestBed.Evaluate(const Source: string): string;
var
  Value: TJsValue;
  ErrorText: string;
begin
  CurrentBed := Self;
  if Context.Engine.TryEvaluate(Source, Name, Value, ErrorText) then
    Result := Context.Engine.ToText(Value)
  else
    Result := 'error: ' + ErrorText;
end;

end.
