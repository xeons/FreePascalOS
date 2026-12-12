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
  What scripts need from the rest of the engine that the bindings do not
  do themselves: the event loop (timers, tasks), fetching scripts,
  navigation and session history, user prompts, the viewport, cookies.
  The loader and event loop subclass TScriptEnvironment and hand it to
  the script context (TScriptContext.Create).

  Nothing here pretends: a hook the environment does not implement
  raises EScriptEnvironmentUnsupported, which scripts see as a
  NotSupportedError DOMException, and the timers exist on the window
  only when SupportsTimers says so.

  Calls back into the script context (Web.Script.Context):
    FireTimer(TimerId)            when a timer is due (as a task); the
                                  context runs its handler, then the
                                  microtask checkpoint
    ExecuteClassicScript(...)     a fetched script, to run now
    ScriptFetchFailed(Element)    a script that could not be fetched
    PerformMicrotaskCheckpoint    after each task the loop runs
    Parser.Resume                 after a parser-blocking script ran
}
unit Web.ScriptEnvironment;

{$mode objfpc}
{$H+}

interface

uses
  SysUtils,
  Css.MediaQueries,
  Web.Dom,
  Web.Storage;

const
  { TScriptEnvironment.IndexedDbAccess }
  IndexedDbNone = 0;
  IndexedDbAllowed = 1;
  IndexedDbDenied = 2;

