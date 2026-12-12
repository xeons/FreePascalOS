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
  Scripting for a page: the loader's script executor
  (Web.Loading.Scripts) and the bindings' environment
  (Web.ScriptEnvironment) over a navigable and its event loop.

    Executor := TPageScriptExecutor.Create(Page.Navigable);
    Page.Navigable.Executor := Executor;   // scripting on from the next document

  - Each document a loader starts gets a TScriptContext (its global and
    DOM wrappers) whose window is the loader's TWebWindow, so the
    loader's events (DOMContentLoaded, load, pageshow) and the script's
    listeners and handlers meet; it goes with the loader. document.
    readyState is the document's.
  - The loader prepares, fetches and orders script elements (parser-
    blocking, deferred, async, script-inserted in order) and hands each
    to ExecuteScript, which runs it in the document's context
    (document.currentScript, errors to the console, the microtask
    checkpoint); the context does not prepare scripts itself. While a
    parser-inserted script runs, document.write goes to the loader's
    parser.
  - After every task of the loop the contexts' microtasks run.
  - The environment: timers as the loop's delayed tasks (grouped by
    context, so they stop with its document); location, navigation and
    history through the navigable (pushState and replaceState change
    the entry's URL); prompts through events the web view answers; the
    viewport and pixel ratio from the resource sink's media environment;
    document.cookie through the network context's jar (HttpOnly
    cookies neither read nor written); the user agent and language.
}
unit Web.Script.PageScripting;

{$mode objfpc}
{$H+}

interface

uses
  SysUtils,
  Classes,
  Css.MediaQueries,
  Url.Records,
  Web.Dom,
  Web.EventLoop,
  Web.Storage,
  Web.IndexedDb.Service,
  Web.Script.PageStorage,
  Web.ScriptEnvironment,
  Web.Script.PageFetch,
  Web.Script.PageSockets,
  Web.Script.Layout,
  Web.Script.ImportMaps,
  Js.Engine,
  Web.Script.CodeSaving,
  Web.Bindings.Context,
  Web.Script.Context,
  Web.Loading.Scripts,
  Web.Navigation.Navigables;

