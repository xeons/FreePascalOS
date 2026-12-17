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
  The platform scripts (userland/lib/web/platform/*.js, built into
  Web.Script.PlatformSources) and the native functions they are given.

  Some window interfaces are mostly object juggling and promises over a
  few engine services (Performance, Storage, fetch's Headers, Request
  and Response, XMLHttpRequest, Blob, the observers): they are written in
  JavaScript, run as built-ins when a window is made (their functions
  read as native code), and reach the engine only through the natives
  object here - the clock, the storage areas, the media environment,
  randomness and digests, fetching, layout. Each script is a function
  of (natives, global, internal), run in file name order; internal is
  shared between them.

  The natives object is kept as the window's SingletonPlatformNatives;
  scripts set callbacks on it (onAnimationFrame, onFetchEvent,
  onMediaChanged) that the engine calls through CallPlatformCallback.
}
unit Web.Script.Natives;

{$mode objfpc}
{$H+}

interface

uses
  Js.Values,
  Web.Bindings.Context;

{ Runs the platform scripts in Context's realm. }
procedure InstallPlatform(Context: TBindingContext);
{ Calls natives[Name](Args) if a script set it; False if it is not set
  or threw (reported). }
function CallPlatformCallback(Context: TBindingContext; const Name: string; const Args: array of TJsValue): Boolean;

implementation

uses
  SysUtils,
  Web.LongWork,
  Js.Objects,
  Js.Functions,
  Js.Engine,
  Css.MediaQueries,
  Css.Supports,
  Css.PropertyIds,
  Css.Properties,
  Web.Dom,
  Web.Bindings.Types,
  Crypto.Digests,
  Crypto.Random,
  Web.Storage,
  Web.ScriptEnvironment,
  Web.Loading.Contexts,
  Web.Script.PlatformSources,
  Web.Script.NativeFetch,
  Web.Script.NativeShapes,
  Web.Script.NativeWebSockets,
  Web.Script.NativeWorkers,
  Web.Script.NativeCompression,
  Web.Script.MessageLinks,
  Web.Script.BroadcastChannels,
  Web.Workers.SharedWorkers,
  Web.Script.NativeServiceWorkers,
  Web.Script.NativeAnimations,
  Web.Script.NativeScreenModes,
  Web.Script.NativeUserActivation,
  Web.Script.NativeDevice,
  Web.Script.NativeTrustedTypes,
  Web.Script.NativeClipboard,
  Web.Script.NativeMediaSession,
  Web.Script.NativeCryptoCiphers,
  Web.Script.NativeCryptoKeys,
  Web.Script.NativeInputFiles,
  Web.Script.NativeXPath,
  Web.Script.NativeStorage,
  Web.Script.NativeCanvas,
  Web.Script.NativeMedia,
  Web.Script.NativeWasm,
  Web.Origins,
  Web.Bindings.CrossOrigin,
  Web.Dom.RangeContents,
  Web.Dom.Events,
  Web.Fetch.BlobUrls;

const
  LocalKind = 0;

function Arg(Args: PJsValueArray; Count, Index: Integer): TJsValue; inline;
begin
  if Index < Count then
    Result := Args^[Index]
  else
    Result := JsUndefined;
end;

function ArgText(Context: TBindingContext; Args: PJsValueArray; Count, Index: Integer): string;
begin
  Result := ValueToText(Context.Engine.Realm, Arg(Args, Count, Index));
end;

function ArgInteger(Context: TBindingContext; Args: PJsValueArray; Count, Index: Integer): Integer;
begin
  Result := Trunc(Context.Engine.ToNumber(Arg(Args, Count, Index)));
end;

type
  TNativeRoutine = function(Context: TBindingContext; Args: PJsValueArray; ArgCount: Integer): TJsValue;

function NativeNow(Context: TBindingContext; Args: PJsValueArray; ArgCount: Integer): TJsValue;
begin
  Result := JsNumber(Context.Now);
end;

function NativeTimeOrigin(Context: TBindingContext; Args: PJsValueArray; ArgCount: Integer): TJsValue;
begin
  Result := JsNumber(Context.TimeOriginUnix);
end;

function NativeNavigationTiming(Context: TBindingContext; Args: PJsValueArray; ArgCount: Integer): TJsValue;
var
  Timing: TScriptNavigationTiming;
  Target: TJsValue;
  Origin: QWord;

  procedure Moment(const Name: string; Ticks: QWord);
  begin
    if Ticks = 0 then
      Context.Engine.SetProperty(Target, Name, JsNumber(0))
    else if Ticks <= Origin then
      Context.Engine.SetProperty(Target, Name, JsNumber(0.1))
    else
      Context.Engine.SetProperty(Target, Name, JsNumber(Ticks - Origin));
  end;

begin
  Timing := Context.Environment.NavigationTiming(Context);
  Origin := Context.TimeOriginTicks;
  Target := JsObjectValue(Context.Engine.NewObject);
  Context.Engine.SetProperty(Target, 'type', Context.TextValue(Timing.Kind));
  Context.Engine.SetProperty(Target, 'redirectCount', JsInteger(Timing.RedirectCount));
  Moment('fetchStart', Timing.FetchStart);
  if Timing.FetchStart = 0 then
    Context.Engine.SetProperty(Target, 'fetchStart', JsNumber(0));
  Moment('requestStart', Timing.RequestStart);
  Moment('responseStart', Timing.ResponseStart);
  Moment('responseEnd', Timing.ResponseEnd);
  Moment('domInteractive', Timing.DomInteractive);
  Moment('domContentLoadedEventStart', Timing.DomContentLoadedEventStart);
  Moment('domContentLoadedEventEnd', Timing.DomContentLoadedEventEnd);
  Moment('domComplete', Timing.DomComplete);
  Moment('loadEventStart', Timing.LoadEventStart);
  Moment('loadEventEnd', Timing.LoadEventEnd);
  Context.Engine.SetProperty(Target, 'nextHopProtocol', Context.TextValue(Timing.NextHopProtocol));
  Context.Engine.SetProperty(Target, 'transferSize', JsNumber(Timing.TransferSize));
  Context.Engine.SetProperty(Target, 'encodedBodySize', JsNumber(Timing.EncodedBodySize));
  Context.Engine.SetProperty(Target, 'decodedBodySize', JsNumber(Timing.DecodedBodySize));
  Context.Engine.SetProperty(Target, 'responseStatus', JsInteger(Timing.ResponseStatus));
  Result := Target;
end;

{ Storage }

function AreaOf(Context: TBindingContext; Args: PJsValueArray; ArgCount: Integer): TWebStorageArea;
begin
  Result := Context.Environment.StorageArea(Context, ArgInteger(Context, Args, ArgCount, 0) <> LocalKind);
end;

function NativeStorageAvailable(Context: TBindingContext; Args: PJsValueArray; ArgCount: Integer): TJsValue;
begin
  Result := JsBoolean(AreaOf(Context, Args, ArgCount) <> nil);
end;

function NativeStorageLength(Context: TBindingContext; Args: PJsValueArray; ArgCount: Integer): TJsValue;
var
  Area: TWebStorageArea;
begin
  Area := AreaOf(Context, Args, ArgCount);
  if Area = nil then
    Exit(JsInteger(0));
  Result := JsInteger(Area.Count);
end;

function NativeStorageKey(Context: TBindingContext; Args: PJsValueArray; ArgCount: Integer): TJsValue;
var
  Area: TWebStorageArea;
  Index: Integer;
begin
  Area := AreaOf(Context, Args, ArgCount);
  Index := ArgInteger(Context, Args, ArgCount, 1);
  if (Area = nil) or (Index < 0) or (Index >= Area.Count) then
    Exit(JsUndefined);
  Result := Context.TextValue(Area.KeyAt(Index));
end;

function NativeStorageGet(Context: TBindingContext; Args: PJsValueArray; ArgCount: Integer): TJsValue;
var
  Area: TWebStorageArea;
  Value: string;
begin
  Area := AreaOf(Context, Args, ArgCount);
  if (Area = nil) or not Area.TryGet(ArgText(Context, Args, ArgCount, 1), Value) then
    Exit(JsUndefined);
  Result := Context.TextValue(Value);
end;

function NativeStorageSet(Context: TBindingContext; Args: PJsValueArray; ArgCount: Integer): TJsValue;
var
  Area: TWebStorageArea;
begin
  Area := AreaOf(Context, Args, ArgCount);
  if Area = nil then
    Exit(JsFalse);
  if not Area.SetItem(ArgText(Context, Args, ArgCount, 1), ArgText(Context, Args, ArgCount, 2)) then
    Exit(JsFalse);
  Context.Environment.StorageChanged(Context, Area);
  Result := JsTrue;
end;

function NativeStorageRemove(Context: TBindingContext; Args: PJsValueArray; ArgCount: Integer): TJsValue;
var
  Area: TWebStorageArea;
begin
  Area := AreaOf(Context, Args, ArgCount);
  if Area <> nil then
  begin
    Area.RemoveItem(ArgText(Context, Args, ArgCount, 1));
    Context.Environment.StorageChanged(Context, Area);
  end;
  Result := JsUndefined;
end;

function NativeStorageClear(Context: TBindingContext; Args: PJsValueArray; ArgCount: Integer): TJsValue;
var
  Area: TWebStorageArea;
begin
  Area := AreaOf(Context, Args, ArgCount);
  if Area <> nil then
  begin
    Area.Clear;
    Context.Environment.StorageChanged(Context, Area);
  end;
  Result := JsUndefined;
end;

{ The rest }

function NativeReportError(Context: TBindingContext; Args: PJsValueArray; ArgCount: Integer): TJsValue;
begin
  Context.ReportException(Arg(Args, ArgCount, 0));
  Result := JsUndefined;
end;

function NativeRequestFrame(Context: TBindingContext; Args: PJsValueArray; ArgCount: Integer): TJsValue;
begin
  Result := JsBoolean(Context.Environment.RequestAnimationFrame(Context));
end;

function NativeScreen(Context: TBindingContext; Args: PJsValueArray; ArgCount: Integer): TJsValue;
var
  Width, Height: Integer;
begin
  Width := Context.Environment.ScreenWidth;
  Height := Context.Environment.ScreenHeight;
  Result := JsObjectValue(Context.Engine.NewObject);
  Context.Engine.SetProperty(Result, 'width', JsInteger(Width));
  Context.Engine.SetProperty(Result, 'height', JsInteger(Height));
  Context.Engine.SetProperty(Result, 'availWidth', JsInteger(Width));
  Context.Engine.SetProperty(Result, 'availHeight', JsInteger(Height));
end;

function NativeMatchMedia(Context: TBindingContext; Args: PJsValueArray; ArgCount: Integer): TJsValue;
var
  List: TCssMediaQueryList;
begin
  List := ParseMediaQueryText(ArgText(Context, Args, ArgCount, 0));
  try
    Result := JsBoolean(List.Matches(Context.Environment.MediaEnvironment));
  finally
    List.Free;
  end;
end;

function NativeNormalizeMedia(Context: TBindingContext; Args: PJsValueArray; ArgCount: Integer): TJsValue;
var
  List: TCssMediaQueryList;
begin
  List := ParseMediaQueryText(ArgText(Context, Args, ArgCount, 0));
  try
    Result := Context.TextValue(List.Serialize);
  finally
    List.Free;
  end;
end;

function NativeCssSupports(Context: TBindingContext; Args: PJsValueArray; ArgCount: Integer): TJsValue;
var
  Text: string;
begin
  Text := ArgText(Context, Args, ArgCount, 0);
  if SupportsConditionText(Text) then
    Exit(JsTrue);
  { A bare declaration ("display: grid") is tested in parentheses. }
  Result := JsBoolean(SupportsConditionText('(' + Text + ')'));
end;

{ The window whose script called into this realm (postMessage's source):
  the calling realm's global, else this one's. }
{ The window that called (postMessage's source) as this window may see
  it, and its origin: an object of the two. }
function NativeIncumbentWindow(Context: TBindingContext; Args: PJsValueArray; ArgCount: Integer): TJsValue;
var
  Realm: TJsRealm;
  Incumbent: TBindingContext;
  Answer: TJsObject;
begin
  Realm := Context.Engine.Realm.CallerRealm;
  if (Realm = nil) or (Realm.GlobalObject = nil) or Realm.Detached then
    Realm := Context.Engine.Realm;
  Incumbent := ContextOfRealm(Realm);
  if Incumbent = nil then
    Incumbent := Context;
  Answer := Context.Engine.NewObject;
  Answer.DefineData(Context.Engine.Realm, Context.Engine.Realm.Intern('window'), WindowValueFor(Context, Incumbent));
  Answer.DefineData(Context.Engine.Realm, Context.Engine.Realm.Intern('origin'),
    Context.TextValue(DocumentOriginText(Incumbent.Document)));
  Result := JsObjectValue(Answer);
end;

{ The MessagePorts a script of another realm transferred to this
  realm's postMessage: that realm's endpoints for them (its platform
  script's onExportPorts), or undefined when the caller is this realm. }
function NativeExportPorts(Context: TBindingContext; Args: PJsValueArray; ArgCount: Integer): TJsValue;
var
  Realm: TJsRealm;
  Incumbent: TBindingContext;
  Natives, Callback, Outcome: TJsValue;
begin
  Realm := Context.Engine.Realm.CallerRealm;
  if (Realm = nil) or (Realm.GlobalObject = nil) or Realm.Detached then
    Exit(JsUndefined);
  Incumbent := ContextOfRealm(Realm);
  if (Incumbent = nil) or (Incumbent = Context) then
    Exit(JsUndefined);
  Result := Context.NewArray([]);
  Natives := Incumbent.Singleton(SingletonPlatformNatives);
  if not JsIsObject(Natives) then
    Exit;
  Callback := Incumbent.Engine.GetProperty(Natives, 'onExportPorts');
  if JsIsCallable(Callback) and
    Incumbent.CallFunction(Callback, JsUndefined, [Arg(Args, ArgCount, 0)], Outcome, 'postMessage') and
    JsIsObject(Outcome) then
    Result := Outcome;
end;

{ Layout (CSSOM View): the environment's TScriptLayout answers. }

function ElementArgument(Context: TBindingContext; Args: PJsValueArray; ArgCount, Index: Integer): TElement;
begin
  Result := TElement(Context.Unwrap(Arg(Args, ArgCount, Index), InterfaceElement));
end;

function NumberArray(Context: TBindingContext; const Values: array of Double): TJsValue;
var
  Items: array of TJsValue;
  Index: Integer;
begin
  Items := nil;
  SetLength(Items, Length(Values));
  for Index := 0 to High(Values) do
    Items[Index] := JsNumber(Values[Index]);
  Result := Context.NewArray(Items);
end;

function NativeElementBox(Context: TBindingContext; Args: PJsValueArray; ArgCount: Integer): TJsValue;
var
  Element: TElement;
  X, Y, Width, Height: Double;
begin
  Element := ElementArgument(Context, Args, ArgCount, 0);
  if (Element = nil) or (Context.Environment.Layout = nil) or not Element.IsConnected or
    not Context.Environment.Layout.BorderBox(Element, X, Y, Width, Height) then
    Exit(JsNull);
  Result := NumberArray(Context, [X, Y, Width, Height]);
end;

{ An element's client rects before scrolling (document CSS px), flat:
  x, y, width, height of each (Element.getClientRects). }
function NativeElementRects(Context: TBindingContext; Args: PJsValueArray; ArgCount: Integer): TJsValue;
var
  Element: TElement;
  Rects: TScriptRectArray;
  Values: array of Double;
  Index: Integer;
begin
  Values := nil;
  Element := ElementArgument(Context, Args, ArgCount, 0);
  if (Element = nil) or (Context.Environment.Layout = nil) or not Element.IsConnected then
    Exit(NumberArray(Context, []));
  Rects := Context.Environment.Layout.ClientRects(Element);
  SetLength(Values, Length(Rects) * 4);
  for Index := 0 to High(Rects) do
  begin
    Values[Index * 4] := Rects[Index].X;
    Values[Index * 4 + 1] := Rects[Index].Y;
    Values[Index * 4 + 2] := Rects[Index].Width;
    Values[Index * 4 + 3] := Rects[Index].Height;
  end;
  Result := NumberArray(Context, Values);
end;

{ A range's client rects before scrolling (document CSS px), flat:
  x, y, width, height of each (Range.getClientRects). }
function NativeRangeRects(Context: TBindingContext; Args: PJsValueArray; ArgCount: Integer): TJsValue;
var
  Native: TObject;
  Pieces: TRangePieceArray;
  Rects: TScriptRectArray;
  Values: array of Double;
  Index, RectIndex: Integer;
  X, Y, Width, Height: Double;

  procedure Add(AX, AY, AWidth, AHeight: Double);
  begin
    SetLength(Values, Length(Values) + 4);
    Values[High(Values) - 3] := AX;
    Values[High(Values) - 2] := AY;
    Values[High(Values) - 1] := AWidth;
    Values[High(Values)] := AHeight;
  end;

begin
  Values := nil;
  Native := Context.Unwrap(Arg(Args, ArgCount, 0), InterfaceRange);
  if (Native = nil) or (Context.Environment.Layout = nil) or (TLiveRange(Native).StartContainer = nil) then
    Exit(NumberArray(Context, []));
  Pieces := RangePieces(RangePoints(TLiveRange(Native)));
  for Index := 0 to High(Pieces) do
    if Pieces[Index].Node.IsText then
    begin
      Rects := Context.Environment.Layout.TextRects(Pieces[Index].Node, Pieces[Index].StartOffset,
        Pieces[Index].EndOffset);
      for RectIndex := 0 to High(Rects) do
        Add(Rects[RectIndex].X, Rects[RectIndex].Y, Rects[RectIndex].Width, Rects[RectIndex].Height);
    end
    else if Pieces[Index].Node.IsElement and
      Context.Environment.Layout.BorderBox(TElement(Pieces[Index].Node), X, Y, Width, Height) then
      Add(X, Y, Width, Height);
  Result := NumberArray(Context, Values);
end;

function NativeScrollGeometry(Context: TBindingContext; Args: PJsValueArray; ArgCount: Integer): TJsValue;
var
  Element: TElement;
  Values: array[0..7] of Double;
begin
  Element := ElementArgument(Context, Args, ArgCount, 0);
  if (Element = nil) or (Context.Environment.Layout = nil) or not Element.IsConnected or
    not Context.Environment.Layout.ScrollGeometry(Element, Values[0], Values[1], Values[2], Values[3], Values[4],
    Values[5], Values[6], Values[7]) then
    Exit(JsNull);
  Result := NumberArray(Context, Values);
end;

function NativeScrollTo(Context: TBindingContext; Args: PJsValueArray; ArgCount: Integer): TJsValue;
begin
  if Context.Environment.Layout <> nil then
    Context.Environment.Layout.ScrollTo(ElementArgument(Context, Args, ArgCount, 0),
      Context.Engine.ToNumber(Arg(Args, ArgCount, 1)), Context.Engine.ToNumber(Arg(Args, ArgCount, 2)));
  Result := JsUndefined;
end;

function NativeViewportScroll(Context: TBindingContext; Args: PJsValueArray; ArgCount: Integer): TJsValue;
var
  Left, Top: Double;
begin
  Left := 0;
  Top := 0;
  if Context.Environment.Layout <> nil then
    Context.Environment.Layout.ViewportScroll(Left, Top);
  Result := NumberArray(Context, [Left, Top]);
end;

function NativeElementAtPoint(Context: TBindingContext; Args: PJsValueArray; ArgCount: Integer): TJsValue;
var
  Element: TElement;
begin
  if Context.Environment.Layout = nil then
    Exit(JsNull);
  Element := Context.Environment.Layout.ElementAtPoint(Context.Engine.ToNumber(Arg(Args, ArgCount, 0)),
    Context.Engine.ToNumber(Arg(Args, ArgCount, 1)));
  if (Element = nil) or (Element.NodeDocument <> Context.Document) then
    Exit(JsNull);
  Result := Context.WrapNode(Element);
end;

function NativeComputedValue(Context: TBindingContext; Args: PJsValueArray; ArgCount: Integer): TJsValue;
var
  Element: TElement;
begin
  Element := ElementArgument(Context, Args, ArgCount, 0);
  if (Element = nil) or (Context.Environment.Layout = nil) then
    Exit(Context.TextValue(''));
  Result := Context.TextValue(Context.Environment.Layout.ComputedValue(Element, ArgText(Context, Args, ArgCount, 1),
    ArgText(Context, Args, ArgCount, 2)));
end;

function NativeComputedNames(Context: TBindingContext; Args: PJsValueArray; ArgCount: Integer): TJsValue;
var
  Names: array of string;
  Id: TCssPropertyId;
  Name: string;
begin
  Names := nil;
  for Id := Succ(Low(TCssPropertyId)) to High(TCssPropertyId) do
  begin
    Name := PropertyName(Id);
    if (Name <> '') and (Name[1] <> '-') then
    begin
      SetLength(Names, Length(Names) + 1);
      Names[High(Names)] := Name;
    end;
  end;
  Result := Context.StringArray(Names);
end;

function NativeDigest(Context: TBindingContext; Args: PJsValueArray; ArgCount: Integer): TJsValue;
var
  Name: string;
  Algorithm: TDigestAlgorithm;
  Data: PByte;
  Length_: SizeInt;
  Output: TDigestOutput;
begin
  Name := ArgText(Context, Args, ArgCount, 0);
  if Name = 'SHA-1' then
    Algorithm := DigestSha1
  else if Name = 'SHA-384' then
    Algorithm := DigestSha384
  else if Name = 'SHA-512' then
    Algorithm := DigestSha512
  else
    Algorithm := DigestSha256;
  if not Context.Engine.BufferSourceData(Arg(Args, ArgCount, 1), Data, Length_) then
  begin
    Data := nil;
    Length_ := 0;
  end;
  ComputeDigest(Algorithm, Data, Length_, Output);
  Result := Context.Engine.NewUint8Array(@Output[0], DigestSize(Algorithm));
end;

{ reportUnhandledRejection(reason): the console line of a rejection
  whose unhandledrejection event nobody cancelled. }
function NativeReportUnhandledRejection(Context: TBindingContext; Args: PJsValueArray; ArgCount: Integer): TJsValue;
begin
  Context.LogUnhandledRejection(Arg(Args, ArgCount, 0));
  Result := JsUndefined;
end;

{ promiseIsHandled(promise): its [[PromiseIsHandled]] (HTML's "notify
  about rejected promises" skips one handled since it was listed). }
function NativePromiseIsHandled(Context: TBindingContext; Args: PJsValueArray; ArgCount: Integer): TJsValue;
begin
  Result := JsBoolean(Context.Engine.PromiseIsHandled(Arg(Args, ArgCount, 0)));
end;

{ moduleScriptSettled(): a module script whose evaluation settled no
  longer delays its document's load event (TContextModules.Run delayed
  it). }
function NativeModuleScriptSettled(Context: TBindingContext; Args: PJsValueArray; ArgCount: Integer): TJsValue;
var
  Loader: TObject;
begin
  Result := JsUndefined;
  if Context.Environment = nil then
    Exit;
  Loader := Context.Environment.LoadingContextOf(Context);
  if Loader is TLoadingContext then
    TLoadingContext(Loader).UndelayLoad;
end;

{ registerBlobUrl(url, bytes, type): URL.createObjectURL's entry in the
  process's blob URL store; revokeBlobUrl(url). }
function NativeRegisterBlobUrl(Context: TBindingContext; Args: PJsValueArray; ArgCount: Integer): TJsValue;
var
  Data: PByte;
  Length_: SizeInt;
  Bytes: string;
begin
  Bytes := '';
  if Context.Engine.BufferSourceData(Arg(Args, ArgCount, 1), Data, Length_) and (Length_ > 0) then
  begin
    SetLength(Bytes, Length_);
    Move(Data^, Bytes[1], Length_);
  end;
  RegisterBlobUrl(ArgText(Context, Args, ArgCount, 0), Bytes, ArgText(Context, Args, ArgCount, 2), Context);
  Result := JsUndefined;
end;

function NativeRevokeBlobUrl(Context: TBindingContext; Args: PJsValueArray; ArgCount: Integer): TJsValue;
begin
  RevokeBlobUrl(ArgText(Context, Args, ArgCount, 0));
  Result := JsUndefined;
end;

function NativeRandomFill(Context: TBindingContext; Args: PJsValueArray; ArgCount: Integer): TJsValue;
var
  Data: PByte;
  Length_: SizeInt;
begin
  if Context.Engine.BufferSourceData(Arg(Args, ArgCount, 0), Data, Length_) and (Length_ > 0) then
    RandomBytes(Data, Length_);
  Result := JsUndefined;
end;

function NativeBeacon(Context: TBindingContext; Args: PJsValueArray; ArgCount: Integer): TJsValue;
var
  Data: PByte;
  Length_: SizeInt;
  Body: TBytes;
begin
  Body := nil;
  if Context.Engine.BufferSourceData(Arg(Args, ArgCount, 1), Data, Length_) and (Length_ > 0) then
  begin
    SetLength(Body, Length_);
    Move(Data^, Body[0], Length_);
  end;
  Context.Environment.SendBeacon(Context, ArgText(Context, Args, ArgCount, 0), Body,
    ArgText(Context, Args, ArgCount, 2));
  Result := JsUndefined;
end;

{ dispatchTrusted(target, event): the user agent dispatching an event it
  made (HTML's message events from postMessage, ports, channels and
  workers): isTrusted is true, where script's dispatchEvent clears it.
  Undefined when either is not this realm's (the script then dispatches
  the usual way). }
function NativeDispatchTrusted(Context: TBindingContext; Args: PJsValueArray; ArgCount: Integer): TJsValue;
var
  Target: TEventTarget;
  Event: TEvent;
begin
  Target := TEventTarget(Context.Unwrap(Arg(Args, ArgCount, 0), InterfaceEventTarget));
  Event := TEvent(Context.Unwrap(Arg(Args, ArgCount, 1), InterfaceEvent));
  if (Target = nil) or (Event = nil) or Event.IsDispatching then
    Exit(JsUndefined);
  Event.Retain;
  try
    Event.IsTrusted := True;
    Result := JsBoolean(Target.DispatchEvent(Event));
  finally
    Event.Release;
  end;
end;

{ markHtmlDda(object): gives the object [[IsHTMLDDA]] (document.all:
  typeof "undefined", false, loosely equal to null and undefined). }
function NativeMarkHtmlDda(Context: TBindingContext; Args: PJsValueArray; ArgCount: Integer): TJsValue;
var
  Target: TJsValue;
begin
  Target := Arg(Args, ArgCount, 0);
  if JsIsObject(Target) then
    JsAsObject(Target).ObjectFlags := JsAsObject(Target).ObjectFlags or ObjectHtmlDda;
  Result := JsUndefined;
end;

const
  NativeCount = 37;
  NativeNames: array[0..NativeCount - 1] of string = (
    'now',
    'timeOrigin',
    'navigationTiming',
    'storageAvailable',
    'storageLength',
    'storageKey',
    'storageGet',
    'storageSet',
    'storageRemove',
    'storageClear',
    'reportError',
    'requestFrame',
    'screen',
    'matchMedia',
    'normalizeMedia',
    'digest',
    'randomFill',
    'beacon',
    'cssSupports',
    'incumbentWindow',
    'elementBox',
    'scrollGeometry',
    'scrollTo',
    'viewportScroll',
    'elementAtPoint',
    'computedValue',
    'computedNames',
    'exportPorts',
    'rangeRects',
    'elementRects',
    'dispatchTrusted',
    'markHtmlDda',
    'registerBlobUrl',
    'revokeBlobUrl',
    'reportUnhandledRejection',
    'promiseIsHandled',
    'moduleScriptSettled');
  NativeLengths: array[0..NativeCount - 1] of Integer = (0, 0, 0, 1, 1, 2, 2, 3, 2, 1, 1, 0, 0, 1, 1, 2, 1, 3, 1, 0, 1, 1, 3, 0, 2, 2, 0,
    1, 1, 1, 2, 1, 3, 1, 1, 1, 0);
  NativeRoutines: array[0..NativeCount - 1] of TNativeRoutine = (
    @NativeNow,
    @NativeTimeOrigin,
    @NativeNavigationTiming,
    @NativeStorageAvailable,
    @NativeStorageLength,
    @NativeStorageKey,
    @NativeStorageGet,
    @NativeStorageSet,
    @NativeStorageRemove,
    @NativeStorageClear,
    @NativeReportError,
    @NativeRequestFrame,
    @NativeScreen,
    @NativeMatchMedia,
    @NativeNormalizeMedia,
    @NativeDigest,
    @NativeRandomFill,
    @NativeBeacon,
    @NativeCssSupports,
    @NativeIncumbentWindow,
    @NativeElementBox,
    @NativeScrollGeometry,
    @NativeScrollTo,
    @NativeViewportScroll,
    @NativeElementAtPoint,
    @NativeComputedValue,
    @NativeComputedNames,
    @NativeExportPorts,
    @NativeRangeRects,
    @NativeElementRects,
    @NativeDispatchTrusted,
    @NativeMarkHtmlDda,
    @NativeRegisterBlobUrl,
    @NativeRevokeBlobUrl,
    @NativeReportUnhandledRejection,
    @NativePromiseIsHandled,
    @NativeModuleScriptSettled);

{ Every native: runs its routine in the realm's context; a Pascal
  exception becomes a script error. }
function NativeEntry(R: TJsRealm; const This: TJsValue; Args: PJsValueArray; ArgCount: Integer;
  Callee: TJsNativeFunction; const NewTarget: TJsValue): TJsValue;
var
  Context: TBindingContext;
begin
  Context := ContextOfRealm(R);
  try
    Result := NativeRoutines[Callee.Magic](Context, Args, ArgCount);
  except
    on Error: Exception do
      Result := Context.ThrowFromException(Error);
  end;
end;

procedure DefineNatives(Context: TBindingContext; Natives: TJsObject);
var
  Index: Integer;
begin
  for Index := 0 to NativeCount - 1 do
    Context.Engine.DefineFunction(Natives, NativeNames[Index], @NativeEntry, NativeLengths[Index], Index);
  DefineFetchNatives(Context, Natives);
  DefineWebSocketNatives(Context, Natives);
  DefineWorkerNatives(Context, Natives);
  DefineCompressionNatives(Context, Natives);
  DefineLinkNatives(Context, Natives);
  DefineBroadcastNatives(Context, Natives);
  DefineSharedWorkerNatives(Context, Natives);
  DefineServiceWorkerNatives(Context, Natives);
  DefineAnimationNatives(Context, Natives);
  DefineScreenModeNatives(Context, Natives);
  DefineUserActivationNatives(Context, Natives);
  DefineDeviceNatives(Context, Natives);
  DefineTrustedTypesNatives(Context, Natives);
  DefineClipboardNatives(Context, Natives);
  DefineMediaSessionNatives(Context, Natives);
  DefineCryptoCipherNatives(Context, Natives);
  DefineCryptoKeyNatives(Context, Natives);
  DefineInputFileNatives(Context, Natives);
  DefineXPathNatives(Context, Natives);
  DefineStorageNatives(Context, Natives);
  DefineCanvasNatives(Context, Natives);
  DefineMediaNatives(Context, Natives);
  DefineWasmNatives(Context, Natives);
  DefineShapeNatives(Context, Natives);
end;

procedure InstallPlatform(Context: TBindingContext);
var
  Engine: TJsEngine;
  Natives, Internal: TJsValue;
  Factory, Outcome: TJsValue;
  Index: Integer;
begin
  Engine := Context.Engine;
  Natives := JsObjectValue(Engine.NewObject);
  Context.SetSingleton(SingletonPlatformNatives, Natives);
  DefineNatives(Context, JsAsObject(Natives));
  Internal := JsObjectValue(Engine.NewObject);
  Context.SetSingleton(SingletonPlatformInternal, Internal);
  for Index := 0 to PlatformScriptCount - 1 do
  begin
    try
      Factory := Engine.EvaluateSharedBuiltin(PlatformScriptSource(Index), 'platform/' + PlatformScriptNames[Index]);
      NoteLongWorkStep;
      { A script that threw was reported; the next one runs anyway. }
      Context.CallFunction(Factory, JsUndefined, [Natives, JsObjectValue(Engine.GlobalObject), Internal],
        Outcome, 'platform/' + PlatformScriptNames[Index]);
    except
      on Error: EJsError do
        Context.Console('error', 'platform/' + PlatformScriptNames[Index] + ': ' + Error.Message);
    end;
    { Seconds in all on a slow machine (an emulator): after each step
      the program may answer what cannot wait that long, such as a
      content process its browser's pings (Web.LongWork). }
    NoteLongWorkStep;
  end;
end;

function CallPlatformCallback(Context: TBindingContext; const Name: string; const Args: array of TJsValue): Boolean;
begin
  Result := Context.CallPlatform(Name, Args);
end;

end.