type
  EScriptEnvironmentUnsupported = class(Exception);

  { How a classic script waits (the HTML Standard's script preparation):
    ParserBlocking stops the parser until it ran (the context's parser
    host has paused it); Deferred runs after parsing, in order; InOrder
    is a script-inserted one with async=false; Async runs when it is
    there. }
  TScriptFetchMode = (ScriptFetchParserBlocking, ScriptFetchDeferred, ScriptFetchInOrder, ScriptFetchAsync);

  { Navigation Timing's moments of the current document, as
    GetTickCount64 milliseconds (0: not yet, or unknown). }
  TScriptNavigationTiming = record
    { 'navigate', 'reload' or 'back_forward'. }
    Kind: string;
    RedirectCount: Integer;
    NavigationStart, FetchStart, RequestStart, ResponseStart, ResponseEnd: QWord;
    DomInteractive, DomContentLoadedEventStart, DomContentLoadedEventEnd, DomComplete: QWord;
    LoadEventStart, LoadEventEnd: QWord;
    { 'http/1.1', 'h2', 'h3' or ''. }
    NextHopProtocol: string;
    TransferSize, EncodedBodySize, DecodedBodySize: Int64;
    ResponseStatus: Integer;
  end;

  TScriptFetchHeader = record
    Name: string;
    Value: string;
  end;
  TScriptFetchHeaders = array of TScriptFetchHeader;

  { A fetch() or XMLHttpRequest request (Fetch Standard 5.4: the
    enumerations as their IDL strings). }
  TScriptFetchRequest = record
    Method: string;
    Url: string;
    Headers: TScriptFetchHeaders;
    Body: TBytes;
    HasBody: Boolean;
    { 'same-origin', 'no-cors' or 'cors'. }
    Mode: string;
    { 'omit', 'same-origin' or 'include'. }
    Credentials: string;
    Cache: string;
    { 'follow', 'error' or 'manual'. }
    Redirect: string;
    { 'about:client', 'no-referrer' or a URL. }
    Referrer: string;
    ReferrerPolicy: string;
    Priority: string;
    Destination: string;
    Integrity: string;
    Keepalive: Boolean;
    { A synchronous XMLHttpRequest's (WaitForFetch will wait for it). }
    Synchronous: Boolean;
  end;

  { Where a script fetch's results go, on the page thread and never from
    inside StartFetch: ResponseArrived once (unless the fetch fails
    first), DataArrived per piece of the body, then Finished once. }
  TScriptFetchSink = class
  public
    { ResponseType: 'basic', 'cors' or 'opaque' (status 0 and no
      headers then); Headers are the ones script may read. }
    procedure ResponseArrived(Status: Integer; const StatusText, Url, ResponseType: string; Redirected: Boolean;
      const Headers: TScriptFetchHeaders); virtual; abstract;
    procedure DataArrived(Data: Pointer; Count: PtrUInt); virtual; abstract;
    procedure Finished(Success: Boolean; const ErrorText: string); virtual; abstract;
  end;

  { A WebSocket's events, on the page thread and never from inside
    OpenWebSocket: Opened (or nothing when it fails), each message,
    bytes that went out (bufferedAmount), the server's close frame, and
    Closed once at the end (Failed: an error event goes first). }
  TScriptWebSocketSink = class
  public
    procedure Opened(const Protocol, Extensions: string); virtual; abstract;
    procedure MessageArrived(IsText: Boolean; const Data: TBytes); virtual; abstract;
    procedure BytesSent(Count: QWord); virtual; abstract;
    procedure CloseReceived; virtual; abstract;
    procedure Closed(WasClean: Boolean; Code: Word; const Reason: string; Failed: Boolean); virtual; abstract;
  end;

  { What script asks of the layout (CSSOM View, getComputedStyle), in
    CSS pixels; whoever lays the document out answers (the web view),
    bringing its layout up to date first. Positions are in the
    document's coordinates (the initial containing block's origin). }
  TScriptRect = record
    X, Y, Width, Height: Double;
  end;
  TScriptRectArray = array of TScriptRect;

  { A running CSS animation or transition (Web Animations' CSSAnimation
    and CSSTransition); times in milliseconds. }
  TScriptCssAnimation = record
    IsTransition: Boolean;
    Name: string;
    LocalTime, Delay, Duration, Iterations: Double;
    Direction, Fill: string;
    Paused, Ended: Boolean;
  end;
  TScriptCssAnimationArray = array of TScriptCssAnimation;

  { pause, play, cancel, seek (to Value ms of local time). }
  TScriptCssAnimationAction = (scaPause, scaPlay, scaCancel, scaSeek);

  { The host's answer to a request for a screen mode (fullscreen, a
    pointer lock). }
  TScriptPermission = (ScriptPermissionGranted, ScriptPermissionDenied, ScriptPermissionUnsupported);

  TScriptLayout = class
  public
    { The rectangles (document CSS px) the characters StartOffset to
      EndOffset (UTF-16 code units) of a Text node take, a line each. }
    function TextRects(Node: TNode; StartOffset, EndOffset: Integer): TScriptRectArray; virtual;
    { The border box of Element (the union of its fragments); False when
      it has no box. }
    function BorderBox(Element: TElement; out X, Y, Width, Height: Double): Boolean; virtual; abstract;
    { Element's fragments, a rectangle each (getClientRects): an inline
      box's one per line; by default the border box. }
    function ClientRects(Element: TElement): TScriptRectArray; virtual;
    { The border widths (clientLeft, clientTop), the padding box's size
      less scroll bars (clientWidth, clientHeight), the scrollable
      overflow's size and the scroll offset. }
    function ScrollGeometry(Element: TElement; out ClientLeft, ClientTop, ClientWidth, ClientHeight, ScrollWidth,
      ScrollHeight, ScrollLeft, ScrollTop: Double): Boolean; virtual; abstract;
    { Element nil: the viewport. }
    procedure ScrollTo(Element: TElement; Left, Top: Double); virtual; abstract;
    procedure ViewportScroll(out Left, Top: Double); virtual; abstract;
    { The topmost element at a point of the viewport, nil if none. }
    function ElementAtPoint(X, Y: Double): TElement; virtual; abstract;
    { The computed value of a property of the element or of a
      pseudo-element of it ("::before"; '' for one that does not exist). }
    function ComputedValue(Element: TElement; const PropertyName: string; const PseudoElement: string = ''): string;
      virtual; abstract;
    { innerText from the rendering (HTML's rendered text collection
      steps, or the text content of an element that is not being
      rendered); False without a layout (innerText is then the text
      content without script and style text). }
    function InnerText(Element: TElement; out Text: string): Boolean; virtual;
    { The element's CSS animations and transitions, and script's control
      of one (by default: none). }
    function CssAnimations(Element: TElement): TScriptCssAnimationArray; virtual;
    procedure ControlCssAnimation(Element: TElement; IsTransition: Boolean; const Name: string;
      Action: TScriptCssAnimationAction; Value: Double); virtual;
  end;

  TScriptEnvironment = class
  public
    { The layout's answers (nil: elements have no boxes). }
    Layout: TScriptLayout;
    { Whether the embedder makes the windows of iframes itself (child
      navigables with documents of their own, Web.Navigation); False:
      the script context makes about:blank and srcdoc windows of its
      own (Web.Script.Frames). }
    function ManagesFrames: Boolean; virtual;
    { Timers: StartTimer asks for Context.FireTimer(TimerId) after
      Milliseconds (again every Milliseconds when Repeating, until
      StopTimer). Context is the TScriptContext. }
    function SupportsTimers: Boolean; virtual;
    procedure StartTimer(Context: TObject; TimerId: Integer; Milliseconds: Integer; Repeating: Boolean); virtual;
    procedure StopTimer(Context: TObject; TimerId: Integer); virtual;

    { An external classic script to fetch (Url is absolute); when it is
      there the environment calls Context.ExecuteClassicScript (after
      the parser-blocking or deferred ordering the mode says), or
      Context.ScriptFetchFailed. }
    procedure FetchClassicScript(Context: TObject; Element: TElement; const Url, Charset: string;
      Mode: TScriptFetchMode); virtual;

    { Location and history. }
    function LocationHref(Context: TObject): string; virtual;
    procedure Navigate(Context: TObject; const Url: string; ReplaceEntry: Boolean); virtual;
    { A form's POST: Url (absolute) navigated to with Body as the request
      body of type ContentType. }
    procedure NavigateWithBody(Context: TObject; const Url, Body, ContentType: string); virtual;
    procedure Reload(Context: TObject); virtual;
    function HistoryLength(Context: TObject): Integer; virtual;
    procedure HistoryGo(Context: TObject; Delta: Integer); virtual;
    { pushState/replaceState: the URL (absolute) becomes the document's;
      the state stays with the context. }
    procedure HistoryChangeUrl(Context: TObject; const Url: string; ReplaceEntry: Boolean); virtual;

    { User prompts. }
    procedure Alert(Context: TObject; const Message: string); virtual;
    function Confirm(Context: TObject; const Message: string): Boolean; virtual;
    function Prompt(Context: TObject; const Message, Default: string; out Answer: string): Boolean; virtual;
    { window.print(): the host shows its print dialog (by default there
      is none). }
    procedure PrintRequested(Context: TObject); virtual;
    { window.open of Url (absolute) for Target (a name, _blank, _top,
      _parent) with Features: True when the host opened or navigated
      something. UserActivated: the window had transient activation
      (the open used it up); a host blocking pop-ups refuses one
      without. }
    function OpenWindow(Context: TObject; const Url, Target, Features: string;
      UserActivated: Boolean): Boolean; virtual;
    { The Fullscreen API's and the Pointer Lock API's requests to the
      host: Enter True to go fullscreen (or lock the pointer), False to
      leave (the answer then does not matter). The script asks only with
      the window's transient activation; by default neither exists. When the host leaves a
      mode by itself (Escape, the window losing focus) the embedder calls
      the platform callback onFullscreenEnded or onPointerLockEnded. }
    function RequestFullscreen(Context: TObject; Enter: Boolean): TScriptPermission; virtual;
    function RequestPointerLock(Context: TObject; Lock: Boolean): TScriptPermission; virtual;
    { The autoplay policy (HTML "allowed to play"): whether media with
      sound may play in Context's window before the user activated it
      (muted media always may). By default it may. }
    function AudibleAutoplayAllowed(Context: TObject): Boolean; virtual;
    { The system clipboard's text (Clipboard API: navigator.clipboard,
      asked only with the user's activation): False when the host has
      no clipboard (the default). }
    function ReadClipboard(Context: TObject; out Text: string): Boolean; virtual;
    function WriteClipboard(Context: TObject; const Text: string): Boolean; virtual;
    { The page's media session changed (Media Session API: metadata,
      playback state, the actions it handles, its position): State is
      lines - playback state, title, artist, album, the actions (comma
      separated), duration, position, playback rate. The host's media
      controls show it and send actions back. Nothing by default. }
    procedure MediaSessionChanged(Context: TObject; const State: string); virtual;

    { The viewport, in CSS pixels, and the device pixel ratio. }
    function ViewportWidth: Integer; virtual;
    function ViewportHeight: Integer; virtual;
    function DevicePixelRatio: Double; virtual;

    { document.cookie for the document's URL. }
    function GetCookies(Context: TObject; const Url: string): string; virtual;
    procedure SetCookie(Context: TObject; const Url, Cookie: string); virtual;

    function UserAgent: string; virtual;
    function Language: string; virtual;

    { performance.timing and the navigation entry (all zero: unknown). }
    function NavigationTiming(Context: TObject): TScriptNavigationTiming; virtual;
    { Web Storage: the context's local or session storage area for its
      origin, nil when it has none (storage is then a SecurityError).
      StorageChanged follows a change (a local area is saved soon). }
    function StorageArea(Context: TObject; Session: Boolean): TWebStorageArea; virtual;
    procedure StorageChanged(Context: TObject; Area: TWebStorageArea); virtual;
    { IndexedDB, the Cache API and navigator.storage (Web.IndexedDb.
      Service). IndexedDbAccess: IndexedDbNone when the environment has
      no storage service (the interfaces are not exposed),
      IndexedDbDenied when the context's origin may not have storage
      (opaque), IndexedDbAllowed. IndexedDbExecute answers a request
      for the context's origin; notices for the context come later as
      natives.onIndexedDbNotice(bytes) in a task. }
    function IndexedDbAccess(Context: TObject): Integer; virtual;
    function IndexedDbExecute(Context: TObject; const Request: TBytes; out Reply: TBytes): Boolean; virtual;
    { Queues a task (not a timer, so never clamped) that calls
      natives.onQueuedTask(TaskId) in Context; False when the
      environment cannot (the script uses a timer). }
    function QueueScriptTask(Context: TObject; TaskId: Integer): Boolean; virtual;
    { What media queries see (matchMedia); by default a screen of the
      viewport's size. }
    function MediaEnvironment: TCssMediaEnvironment; virtual;
    { The screen in CSS pixels (by default the viewport). }
    function ScreenWidth: Integer; virtual;
    function ScreenHeight: Integer; virtual;
    { requestAnimationFrame: True when the environment will call
      Context.RunAnimationFrames at its next rendering opportunity; False
      lets the window use a 16 ms timer. }
    function RequestAnimationFrame(Context: TObject): Boolean; virtual;
    { navigator.sendBeacon: a POST that outlives the page (Body may be
      empty, ContentType '' for none). }
    procedure SendBeacon(Context: TObject; const Url: string; const Body: TBytes; const ContentType: string); virtual;
    { fetch() and XMLHttpRequest: starts Request for the context's
      document and returns a handle for CancelFetch, or nil when the
      environment cannot fetch (the script sees a network error). }
    function StartFetch(Context: TObject; const Request: TScriptFetchRequest; Sink: TScriptFetchSink): TObject; virtual;
    { No more calls to the sink of Handle. }
    procedure CancelFetch(Context: TObject; Handle: TObject); virtual;
    { Synchronous XMLHttpRequest: runs only the deliveries of the fetch
      Handle (to its sink) until it ends, nothing else of the page;
      False when the environment cannot (the request then goes on
      asynchronously). }
    function WaitForFetch(Context: TObject; Handle: TObject): Boolean; virtual;
    { The loading context (Web.Loading.Contexts.TLoadingContext: the
      document's loop, fetcher and fetch client) of a context's document,
      nil when it has none: workers, service workers and caches find
      the context's event loop, origin and client through it. }
    function LoadingContextOf(Context: TObject): TObject; virtual;
    { A module or import map script of a document.open parser (which
      itself runs only classic scripts): the document's loader prepares
      it as a script inserted outside the parser. False: nobody can. }
    function PrepareOpenedScript(Context: TObject; Element: TElement): Boolean; virtual;
    { The environment is a worker agent's (Web.Workers.Agents): its
      window is no page (not a service worker client). }
    function IsWorkerAgent: Boolean; virtual;
    { The storage service (Web.IndexedDb.Service.TIndexedDbBackend) the
      host gave the page, nil when it has none of the host's: a worker
      agent started for the page uses the same one. }
    function SharedStorageBackend: TObject; virtual;
    { WebSockets: whether the environment has them (the WebSocket
      interface exists only then); Url is ws: or wss: (absolute, no
      fragment), the protocols checked. The handle (nil: the
      environment cannot open one now, the socket fails) is for Send,
      Close and Forget; Forget stops every call to the sink. }
    function SupportsWebSockets: Boolean; virtual;
    function OpenWebSocket(Context: TObject; const Url: string; const Protocols: TStringArray;
      Sink: TScriptWebSocketSink): TObject; virtual;
    procedure SendWebSocket(Context: TObject; Handle: TObject; IsText: Boolean; const Data: TBytes); virtual;
    procedure CloseWebSocket(Context: TObject; Handle: TObject; Code: Word; const Reason: string); virtual;
    procedure ForgetWebSocket(Context: TObject; Handle: TObject); virtual;
  end;

procedure RaiseUnsupported(const What: string);

implementation

procedure RaiseUnsupported(const What: string);
begin
  raise EScriptEnvironmentUnsupported.Create(What + ' is not available here');
end;

function TScriptLayout.InnerText(Element: TElement; out Text: string): Boolean;
begin
  Text := '';
  Result := False;
end;

function TScriptLayout.CssAnimations(Element: TElement): TScriptCssAnimationArray;
begin
  Result := nil;
end;

procedure TScriptLayout.ControlCssAnimation(Element: TElement; IsTransition: Boolean; const Name: string;
  Action: TScriptCssAnimationAction; Value: Double);
begin
end;

function TScriptLayout.ClientRects(Element: TElement): TScriptRectArray;
var
  Rect: TScriptRect;
begin
  Result := nil;
  if BorderBox(Element, Rect.X, Rect.Y, Rect.Width, Rect.Height) then
  begin
    SetLength(Result, 1);
    Result[0] := Rect;
  end;
end;

function TScriptLayout.TextRects(Node: TNode; StartOffset, EndOffset: Integer): TScriptRectArray;
begin
  Result := nil;
end;

function TScriptEnvironment.ManagesFrames: Boolean;
begin
  Result := False;
end;

function TScriptEnvironment.SupportsTimers: Boolean;
begin
  Result := False;
end;

procedure TScriptEnvironment.StartTimer(Context: TObject; TimerId: Integer; Milliseconds: Integer;
  Repeating: Boolean);
begin
  RaiseUnsupported('timers');
end;

procedure TScriptEnvironment.StopTimer(Context: TObject; TimerId: Integer);
begin
end;

procedure TScriptEnvironment.FetchClassicScript(Context: TObject; Element: TElement; const Url, Charset: string;
  Mode: TScriptFetchMode);
begin
  RaiseUnsupported('fetching scripts');
end;

function TScriptEnvironment.LocationHref(Context: TObject): string;
begin
  Result := '';
end;

procedure TScriptEnvironment.Navigate(Context: TObject; const Url: string; ReplaceEntry: Boolean);
begin
  RaiseUnsupported('navigation');
end;

procedure TScriptEnvironment.NavigateWithBody(Context: TObject; const Url, Body, ContentType: string);
begin
  RaiseUnsupported('form submission by POST');
end;

procedure TScriptEnvironment.Reload(Context: TObject);
begin
  RaiseUnsupported('navigation');
end;

function TScriptEnvironment.HistoryLength(Context: TObject): Integer;
begin
  Result := 1;
end;

procedure TScriptEnvironment.HistoryGo(Context: TObject; Delta: Integer);
begin
  RaiseUnsupported('session history');
end;

procedure TScriptEnvironment.HistoryChangeUrl(Context: TObject; const Url: string; ReplaceEntry: Boolean);
begin
  RaiseUnsupported('session history');
end;

procedure TScriptEnvironment.Alert(Context: TObject; const Message: string);
begin
end;

function TScriptEnvironment.OpenWindow(Context: TObject; const Url, Target, Features: string;
  UserActivated: Boolean): Boolean;
begin
  Result := False;
end;

function TScriptEnvironment.RequestFullscreen(Context: TObject; Enter: Boolean): TScriptPermission;
begin
  Result := ScriptPermissionUnsupported;
end;

function TScriptEnvironment.RequestPointerLock(Context: TObject; Lock: Boolean): TScriptPermission;
begin
  Result := ScriptPermissionUnsupported;
end;

function TScriptEnvironment.AudibleAutoplayAllowed(Context: TObject): Boolean;
begin
  Result := True;
end;

function TScriptEnvironment.ReadClipboard(Context: TObject; out Text: string): Boolean;
begin
  Text := '';
  Result := False;
end;

function TScriptEnvironment.WriteClipboard(Context: TObject; const Text: string): Boolean;
begin
  Result := False;
end;

procedure TScriptEnvironment.MediaSessionChanged(Context: TObject; const State: string);
begin
end;

function TScriptEnvironment.Confirm(Context: TObject; const Message: string): Boolean;
begin
  Result := False;
end;

function TScriptEnvironment.Prompt(Context: TObject; const Message, Default: string; out Answer: string): Boolean;
begin
  Answer := '';
  Result := False;
end;

procedure TScriptEnvironment.PrintRequested(Context: TObject);
begin
end;

function TScriptEnvironment.ViewportWidth: Integer;
begin
  Result := 0;
end;

function TScriptEnvironment.ViewportHeight: Integer;
begin
  Result := 0;
end;

function TScriptEnvironment.DevicePixelRatio: Double;
begin
  Result := 1;
end;

function TScriptEnvironment.GetCookies(Context: TObject; const Url: string): string;
begin
  Result := '';
end;

procedure TScriptEnvironment.SetCookie(Context: TObject; const Url, Cookie: string);
begin
end;

function TScriptEnvironment.UserAgent: string;
begin
  Result := 'Mozilla/5.0 (FreePascalOS) libweb';
end;

function TScriptEnvironment.Language: string;
begin
  Result := 'en-US';
end;

function TScriptEnvironment.NavigationTiming(Context: TObject): TScriptNavigationTiming;
begin
  Result := Default(TScriptNavigationTiming);
  Result.Kind := 'navigate';
end;

function TScriptEnvironment.StorageArea(Context: TObject; Session: Boolean): TWebStorageArea;
begin
  Result := nil;
end;

procedure TScriptEnvironment.StorageChanged(Context: TObject; Area: TWebStorageArea);
begin
end;

function TScriptEnvironment.IndexedDbAccess(Context: TObject): Integer;
begin
  Result := IndexedDbNone;
end;

function TScriptEnvironment.IndexedDbExecute(Context: TObject; const Request: TBytes; out Reply: TBytes): Boolean;
begin
  Reply := nil;
  Result := False;
end;

function TScriptEnvironment.QueueScriptTask(Context: TObject; TaskId: Integer): Boolean;
begin
  Result := False;
end;

function TScriptEnvironment.MediaEnvironment: TCssMediaEnvironment;
begin
  Result := DefaultMediaEnvironment;
  if ViewportWidth > 0 then
  begin
    Result.Width := ViewportWidth;
    Result.Height := ViewportHeight;
  end;
  Result.Resolution := DevicePixelRatio;
end;

function TScriptEnvironment.ScreenWidth: Integer;
begin
  Result := ViewportWidth;
end;

function TScriptEnvironment.ScreenHeight: Integer;
begin
  Result := ViewportHeight;
end;

function TScriptEnvironment.RequestAnimationFrame(Context: TObject): Boolean;
begin
  Result := False;
end;

procedure TScriptEnvironment.SendBeacon(Context: TObject; const Url: string; const Body: TBytes;
  const ContentType: string);
begin
end;

function TScriptEnvironment.StartFetch(Context: TObject; const Request: TScriptFetchRequest;
  Sink: TScriptFetchSink): TObject;
begin
  Result := nil;
end;

procedure TScriptEnvironment.CancelFetch(Context: TObject; Handle: TObject);
begin
end;

function TScriptEnvironment.WaitForFetch(Context: TObject; Handle: TObject): Boolean;
begin
  Result := False;
end;

function TScriptEnvironment.SupportsWebSockets: Boolean;
begin
  Result := False;
end;

function TScriptEnvironment.OpenWebSocket(Context: TObject; const Url: string; const Protocols: TStringArray;
  Sink: TScriptWebSocketSink): TObject;
begin
  Result := nil;
end;

procedure TScriptEnvironment.SendWebSocket(Context: TObject; Handle: TObject; IsText: Boolean; const Data: TBytes);
begin
end;

procedure TScriptEnvironment.CloseWebSocket(Context: TObject; Handle: TObject; Code: Word; const Reason: string);
begin
end;

procedure TScriptEnvironment.ForgetWebSocket(Context: TObject; Handle: TObject);
begin
end;

function TScriptEnvironment.PrepareOpenedScript(Context: TObject; Element: TElement): Boolean;
begin
  Result := False;
end;

function TScriptEnvironment.LoadingContextOf(Context: TObject): TObject;
begin
  Result := nil;
end;

function TScriptEnvironment.IsWorkerAgent: Boolean;
begin
  Result := False;
end;

function TScriptEnvironment.SharedStorageBackend: TObject;
begin
  Result := nil;
end;

end.