type
  TScriptAlertEvent = procedure(const Message: string) of object;
  { window.print(): the host's print dialog. }
  TScriptPrintEvent = procedure of object;
  { window.open (Url absolute): True when the host opened something. }
  TScriptOpenWindowEvent = function(const Url, Target, Features: string; UserActivated: Boolean): Boolean of object;
  TScriptConfirmEvent = function(const Message: string): Boolean of object;
  { The system clipboard's text: False when there is none. }
  TScriptClipboardReadEvent = function(out Text: string): Boolean of object;
  TScriptClipboardWriteEvent = function(const Text: string): Boolean of object;
  { The top-level page's media session (TScriptEnvironment.MediaSessionChanged). }
  TScriptMediaSessionEvent = procedure(const State: string) of object;
  TScriptPromptEvent = function(const Message, Default: string; out Answer: string): Boolean of object;
  TScriptConsoleEvent = procedure(const Level, Text: string) of object;
  { Fullscreen or a pointer lock asked of the host (Web.ScriptEnvironment). }
  TScreenModeKind = (ScreenModeFullscreen, ScreenModePointerLock);
  TScriptScreenModeEvent = function(Kind: TScreenModeKind; Enter: Boolean): TScriptPermission of object;

  TPageScriptExecutor = class;

  TPageScriptEnvironment = class(TScriptEnvironment)
  private
    FExecutor: TPageScriptExecutor;
    FTimers: TList;
    FPendingTraversal: Integer;
    FUserAgent: string;
    FLocalStorage: TWebStorageRegistry;
    FOwnsLocalStorage: Boolean;
    FSessionStorage: TWebStorageRegistry;
    FSaveScheduled: Boolean;
    FSaveTask: QWord;
    FFetches: TScriptFetches;
    FSockets: TScriptWebSockets;
    FScreenWidth: Integer;
    FScreenHeight: Integer;
    FWorkerAgent: Boolean;
    FStorageService: TPageStorage;
    function StorageOrigin(Context: TObject): string;
    function PageStorage: TPageStorage;
    function GetIndexedDb: TIndexedDbBackend;
    procedure SetIndexedDb(Value: TIndexedDbBackend);
    function FindTimer(Context: TObject; TimerId: Integer): Integer;
    function LoaderOf(Context: TObject): TObject;
    procedure SetLocalStorage(Value: TWebStorageRegistry);
    procedure TraverseTask;
    procedure ReloadTask;
  public
    constructor Create(Executor: TPageScriptExecutor);
    destructor Destroy; override;
    { The timers of a context that stopped. }
    procedure ForgetContext(Context: TObject);
    procedure ForgetTimers;
    { The page's loop is going: the storage service lets go of it. }
    procedure DetachStorageLoop;
    procedure TimerDue(Context: TObject; TimerId, Milliseconds: Integer; Repeating: Boolean);
    function ManagesFrames: Boolean; override;
    function SupportsTimers: Boolean; override;
    procedure StartTimer(Context: TObject; TimerId: Integer; Milliseconds: Integer; Repeating: Boolean); override;
    procedure StopTimer(Context: TObject; TimerId: Integer); override;
    function LocationHref(Context: TObject): string; override;
    procedure Navigate(Context: TObject; const Url: string; ReplaceEntry: Boolean); override;
    procedure NavigateWithBody(Context: TObject; const Url, Body, ContentType: string); override;
    procedure Reload(Context: TObject); override;
    function HistoryLength(Context: TObject): Integer; override;
    procedure HistoryGo(Context: TObject; Delta: Integer); override;
    procedure HistoryChangeUrl(Context: TObject; const Url: string; ReplaceEntry: Boolean); override;
    procedure Alert(Context: TObject; const Message: string); override;
    procedure PrintRequested(Context: TObject); override;
    function OpenWindow(Context: TObject; const Url, Target, Features: string;
      UserActivated: Boolean): Boolean; override;
    function RequestFullscreen(Context: TObject; Enter: Boolean): TScriptPermission; override;
    function RequestPointerLock(Context: TObject; Lock: Boolean): TScriptPermission; override;
    function AudibleAutoplayAllowed(Context: TObject): Boolean; override;
    function ReadClipboard(Context: TObject; out Text: string): Boolean; override;
    function WriteClipboard(Context: TObject; const Text: string): Boolean; override;
    procedure MediaSessionChanged(Context: TObject; const State: string); override;
    function Confirm(Context: TObject; const Message: string): Boolean; override;
    function Prompt(Context: TObject; const Message, Default: string; out Answer: string): Boolean; override;
    function ViewportWidth: Integer; override;
    function ViewportHeight: Integer; override;
    function DevicePixelRatio: Double; override;
    function GetCookies(Context: TObject; const Url: string): string; override;
    procedure SetCookie(Context: TObject; const Url, Cookie: string); override;
    function UserAgent: string; override;
    function Language: string; override;
    function NavigationTiming(Context: TObject): TScriptNavigationTiming; override;
    function StorageArea(Context: TObject; Session: Boolean): TWebStorageArea; override;
    procedure StorageChanged(Context: TObject; Area: TWebStorageArea); override;
    function IndexedDbAccess(Context: TObject): Integer; override;
    function IndexedDbExecute(Context: TObject; const Request: TBytes; out Reply: TBytes): Boolean; override;
    function QueueScriptTask(Context: TObject; TaskId: Integer): Boolean; override;
    function MediaEnvironment: TCssMediaEnvironment; override;
    function ScreenWidth: Integer; override;
    function ScreenHeight: Integer; override;
    function RequestAnimationFrame(Context: TObject): Boolean; override;
    procedure SendBeacon(Context: TObject; const Url: string; const Body: TBytes; const ContentType: string); override;
    function StartFetch(Context: TObject; const Request: TScriptFetchRequest; Sink: TScriptFetchSink): TObject;
      override;
    procedure CancelFetch(Context: TObject; Handle: TObject); override;
    function WaitForFetch(Context: TObject; Handle: TObject): Boolean; override;
    { The external scripts of a script-created parser (document.open
      in a loaded page or a script-made frame): the loader's scheduler
      runs only its own parser's. }
    procedure FetchClassicScript(Context: TObject; Element: TElement; const Url, Charset: string;
      Mode: TScriptFetchMode); override;
    function LoadingContextOf(Context: TObject): TObject; override;
    function PrepareOpenedScript(Context: TObject; Element: TElement): Boolean; override;
    function IsWorkerAgent: Boolean; override;
    function SharedStorageBackend: TObject; override;
    function SupportsWebSockets: Boolean; override;
    function OpenWebSocket(Context: TObject; const Url: string; const Protocols: TStringArray;
      Sink: TScriptWebSocketSink): TObject; override;
    procedure SendWebSocket(Context: TObject; Handle: TObject; IsText: Boolean; const Data: TBytes); override;
    procedure CloseWebSocket(Context: TObject; Handle: TObject; Code: Word; const Reason: string); override;
    procedure ForgetWebSocket(Context: TObject; Handle: TObject); override;
    { Writes the local storage that changed. }
    procedure SaveStorage;
    property UserAgentText: string read FUserAgent write FUserAgent;
    { Set by a worker agent for its own window. }
    property WorkerAgent: Boolean read FWorkerAgent write FWorkerAgent;
    { Where localStorage lives (the host's, shared by its pages; the page
      keeps one in memory when none is set). }
    property LocalStorage: TWebStorageRegistry read FLocalStorage write SetLocalStorage;
    { Where IndexedDB, the Cache API and navigator.storage live (the
      host's service or its way to it, not owned; the page keeps a
      service in memory when none is set). }
    property IndexedDb: TIndexedDbBackend read GetIndexedDb write SetIndexedDb;
    { The screen in CSS pixels (0: the viewport's size). }
    property ScreenWidthValue: Integer read FScreenWidth write FScreenWidth;
    property ScreenHeightValue: Integer read FScreenHeight write FScreenHeight;
  end;

  { A context's module graph: specifiers resolved against the
    importing module's URL, module sources fetched through the loader
    (CORS, UTF-8). }
  TContextModules = class
  private
    FContext: TScriptContext;
    FLoader: TObject;
    FInlineCount: Integer;
    FImportMap: TImportMap;
    { The cryptographic nonce of each module of a graph whose root had
      one (HTML's script fetch options: a module's imports are fetched
      with its nonce, so a nonce-only CSP allows them); key, #1, nonce. }
    FNonces: TStringList;
    { The base URL of each inline module (the document's when it ran:
      its import.meta.url, what its specifiers resolve against and the
      URL the import map's scopes match); key, #1, base URL. }
    FInlineBases: TStringList;
    { Each module's importer (its fetch's referrer) and the referrer
      policy of its graph's script element: key, #1, value. }
    FImporters: TStringList;
    FPolicies: TStringList;
    function NonceOf(const Key: string): string;
    function BaseOf(const Key: string): string;
    procedure AddMeta(const Key: string; Meta: TJsObject);
    function Resolve(const Specifier, ReferrerKey: string; out Key: string): Boolean;
    function ResolveKey(const Specifier, ReferrerKey: string; out Key: string): Boolean;
    procedure Fetch(Request: TJsModuleFetch);
    procedure FetchDone(const Source: string; Success: Boolean; Data: TObject);
  public
    Stopped: Boolean;
    constructor Create(Context: TScriptContext; Loader: TObject);
    destructor Destroy; override;
    { Merges an import map's JSON into the document's. }
    procedure AddImportMap(const Source: string);
    { The integrity metadata the import maps give for a module's URL. }
    function IntegrityFor(const Url: string): string;
    { Runs a module script (Url '' for an inline one); Nonce: its
      element's, passed on to its imports. When its evaluation settles
      the platform fires Element's events (onModuleScriptSettled). }
    procedure Run(const Source, Url, Nonce: string; Element: TElement);
  end;

  TPageContextRecord = record
    Loader: TObject;
    Context: TScriptContext;
    Modules: TContextModules;
    Stopped: Boolean;
  end;

  TPageScriptExecutor = class(TScriptExecutor)
  private
    FNavigable: TNavigable;
    FLoop: TEventLoop;
    FEnvironment: TPageScriptEnvironment;
    FContexts: array of TPageContextRecord;
    { The code cache's writes (Web.Script.CodeSaving). }
    FCodeSaver: TScriptCodeSaver;
    FOnAlert: TScriptAlertEvent;
    FOnPrint: TScriptPrintEvent;
    FOnOpenWindow: TScriptOpenWindowEvent;
    FOnReadClipboard: TScriptClipboardReadEvent;
    FOnWriteClipboard: TScriptClipboardWriteEvent;
    FOnMediaSessionChanged: TScriptMediaSessionEvent;
    FOnConfirm: TScriptConfirmEvent;
    FOnPrompt: TScriptPromptEvent;
    FOnConsoleMessage: TScriptConsoleEvent;
    FOnScreenMode: TScriptScreenModeEvent;
    FAudibleAutoplayBlocked: Boolean;
    { The window that asked for each screen mode it has now. }
    FScreenModeContexts: array[TScreenModeKind] of TObject;
    function RequestScreenMode(Context: TObject; Kind: TScreenModeKind; Enter: Boolean): TScriptPermission;
    function IndexOfLoader(Loader: TObject): Integer;
    { Whether Context is one of the page's documents' and not stopped. }
    function LiveContext(Context: TObject): Boolean;
    { Drops the records of the frames' windows inside Context (they go
      with it). }
    procedure ForgetFramesOf(Context: TBindingContext);
    procedure MicrotaskCheckpoint(Sender: TObject);
    procedure ConsoleMessage(const Level, Text: string);
  public
    constructor Create(Navigable: TNavigable);
    destructor Destroy; override;
    { The page (and its loop) is about to go: tasks and the loop's hook
      are dropped; contexts still go with their loaders. }
    procedure Shutdown;
    function SupportsModules: Boolean; override;
    function ModuleIntegrity(Element: TElement; constref Url: TUrlRecord): string; override;
    procedure ExecuteScript(Script: TPendingScript); override;
    { Big external scripts are parsed on another thread (Web.Script.Preparations). }
    function PrepareClassicScript(Script: TPendingScript; Prepared: TScriptPreparedEvent): Boolean; override;
    procedure DocumentStarted(Loader: TObject); override;
    procedure DocumentTimed(Loader: TObject); override;
    procedure DocumentStopped(Loader: TObject); override;
    procedure DocumentFreed(Loader: TObject); override;
    procedure LoaderConsoleMessage(Loader: TObject; const Level, Text: string); override;
    { The live context of Document, nil if none. }
    function ContextOf(Document: TDocument): TScriptContext;
    function IsLiveContext(Context: TObject): Boolean;
    property Navigable: TNavigable read FNavigable;
    property Environment: TPageScriptEnvironment read FEnvironment;
    property OnAlert: TScriptAlertEvent read FOnAlert write FOnAlert;
    property OnPrint: TScriptPrintEvent read FOnPrint write FOnPrint;
    property OnOpenWindow: TScriptOpenWindowEvent read FOnOpenWindow write FOnOpenWindow;
    property OnConfirm: TScriptConfirmEvent read FOnConfirm write FOnConfirm;
    property OnReadClipboard: TScriptClipboardReadEvent read FOnReadClipboard write FOnReadClipboard;
    property OnWriteClipboard: TScriptClipboardWriteEvent read FOnWriteClipboard write FOnWriteClipboard;
    property OnMediaSessionChanged: TScriptMediaSessionEvent read FOnMediaSessionChanged write FOnMediaSessionChanged;
    property OnPrompt: TScriptPromptEvent read FOnPrompt write FOnPrompt;
    property OnConsoleMessage: TScriptConsoleEvent read FOnConsoleMessage write FOnConsoleMessage;
    { Fullscreen and pointer lock requests (nil: the host has neither). }
    property OnScreenMode: TScriptScreenModeEvent read FOnScreenMode write FOnScreenMode;
    { Media with sound waits for the user's activation of its window
      (muted media plays; play() is refused with NotAllowedError, and
      the autoplay attribute does nothing, until a click or key press),
      as Firefox's default "block audio" does. False: it plays at once. }
    property AudibleAutoplayBlocked: Boolean read FAudibleAutoplayBlocked write FAudibleAutoplayBlocked;
    { The host left a screen mode by itself: the window that had it hears
      (fullscreenchange, pointerlockchange). }
    procedure ScreenModeEnded(Kind: TScreenModeKind);
    { The host's media controls asked for a media session action (play,
      pause, previoustrack, nexttrack, stop...): Document's window runs
      its handler. }
    procedure MediaSessionAction(Document: TDocument; const Action: string);
    { A trusted, simple event at Document's window (beforeprint,
      afterprint), then a microtask checkpoint. }
    procedure FireWindowEvent(Document: TDocument; const EventType: string);
  end;

type
  TPageContextStartedHook = procedure(Context: TBindingContext);

var
  { Called when a document's context is ready, its loader known (the
    service workers make the window a client then). }
  PageContextStartedHook: TPageContextStartedHook;

const
{$ifdef CPUAARCH64}
  DefaultScriptUserAgent = 'Mozilla/5.0 (X11; FreePascalOS aarch64) AppleWebKit/537.36 (KHTML, like Gecko) libweb/1.0 ' +
    'Safari/537.36';
{$else}
  DefaultScriptUserAgent = 'Mozilla/5.0 (X11; FreePascalOS x86_64) AppleWebKit/537.36 (KHTML, like Gecko) libweb/1.0 ' +
    'Safari/537.36';
{$endif}

implementation

uses
  Web.Bindings.UrlResolution,
  Web.Profiling,
  Web.Dom.Events,
  Web.Script.Natives,
  DateUtils,
  Js.Values,
  Web.EventLoop.AnimationFrames,
  Web.Navigation.Windows,
  Web.Script.Frames,
  Web.Script.FrameNavigables,
  Web.Bindings.CrossOrigin,
  Web.Atoms,
  Url.Parser,
  Url.Origins,
  Http.Cookies,
  Web.Fetch.Requests,
  Web.Fetch.Transports,
  Web.Fetch.Fetcher,
  Web.Loading.Contexts,
  Web.EventLoop.Tasks,
  Js.PreparedScripts,
  Web.Script.CodeCache,
  Web.Script.Preparations,
  Web.Origins,
  Web.Html.Parser,
  Web.Loading.Documents;

type
  TScriptTimerRecord = class
  public
    Context: TObject;
    TimerId: Integer;
    Handle: QWord;
  end;

  TScriptTimerTask = class(TWebTask)
  public
    Environment: TPageScriptEnvironment;
    Context: TObject;
    TimerId: Integer;
    Milliseconds: Integer;
    Repeating: Boolean;
    procedure Run; override;
  end;

procedure TScriptTimerTask.Run;
begin
  Environment.TimerDue(Context, TimerId, Milliseconds, Repeating);
end;

function UnixTimeNow: Int64;
begin
  Result := DateTimeToUnix(LocalTimeToUniversal(Now));
end;

{ ---- the environment ---- }

constructor TPageScriptEnvironment.Create(Executor: TPageScriptExecutor);
begin
  inherited Create;
  FExecutor := Executor;
  FTimers := TList.Create;
  FUserAgent := DefaultScriptUserAgent;
  FSessionStorage := TWebStorageRegistry.Create('');
  FFetches := TScriptFetches.Create;
end;

destructor TPageScriptEnvironment.Destroy;
begin
  ForgetTimers;
  FTimers.Free;
  FFetches.Free;
  FSockets.Free;
  FStorageService.Free;
  SaveStorage;
  if FOwnsLocalStorage then
    FLocalStorage.Free;
  FSessionStorage.Free;
  inherited Destroy;
end;

function TPageScriptEnvironment.FindTimer(Context: TObject; TimerId: Integer): Integer;
var
  Index: Integer;
begin
  for Index := 0 to FTimers.Count - 1 do
    if (TScriptTimerRecord(FTimers[Index]).Context = Context) and (TScriptTimerRecord(FTimers[Index]).TimerId = TimerId) then
      Exit(Index);
  Result := -1;
end;

procedure TPageScriptEnvironment.ForgetContext(Context: TObject);
var
  Index: Integer;
begin
  for Index := FTimers.Count - 1 downto 0 do
    if TScriptTimerRecord(FTimers[Index]).Context = Context then
    begin
      TScriptTimerRecord(FTimers[Index]).Free;
      FTimers.Delete(Index);
    end;
  if FStorageService <> nil then
    FStorageService.ForgetContext(Context);
  if FExecutor.FLoop <> nil then
    FExecutor.FLoop.DiscardTasks(Context);
end;

procedure TPageScriptEnvironment.DetachStorageLoop;
begin
  if FStorageService <> nil then
    FStorageService.DetachLoop;
end;

procedure TPageScriptEnvironment.ForgetTimers;
var
  Index: Integer;
begin
  for Index := 0 to FTimers.Count - 1 do
  begin
    if FExecutor.FLoop <> nil then
      FExecutor.FLoop.CancelScheduledTask(TScriptTimerRecord(FTimers[Index]).Handle);
    TScriptTimerRecord(FTimers[Index]).Free;
  end;
  FTimers.Clear;
  if FExecutor.FLoop <> nil then
    FExecutor.FLoop.DiscardTasks(Self);
end;

function TPageScriptEnvironment.ManagesFrames: Boolean;
begin
  Result := True;
end;

function TPageScriptEnvironment.SupportsTimers: Boolean;
begin
  Result := True;
end;

procedure TPageScriptEnvironment.StartTimer(Context: TObject; TimerId: Integer; Milliseconds: Integer; Repeating: Boolean);
var
  Task: TScriptTimerTask;
  Timer: TScriptTimerRecord;
  Index: Integer;
begin
  Index := FindTimer(Context, TimerId);
  if Index >= 0 then
    StopTimer(Context, TimerId);
  if not FExecutor.IsLiveContext(Context) or (FExecutor.FLoop = nil) then
    Exit;
  Task := TScriptTimerTask.Create;
  Task.Environment := Self;
  Task.Context := Context;
  Task.TimerId := TimerId;
  Task.Milliseconds := Milliseconds;
  Task.Repeating := Repeating;
  Task.Source := TaskSourceTimer;
  Task.Group := Context;
  Timer := TScriptTimerRecord.Create;
  Timer.Context := Context;
  Timer.TimerId := TimerId;
  Timer.Handle := FExecutor.FLoop.ScheduleTask(Task, Milliseconds);
  FTimers.Add(Timer);
end;

procedure TPageScriptEnvironment.StopTimer(Context: TObject; TimerId: Integer);
var
  Index: Integer;
begin
  Index := FindTimer(Context, TimerId);
  if Index < 0 then
    Exit;
  if FExecutor.FLoop <> nil then
    FExecutor.FLoop.CancelScheduledTask(TScriptTimerRecord(FTimers[Index]).Handle);
  TScriptTimerRecord(FTimers[Index]).Free;
  FTimers.Delete(Index);
end;

procedure TPageScriptEnvironment.TimerDue(Context: TObject; TimerId, Milliseconds: Integer; Repeating: Boolean);
var
  Index: Integer;
begin
  Index := FindTimer(Context, TimerId);
  if Index < 0 then
    Exit;
  TScriptTimerRecord(FTimers[Index]).Free;
  FTimers.Delete(Index);
  if not FExecutor.IsLiveContext(Context) then
    Exit;
  { An interval comes again (the handler may clear it). }
  if Repeating then
    StartTimer(Context, TimerId, Milliseconds, True);
  TScriptContext(Context).FireTimer(TimerId);
end;

function TPageScriptEnvironment.LocationHref(Context: TObject): string;
begin
  if FExecutor.FNavigable <> nil then
    Result := FExecutor.FNavigable.CurrentUrlText
  else
    Result := DocumentUrlText(TBindingContext(Context).Document);
end;

procedure TPageScriptEnvironment.NavigateWithBody(Context: TObject; const Url, Body, ContentType: string);
var
  Target: TUrlRecord;
  Options: TNavigateOptions;
begin
  if not ParseUrl(Url, Target) then
    Exit;
  Options := DefaultNavigateOptions;
  Options.Source := FExecutor.FNavigable.Loader;
  Options.Method := 'POST';
  Options.Body := BytesOf(Body);
  Options.ContentType := ContentType;
  FExecutor.FNavigable.Navigate(Target, Options);
end;

procedure TPageScriptEnvironment.Navigate(Context: TObject; const Url: string; ReplaceEntry: Boolean);
var
  Target: TUrlRecord;
  Options: TNavigateOptions;
begin
  if not ParseUrl(Url, Target) or (Target.Scheme = 'javascript') then
    Exit;
  Options := DefaultNavigateOptions;
  Options.Replace := ReplaceEntry;
  Options.Source := FExecutor.FNavigable.Loader;
  FExecutor.FNavigable.Navigate(Target, Options);
end;

procedure TPageScriptEnvironment.ReloadTask;
begin
  FExecutor.FNavigable.Reload;
end;

procedure TPageScriptEnvironment.Reload(Context: TObject);
begin
  if FExecutor.FLoop <> nil then
    FExecutor.FLoop.QueueMethod(@ReloadTask, TaskSourceNavigation, Self);
end;

function TPageScriptEnvironment.HistoryLength(Context: TObject): Integer;
begin
  Result := FExecutor.FNavigable.History.Count;
end;

procedure TPageScriptEnvironment.TraverseTask;
var
  Delta: Integer;
begin
  Delta := FPendingTraversal;
  FPendingTraversal := 0;
  if Delta = 0 then
    FExecutor.FNavigable.Reload
  else
    FExecutor.FNavigable.Traverse(Delta);
end;

procedure TPageScriptEnvironment.HistoryGo(Context: TObject; Delta: Integer);
begin
  FPendingTraversal := Delta;
  if FExecutor.FLoop <> nil then
    FExecutor.FLoop.QueueMethod(@TraverseTask, TaskSourceHistoryTraversal, Self);
end;

procedure TPageScriptEnvironment.HistoryChangeUrl(Context: TObject; const Url: string; ReplaceEntry: Boolean);
var
  Target: TUrlRecord;
begin
  if ParseUrl(Url, Target) then
    FExecutor.FNavigable.ChangeUrlFromScript(Target, ReplaceEntry);
end;

function TPageScriptEnvironment.OpenWindow(Context: TObject; const Url, Target, Features: string;
  UserActivated: Boolean): Boolean;
begin
  Result := Assigned(FExecutor.FOnOpenWindow) and FExecutor.FOnOpenWindow(Url, Target, Features, UserActivated);
end;

function TPageScriptEnvironment.RequestFullscreen(Context: TObject; Enter: Boolean): TScriptPermission;
begin
  Result := FExecutor.RequestScreenMode(Context, ScreenModeFullscreen, Enter);
end;

function TPageScriptEnvironment.RequestPointerLock(Context: TObject; Lock: Boolean): TScriptPermission;
begin
  Result := FExecutor.RequestScreenMode(Context, ScreenModePointerLock, Lock);
end;

function TPageScriptEnvironment.AudibleAutoplayAllowed(Context: TObject): Boolean;
begin
  Result := not FExecutor.FAudibleAutoplayBlocked;
end;

function TPageScriptEnvironment.ReadClipboard(Context: TObject; out Text: string): Boolean;
begin
  Text := '';
  Result := Assigned(FExecutor.FOnReadClipboard) and FExecutor.FOnReadClipboard(Text);
end;

function TPageScriptEnvironment.WriteClipboard(Context: TObject; const Text: string): Boolean;
begin
  Result := Assigned(FExecutor.FOnWriteClipboard) and FExecutor.FOnWriteClipboard(Text);
end;

{ Only the top-level window's session reaches the host. }
procedure TPageScriptEnvironment.MediaSessionChanged(Context: TObject; const State: string);
begin
  { A frame's window has its frame's environment. }
  if Assigned(FExecutor.FOnMediaSessionChanged) and (Context is TBindingContext) and
    (TBindingContext(Context).Environment = Self) then
    FExecutor.FOnMediaSessionChanged(State);
end;

function TPageScriptExecutor.RequestScreenMode(Context: TObject; Kind: TScreenModeKind;
  Enter: Boolean): TScriptPermission;
begin
  if not Assigned(FOnScreenMode) then
    Exit(ScriptPermissionUnsupported);
  Result := FOnScreenMode(Kind, Enter);
  if Enter and (Result = ScriptPermissionGranted) then
    FScreenModeContexts[Kind] := Context
  else if not Enter then
    FScreenModeContexts[Kind] := nil;
end;

procedure TPageScriptExecutor.ScreenModeEnded(Kind: TScreenModeKind);
const
  Callbacks: array[TScreenModeKind] of string = ('onFullscreenEnded', 'onPointerLockEnded');
var
  Context: TObject;
begin
  Context := FScreenModeContexts[Kind];
  FScreenModeContexts[Kind] := nil;
  if (Context <> nil) and IsLiveContext(Context) then
    CallPlatformCallback(TBindingContext(Context), Callbacks[Kind], []);
end;

procedure TPageScriptExecutor.MediaSessionAction(Document: TDocument; const Action: string);
var
  Context: TScriptContext;
begin
  Context := ContextOf(Document);
  if (Context <> nil) and IsLiveContext(Context) then
    CallPlatformCallback(TBindingContext(Context), 'onMediaSessionAction', [TBindingContext(Context).TextValue(Action)]);
end;

procedure TPageScriptExecutor.FireWindowEvent(Document: TDocument; const EventType: string);
var
  Context: TScriptContext;
  Event: TEvent;
begin
  Context := ContextOf(Document);
  if (Context = nil) or (Context.Window = nil) then
    Exit;
  Event := TEvent.Create(EventType, False, False);
  try
    Event.TimeStamp := Now;
    Event.IsTrusted := True;
    Context.Window.DispatchEvent(Event);
  finally
    Event.Release;
  end;
  Context.PerformMicrotaskCheckpoint;
end;

procedure TPageScriptEnvironment.Alert(Context: TObject; const Message: string);
begin
  if Assigned(FExecutor.FOnAlert) then
    FExecutor.FOnAlert(Message);
end;

procedure TPageScriptEnvironment.PrintRequested(Context: TObject);
begin
  if Assigned(FExecutor.FOnPrint) then
    FExecutor.FOnPrint;
end;

function TPageScriptEnvironment.Confirm(Context: TObject; const Message: string): Boolean;
begin
  Result := Assigned(FExecutor.FOnConfirm) and FExecutor.FOnConfirm(Message);
end;

function TPageScriptEnvironment.Prompt(Context: TObject; const Message, Default: string; out Answer: string): Boolean;
begin
  Answer := '';
  Result := Assigned(FExecutor.FOnPrompt) and FExecutor.FOnPrompt(Message, Default, Answer);
end;

function TPageScriptEnvironment.ViewportWidth: Integer;
begin
  Result := Round(FExecutor.FNavigable.Sink.MediaEnvironment.Width);
end;

function TPageScriptEnvironment.ViewportHeight: Integer;
begin
  Result := Round(FExecutor.FNavigable.Sink.MediaEnvironment.Height);
end;

function TPageScriptEnvironment.DevicePixelRatio: Double;
begin
  Result := FExecutor.FNavigable.Sink.MediaEnvironment.Resolution;
  if Result <= 0 then
    Result := 1;
end;

{ The document of Context's site and partition for its cookies. }
function CookieAccessOf(Environment: TPageScriptEnvironment; Context: TObject;
  constref Url: TUrlRecord): TDocumentCookieAccess;
var
  Loader: TObject;
  Client: TFetchClient;
begin
  Loader := Environment.LoaderOf(Context);
  Client := nil;
  if Loader is TLoadingContext then
    Client := TLoadingContext(Loader).Client;
  Result := DocumentCookieAccessFor(Client, Url);
end;

function TPageScriptEnvironment.GetCookies(Context: TObject; const Url: string): string;
var
  Target: TUrlRecord;
begin
  Result := '';
  if not ParseUrl(Url, Target) then
    Exit;
  if (Target.Scheme <> 'http') and (Target.Scheme <> 'https') then
    Exit;
  Result := FExecutor.FNavigable.Fetcher.Network.DocumentCookie(Target, CookieAccessOf(Self, Context, Target));
end;

procedure TPageScriptEnvironment.SetCookie(Context: TObject; const Url, Cookie: string);
var
  Target: TUrlRecord;
begin
  if not ParseUrl(Url, Target) then
    Exit;
  if (Target.Scheme <> 'http') and (Target.Scheme <> 'https') then
    Exit;
  FExecutor.FNavigable.Fetcher.Network.SetDocumentCookie(Target, Cookie, CookieAccessOf(Self, Context, Target));
end;

function TPageScriptEnvironment.UserAgent: string;
begin
  Result := FUserAgent;
end;

function TPageScriptEnvironment.Language: string;
var
  Text: string;
  Stop: Integer;
begin
  Text := FExecutor.FNavigable.Fetcher.Network.AcceptLanguage;
  Stop := Pos(',', Text);
  if Stop > 0 then
    Text := Copy(Text, 1, Stop - 1);
  Stop := Pos(';', Text);
  if Stop > 0 then
    Text := Copy(Text, 1, Stop - 1);
  Result := Trim(Text);
  if Result = '' then
    Result := 'en-US';
end;

{$I Web.Script.PageServices.inc}

{ ---- modules ---- }

type
  TModuleFetchRequest = class
  public
    Request: TJsModuleFetch;
  end;

constructor TContextModules.Create(Context: TScriptContext; Loader: TObject);
begin
  inherited Create;
  FContext := Context;
  FLoader := Loader;
  FContext.Engine.ModuleResolver := @Resolve;
  FContext.Engine.ModuleFetcher := @Fetch;
  FContext.Engine.ModuleMetaHook := @AddMeta;
  FImportMap := TImportMap.Create;
  FNonces := TStringList.Create;
  FNonces.NameValueSeparator := #1;
  FInlineBases := TStringList.Create;
  FInlineBases.NameValueSeparator := #1;
  FImporters := TStringList.Create;
  FImporters.NameValueSeparator := #1;
  FPolicies := TStringList.Create;
  FPolicies.NameValueSeparator := #1;
end;

destructor TContextModules.Destroy;
begin
  FPolicies.Free;
  FImporters.Free;
  FInlineBases.Free;
  FNonces.Free;
  FImportMap.Free;
  inherited Destroy;
end;

const
  { The map's entries as text: scope (empty for "imports"), key and
    value (#2 when not a string), separated by #1, entries by #3; "!"
    and the message when it is not JSON. }
  FlattenImportMapSource =
    '(function (text) { var map; try { map = JSON.parse(text); } catch (e) { return "!" + e.message; }' +
    ' var out = [], own = Object.prototype.hasOwnProperty;' +
    ' function add(scope, table) { if (table === null || typeof table !== "object") return;' +
    '  for (var key in table) if (own.call(table, key))' +
    '   out.push(scope + "" + key + "" + (typeof table[key] === "string" ? table[key] : "")); }' +
    ' if (map === null || typeof map !== "object") return "!the import map is not an object";' +
    ' add("", map.imports);' +
    ' if (map.integrity !== null && typeof map.integrity === "object") add("\u0005", map.integrity);' +
    ' if (map.scopes !== null && typeof map.scopes === "object")' +
    '  for (var scope in map.scopes) if (own.call(map.scopes, scope)) add("\u0004" + scope, map.scopes[scope]);' +
    ' return out.join(""); })';

procedure TContextModules.AddImportMap(const Source: string);
var
  Flatten, Value: TJsValue;
  Text: string;
  Entries, Parts: TStringArray;
  Index: Integer;
  Base: TUrlRecord;
begin
  Base := TDocumentLoader(FLoader).BaseUrl;
  try
    Flatten := FContext.Engine.EvaluateBuiltin(FlattenImportMapSource, 'importmap');
    Value := FContext.Engine.Call(Flatten, JsUndefined, [FContext.Engine.NewString(Source)]);
    Text := FContext.Engine.ToText(Value);
  except
    on Error: EJsError do
    begin
      FContext.Console('error', 'Uncaught ' + Error.Message);
      Exit;
    end;
  end;
  if Copy(Text, 1, 1) = '!' then
  begin
    FContext.Console('error', 'Uncaught SyntaxError: import map: ' + Copy(Text, 2, MaxInt));
    Exit;
  end;
  if Text = '' then
    Exit;
  Entries := Text.Split([#3]);
  FImportMap.BeginMap;
  for Index := 0 to High(Entries) do
  begin
    Parts := Entries[Index].Split([#1]);
    { The integrity section's (#5; only strings count), a scope's: its
      key after #4 (it may be ""). }
    if (Length(Parts) = 3) and (Parts[0] = #5) then
    begin
      if Parts[2] <> #2 then
        FImportMap.AddIntegrity(Parts[1], Parts[2], Base);
    end
    else if (Length(Parts) = 3) and (Copy(Parts[0], 1, 1) = #4) then
      FImportMap.AddEntry(Copy(Parts[0], 2, MaxInt), Parts[1], Parts[2], Parts[2] <> #2, Base, True)
    else if Length(Parts) = 3 then
      FImportMap.AddEntry(Parts[0], Parts[1], Parts[2], Parts[2] <> #2, Base);
  end;
end;

function TContextModules.IntegrityFor(const Url: string): string;
begin
  Result := FImportMap.IntegrityFor(Url);
end;

function TContextModules.NonceOf(const Key: string): string;
begin
  if FNonces.Count = 0 then
    Exit('');
  Result := FNonces.Values[Key];
end;

function TContextModules.BaseOf(const Key: string): string;
var
  Index: Integer;
begin
  Result := Key;
  if Pos('#module', Key) = 0 then
    Exit;
  Index := FInlineBases.IndexOfName(Key);
  if Index >= 0 then
    Result := FInlineBases.ValueFromIndex[Index];
end;

procedure TContextModules.AddMeta(const Key: string; Meta: TJsObject);
var
  Realm: TJsRealm;
begin
  if BaseOf(Key) = Key then
    Exit;
  Realm := FContext.Engine.Realm;
  Meta.DefineData(Realm, Realm.Intern('url'), Realm.NewString(BaseOf(Key)));
end;

function TContextModules.Resolve(const Specifier, ReferrerKey: string; out Key: string): Boolean;
begin
  Result := ResolveKey(Specifier, ReferrerKey, Key);
  if Result and (NonceOf(ReferrerKey) <> '') and (FNonces.IndexOfName(Key) < 0) then
    FNonces.Add(Key + #1 + NonceOf(ReferrerKey));
  if Result and (ReferrerKey <> '') and (FImporters.IndexOfName(Key) < 0) then
  begin
    FImporters.Add(Key + #1 + BaseOf(ReferrerKey));
    if FPolicies.IndexOfName(ReferrerKey) >= 0 then
      FPolicies.Add(Key + #1 + FPolicies.Values[ReferrerKey]);
  end;
end;

function TContextModules.ResolveKey(const Specifier, ReferrerKey: string; out Key: string): Boolean;
var
  Base, Target: TUrlRecord;
  Referrer: string;
begin
  Key := '';
  { An inline module resolves against its base URL, also for the map's
    scopes. }
  Referrer := BaseOf(ReferrerKey);
  if (Referrer = '') or not ParseUrl(Referrer, Base) then
  begin
    Base := TDocumentLoader(FLoader).BaseUrl;
    Referrer := SerializeUrl(Base);
  end;
  if not FImportMap.IsEmpty then
  begin
    Result := FImportMap.Resolve(Specifier, Referrer, Base, Key) = ImportResolved;
    Exit;
  end;
  { Without an import map a bare specifier resolves only as a URL. }
  Result := ParseUrlLike(Specifier, Base, Target);
  if Result then
  begin
    Key := SerializeUrl(Target);
    FImportMap.NoteResolved(Referrer, Key);
  end;
end;

procedure TContextModules.Fetch(Request: TJsModuleFetch);
var
  Target: TUrlRecord;
  Pending: TModuleFetchRequest;
begin
  if Stopped or not ParseUrl(Request.Key, Target) then
  begin
    Request.Fail('cannot load ' + Request.Key);
    Exit;
  end;
  Pending := TModuleFetchRequest.Create;
  Pending.Request := Request;
  TDocumentLoader(FLoader).Scripts.FetchScript(Target, True, @FetchDone, Pending, NonceOf(Request.Key),
    FImportMap.IntegrityFor(Request.Key), FImporters.Values[Request.Key], FPolicies.Values[Request.Key]);
end;

procedure TContextModules.FetchDone(const Source: string; Success: Boolean; Data: TObject);
var
  Request: TJsModuleFetch;
begin
  Request := TModuleFetchRequest(Data).Request;
  Data.Free;
  if Success and not Stopped then
    Request.Succeed(Source)
  else
    Request.Fail('cannot load ' + Request.Key);
  if not Stopped then
    FContext.PerformMicrotaskCheckpoint;
end;

procedure TContextModules.Run(const Source, Url, Nonce: string; Element: TElement);
var
  Key: string;
  Evaluation, Started: TJsValue;
  Handle, StartedHandle: Integer;
begin
  Key := Url;
  if Key = '' then
  begin
    Inc(FInlineCount);
    Key := TDocumentLoader(FLoader).Document.Url + '#module' + IntToStr(FInlineCount);
    FInlineBases.Add(Key + #1 + SerializeUrl(TDocumentLoader(FLoader).BaseUrl));
  end;
  if (Element <> nil) and Element.HasAttributeAtom(Atomize('referrerpolicy')) and (FPolicies.IndexOfName(Key) < 0) then
    FPolicies.Add(Key + #1 + Element.AttributeValueOf(Atomize('referrerpolicy')));
  if (Nonce <> '') and (FNonces.IndexOfName(Key) < 0) then
    FNonces.Add(Key + #1 + Nonce);
  { EnterScript arms the slow script watchdog; LeaveScript runs the
    microtask checkpoint. }
  FContext.EnterScript;
  try
    SetPhaseDetail(Key);
    try
      Evaluation := FContext.Engine.StartModule(Source, Key, Started);
      Handle := FContext.Engine.Protect(Evaluation);
      StartedHandle := FContext.Engine.Protect(Started);
      try
        { The document's load event waits until the graph loaded and the
          module's evaluation started (not for a top-level await; the
          platform's natives.moduleScriptSettled ends the delay). }
        TDocumentLoader(FLoader).DelayLoad;
        if not FContext.CallPlatform('onModuleScriptSettled', [FContext.WrapNode(Element), Evaluation,
          JsBoolean(Url <> ''), Started]) then
        begin
          TDocumentLoader(FLoader).UndelayLoad;
          FContext.Console('warn', 'module script events are not available');
        end;
      finally
        FContext.Engine.Unprotect(StartedHandle);
        FContext.Engine.Unprotect(Handle);
      end;
    except
      on Error: EJsError do
        FContext.Console('error', 'Uncaught ' + Error.Message);
    end;
  finally
    FContext.LeaveScript;
  end;
end;

{ ---- the executor ---- }

constructor TPageScriptExecutor.Create(Navigable: TNavigable);
begin
  inherited Create;
  FNavigable := Navigable;
  FLoop := Navigable.Loop;
  FEnvironment := TPageScriptEnvironment.Create(Self);
  FCodeSaver := TScriptCodeSaver.Create(FLoop);
  FLoop.OnMicrotaskCheckpoint := @MicrotaskCheckpoint;
end;

destructor TPageScriptExecutor.Destroy;
var
  Index: Integer;
begin
  Shutdown;
  for Index := 0 to High(FContexts) do
  begin
    FEnvironment.ForgetContext(FContexts[Index].Context);
    FContexts[Index].Modules.Free;
  end;
  { Top-level contexts free their frames' windows. }
  for Index := 0 to High(FContexts) do
    if FContexts[Index].Context.ParentContext = nil then
      FContexts[Index].Context.Free;
  FContexts := nil;
  FEnvironment.Free;
  FCodeSaver.Free;
  inherited Destroy;
end;

procedure TPageScriptExecutor.Shutdown;
var
  Index: Integer;
begin
  if FLoop = nil then
    Exit;
  FCodeSaver.Shutdown;
  for Index := 0 to High(FContexts) do
    FEnvironment.ForgetContext(FContexts[Index].Context);
  FEnvironment.ForgetTimers;
  FEnvironment.DetachStorageLoop;
  if TMethod(FLoop.OnMicrotaskCheckpoint).Data = Pointer(Self) then
    FLoop.OnMicrotaskCheckpoint := nil;
  FLoop := nil;
end;

function TPageScriptExecutor.ModuleIntegrity(Element: TElement; constref Url: TUrlRecord): string;
var
  Index: Integer;
begin
  Result := '';
  for Index := 0 to High(FContexts) do
    if (FContexts[Index].Context.Document = Element.NodeDocument) and not FContexts[Index].Stopped and
      (FContexts[Index].Modules <> nil) then
      Exit(FContexts[Index].Modules.IntegrityFor(SerializeUrl(Url)));
end;

function TPageScriptExecutor.SupportsModules: Boolean;
begin
  Result := True;
end;

function TPageScriptExecutor.IndexOfLoader(Loader: TObject): Integer;
var
  Index: Integer;
begin
  for Index := 0 to High(FContexts) do
    if FContexts[Index].Loader = Loader then
      Exit(Index);
  Result := -1;
end;

function TPageScriptExecutor.IsLiveContext(Context: TObject): Boolean;
var
  Index: Integer;
  Top: TObject;
begin
  { An isolated world lives with its page's world. }
  if (Context is TBindingContext) and TBindingContext(Context).IsolatedWorld then
    Context := TBindingContext(Context).PageWorld;
  Top := Context;
  for Index := 0 to High(FContexts) do
    if FContexts[Index].Context = Context then
      Exit(not FContexts[Index].Stopped);
  { A frame's window lives while it is open and its page does. }
  if (Context is TBindingContext) and not TBindingContext(Context).Closed then
    Top := TBindingContext(Context).TopContext;
  if Top = Context then
    Exit(False);
  for Index := 0 to High(FContexts) do
    if (FContexts[Index].Context = Top) and not FContexts[Index].Stopped then
      Exit(True);
  Result := False;
end;

function TPageScriptExecutor.ContextOf(Document: TDocument): TScriptContext;
var
  Index: Integer;
begin
  for Index := 0 to High(FContexts) do
    if (FContexts[Index].Context.Document = Document) and not FContexts[Index].Stopped then
      Exit(FContexts[Index].Context);
  Result := nil;
end;

procedure TPageScriptExecutor.ConsoleMessage(const Level, Text: string);
begin
  if Assigned(FOnConsoleMessage) then
    FOnConsoleMessage(Level, Text);
end;

procedure TPageScriptExecutor.DocumentStarted(Loader: TObject);
var
  DocumentLoader: TDocumentLoader;
  Context, ParentContext: TScriptContext;
  Child: TNavigable;
  FrameEnvironment: TNavigableFrameEnvironment;
begin
  if IndexOfLoader(Loader) >= 0 then
    Exit;
  DocumentLoader := TDocumentLoader(Loader);
  Child := nil;
  if (DocumentLoader.Window <> nil) and (DocumentLoader.Window.Navigable is TNavigable) and
     (TNavigable(DocumentLoader.Window.Navigable).Parent <> nil) then
    Child := TNavigable(DocumentLoader.Window.Navigable);
  if Child <> nil then
  begin
    { A frame's document: a realm in its parent's engine (objects pass
      between them), with the child navigable's window. }
    ParentContext := ContextOf(Child.Container.NodeDocument);
    FrameEnvironment := TNavigableFrameEnvironment.Create(FEnvironment, ParentContext, Child, DocumentLoader.Document);
    if ParentContext <> nil then
      Context := TScriptContext.CreateFrame(DocumentLoader.Document, FrameEnvironment, ParentContext, Child.Container,
        DocumentLoader.Window)
    else
      Context := TScriptContext.Create(DocumentLoader.Document, FrameEnvironment, DocumentLoader.Window);
    Context.OwnsEnvironment := True;
    if Child.FrameName <> '' then
      Context.SetSingleton(SingletonWindowName, Context.TextValue(Child.FrameName));
    if ParentContext <> nil then
      UpdateFrameIndices(ParentContext);
  end
  else
    Context := TScriptContext.Create(DocumentLoader.Document, FEnvironment, DocumentLoader.Window);
  Context.PreparesScripts := False;
  Context.ReadyStateFromDocument := True;
  Context.OnConsoleMessage := @ConsoleMessage;
  SetLength(FContexts, Length(FContexts) + 1);
  FContexts[High(FContexts)].Loader := Loader;
  FContexts[High(FContexts)].Context := Context;
  FContexts[High(FContexts)].Modules := TContextModules.Create(Context, Loader);
  FContexts[High(FContexts)].Stopped := False;
  if Assigned(PageContextStartedHook) then
    PageContextStartedHook(Context);
end;

procedure TPageScriptExecutor.DocumentTimed(Loader: TObject);
var
  Index: Integer;
begin
  Index := IndexOfLoader(Loader);
  if Index >= 0 then
    FContexts[Index].Context.SetTimeOrigin(TDocumentLoader(Loader).Times.NavigationStart);
end;

procedure TPageScriptExecutor.LoaderConsoleMessage(Loader: TObject; const Level, Text: string);
begin
  ConsoleMessage(Level, Text);
end;

procedure TPageScriptExecutor.DocumentStopped(Loader: TObject);
var
  Index: Integer;
begin
  Index := IndexOfLoader(Loader);
  if (Index < 0) or FContexts[Index].Stopped then
    Exit;
  FEnvironment.FFetches.CancelLoader(TDocumentLoader(Loader));
  if FEnvironment.FSockets <> nil then
    FEnvironment.FSockets.CancelLoader(TDocumentLoader(Loader));
  FContexts[Index].Stopped := True;
  FContexts[Index].Modules.Stopped := True;
  FContexts[Index].Context.AttachParser(nil);
  FCodeSaver.SaveContext(FContexts[Index].Context);
  FEnvironment.ForgetContext(FContexts[Index].Context);
  { A frame's window closes when its document is left (contentWindow is
      the next document's). }
  if FContexts[Index].Context.Environment is TNavigableFrameEnvironment then
    TNavigableFrameEnvironment(FContexts[Index].Context.Environment).Disconnect;
  if FContexts[Index].Context.ParentContext <> nil then
  begin
    FContexts[Index].Context.Close;
    { The parent's frame indices, if it is still one of the page's
      running documents (in a page's teardown it may have gone first). }
    if LiveContext(FContexts[Index].Context.ParentContext) then
      UpdateFrameIndices(FContexts[Index].Context.ParentContext);
  end;
end;

function TPageScriptExecutor.LiveContext(Context: TObject): Boolean;
var
  Index: Integer;
begin
  for Index := 0 to High(FContexts) do
    if FContexts[Index].Context = Context then
      Exit(not FContexts[Index].Stopped);
  Result := False;
end;

procedure TPageScriptExecutor.ForgetFramesOf(Context: TBindingContext);
var
  Index: Integer;
  Walk: TBindingContext;
  Inside: Boolean;
begin
  Index := High(FContexts);
  while Index >= 0 do
  begin
    Walk := FContexts[Index].Context.ParentContext;
    Inside := False;
    while Walk <> nil do
    begin
      if Walk = Context then
      begin
        Inside := True;
        Break;
      end;
      Walk := Walk.ParentContext;
    end;
    if Inside then
    begin
      FEnvironment.ForgetContext(FContexts[Index].Context);
      { Its loader (and the window it shares with the navigable) goes with
        the outer document, and DocumentFreed no longer finds it: the
        context keeps a window of its own, as its parent frees it later. }
      FContexts[Index].Context.DetachWindow;
      FContexts[Index].Context.Close;
      FContexts[Index].Modules.Free;
      FContexts[Index] := FContexts[High(FContexts)];
      SetLength(FContexts, Length(FContexts) - 1);
      if Index > High(FContexts) then
        Index := High(FContexts);
      Continue;
    end;
    Dec(Index);
  end;
end;

procedure TPageScriptExecutor.DocumentFreed(Loader: TObject);
var
  Index: Integer;
  Context: TScriptContext;
begin
  Index := IndexOfLoader(Loader);
  if Index < 0 then
    Exit;
  Context := FContexts[Index].Context;
  FCodeSaver.SaveContext(Context);
  FContexts[Index].Modules.Free;
  FContexts[Index] := FContexts[High(FContexts)];
  SetLength(FContexts, Length(FContexts) - 1);
  FEnvironment.ForgetContext(Context);
  { The frames' windows inside go with this context (their parent frees
    them, after its engine). }
  ForgetFramesOf(Context);
  if Context.ParentContext <> nil then
  begin
    { The loader's window goes now; the window lives on (its parent
      frees it). }
    Context.DetachWindow;
    Context.Close;
  end
  else
    Context.Free;
end;

procedure TPageScriptExecutor.ExecuteScript(Script: TPendingScript);
var
  Modules: TContextModules;
  Index: Integer;
  Context: TScriptContext;
  DocumentLoader: TDocumentLoader;
  Parser: THtmlParser;
  Url: string;
  Preparation: TScriptPreparation;
  Prepared: TJsPreparedScript;
begin
  Context := nil;
  DocumentLoader := nil;
  Modules := nil;
  for Index := 0 to High(FContexts) do
    if (FContexts[Index].Context.Document = Script.Element.NodeDocument) and not FContexts[Index].Stopped then
    begin
      Context := FContexts[Index].Context;
      DocumentLoader := TDocumentLoader(FContexts[Index].Loader);
      Modules := FContexts[Index].Modules;
    end;
  if Context = nil then
    Exit;
  if Script.External then
    Url := SerializeUrl(Script.Url)
  else
    Url := '';
  if Script.Kind = ScriptModule then
  begin
    Context.BeginIgnoringDestructiveWrites;
    try
      Modules.Run(Script.Source, Url, Script.Element.CryptographicNonce, Script.Element);
    finally
      Context.EndIgnoringDestructiveWrites;
    end;
    Exit;
  end;
  if Script.Kind = ScriptImportMap then
  begin
    Modules.AddImportMap(Script.Source);
    Exit;
  end;
  if Script.Kind <> ScriptClassic then
    Exit;
  Parser := nil;
  if not DocumentLoader.ParsingDone then
  begin
    Context.AttachParser(DocumentLoader.Parser);
    if Script.ParsingBlocking and (DocumentLoader.Parser <> nil) and DocumentLoader.Parser.Paused then
      Parser := DocumentLoader.Parser;
  end;
  if Parser <> nil then
    Parser.BeginPendingScript;
  Preparation := PreparationOf(Script);
  Prepared := nil;
  if Preparation <> nil then
    Prepared := Preparation.Prepared;
  try
    Context.ExecuteClassicScript(Script.Source, Url, Script.Element, False, Prepared);
  finally
    if Parser <> nil then
      Parser.EndPendingScript;
    Context.AttachParser(nil);
  end;
  if (Prepared <> nil) and Prepared.UsedCache then
    InterLockedIncrement(ScriptCodeUses);
  if (Prepared <> nil) and (Prepared.KeptCode >= 0) then
  begin
    FCodeSaver.Add(Context, Context.Engine, Prepared.KeptCode, Preparation.Store, Preparation.Url,
      Preparation.Digest, Prepared.UsedCache, Prepared.CompiledCount);
    Prepared.KeptCode := -1;
  end;
end;

function TPageScriptExecutor.PrepareClassicScript(Script: TPendingScript; Prepared: TScriptPreparedEvent): Boolean;
begin
  Result := Script.External and StartScriptPreparation(FLoop, Script, Prepared);
end;

procedure TPageScriptExecutor.MicrotaskCheckpoint(Sender: TObject);
var
  Index: Integer;
begin
  for Index := 0 to High(FContexts) do
    if not FContexts[Index].Stopped then
      FContexts[Index].Context.PerformMicrotaskCheckpoint;
end;

end.
