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
  One of the browser's views, hosted in this content process: a page
  engine (WebView.Engine) in a control host without a window
  (WebContent.Host). It does what the browser's messages say (navigate,
  resize, input, find...), tells the browser what the page does (title,
  location, loading, links, dialogs, menus), and paints frames into a
  section shared with the browser: what changed, once the browser took
  the last frame (IpcFrameAck), never more often.

  A top-level navigation to another site is not this process's: the
  engine hands it to the browser (IpcOpenUrl), which moves the view to
  that site's process.
}
unit WebContent.Views;

{$mode objfpc}
{$H+}

interface

uses
  SysUtils,
  Classes,
  Drawing.Rectangles,
  Drawing.Canvas,
  Controls.Base,
  Controls.Menus,
  Url.Records,
  Web.Navigation.Navigables,
  Web.Fetch.NetworkContexts,
  Web.Storage,
  Web.IndexedDb.Service,
  WebIpc.Messages,
  WebIpc.ViewMessages,
  WebIpc.SharedSurfaces,
  WebView.Types,
  WebView.Engine,
  WebView.FormPickers,
  WebView.DragEvents,
  WebView.ContentBlocking,
  ContentBlocking.Hostnames,
  ContentBlocking.SiteSwitches,
  WebContent.Connection,
  WebContent.Host;

type
  { What every view of the process shares. }
  TContentContext = class
  public
    Connection: TContentConnection;
    Network: TNetworkContext;
    Storage: TWebStorageRegistry;
    { IndexedDB and the Cache API, kept by the browser. }
    IndexedDb: TIndexedDbBackend;
    { The site the browser locked this process to (WebView.Sites). }
    Site: string;
    { A view asked for a crash or a hang (tests). }
    CrashRequested: Boolean;
    HangRequested: Boolean;
  end;

  TContentView = class
  private
    FContext: TContentContext;
    FViewId: LongWord;
    FHost: TContentControlHost;
    FRoot: TControl;
    FEngine: TWebEngineView;
    FSurface: TSharedSurface;
    FSurfaceId: LongWord;
    FFrameNumber: LongWord;
    FAwaitingAck: Boolean;
    FWidth, FHeight: LongInt;
    { The display port's rows above and below the viewport, and where it
      and the fixed layer sit in the surface below the view's picture. }
    FPortMargin, FPortTop, FFixedTop: LongInt;
    { Below the fixed layer: the sticky layers, one under another, and
      what the next frame tells of them. }
    FStickyTop: LongInt;
    FStickyLayers: array of TIpcStickyLayer;
    FInputHandled: LongWord;
    { The input handled when the last frame was presented. }
    FInputPresented: LongWord;
    FLastCursor: LongWord;
    FSelectionDirty: Boolean;
    FVisible: Boolean;
    FMenu: TMenuItem;
    FMenuId: LongWord;
    FMenuChosen: TMenuItemEvent;
    { Scripting as the browser asked; the content blocker's
      "no-scripting" may turn it off for a page. }
    FScriptingWanted: Boolean;
    procedure Send(Kind: Word; const Payload: TBytes);
    procedure ApplyScripting(const PageUrl: string);
    procedure HandlePicker(const Payload: TBytes);
    procedure EngineElementPicked(Sender: TWebEngineView; const PathText, ResourceUrl, Selector: string);
    function Call(Kind: Word; const Payload: TBytes; Timeout: Int64): TIpcMessage;
    procedure ApplyGeometry(constref Geometry: TIpcViewGeometry);
    procedure SetVisible(Value: Boolean);
    procedure SetFocused(Value: Boolean);
    procedure HandleInput(constref Input: TIpcInputEvent);
    procedure PointerMoved(X, Y: LongInt; Buttons: LongWord);
    procedure HandleKeyDown(constref Input: TIpcInputEvent);
    procedure HandleCommand(Command: LongInt);
    procedure ChooseMenuItem(MenuId: LongWord; Tag: LongInt);
    procedure NavigateTo(const Payload: TBytes);
    procedure Find(Message: TIpcMessage);
    procedure AnswerPageInfo(Message: TIpcMessage);
    procedure AnswerPrint(Message: TIpcMessage);
    procedure RestoreHistory(const Payload: TBytes);
    procedure SetFindHighlight(const Payload: TBytes);
    procedure ApplyDisplayOptions(const Payload: TBytes);
    procedure SendHistory;
    procedure CheckCursor;
    { What the engine tells. }
    procedure EngineTitleChanged(Sender: TWebEngineView; const Value: string);
    procedure EngineMediaSession(Sender: TWebEngineView; const Value: string);
    procedure EngineLocationChanged(Sender: TWebEngineView; const Value: string);
    procedure EngineLoadingStateChanged(Sender: TWebEngineView; State: TLoadingState);
    procedure EngineFaviconChanged(Sender: TWebEngineView);
    procedure EngineStatusText(Sender: TWebEngineView; const Value: string);
    procedure EngineHistoryChanged(Sender: TWebEngineView);
    procedure EngineZoomChanged(Sender: TWebEngineView);
    procedure EngineLinkClicked(Sender: TWebEngineView; const Url: string; Disposition: TLinkDisposition;
      var Handled: Boolean);
    procedure EngineDownloadRequested(Sender: TWebEngineView; constref Download: TDownloadInfo);
    procedure EngineNavigationFailed(Sender: TWebEngineView; const Url, Reason: string);
    procedure EngineNavigationAborted(Sender: TWebEngineView);
    procedure EngineContextMenu(Sender: TWebEngineView; constref Info: TWebContextInfo; var Handled: Boolean);
    function EngineConfirmUnload(Sender: TWebEngineView): Boolean;
    procedure EngineScriptAlert(Sender: TWebEngineView; const Value: string);
    procedure EnginePrintRequested(Sender: TWebEngineView);
    function EngineStartDrag(Sender: TWebEngineView; constref Payload: TDragPayload): Boolean;
    function EngineScriptConfirm(Sender: TWebEngineView; const Message: string): Boolean;
    function EngineScriptPrompt(Sender: TWebEngineView; const Message, Default: string; out Answer: string): Boolean;
    procedure EngineConsole(Sender: TWebEngineView; const Level, Value: string);
    function EnginePopupMenu(Sender: TWebEngineView; Menu: TMenuItem; X, Y: LongInt; OnChosen: TMenuItemEvent): Boolean;
    function EngineFormPicker(Sender: TWebEngineView; constref Request: TFormPickerRequest): Boolean;
    procedure DropFiles(const Payload: TBytes);
    procedure TakeDragEvent(const Payload: TBytes);
    procedure TakeComposition(const Payload: TBytes);
    function EngineReadClipboard(Sender: TWebEngineView): string;
    procedure EngineWriteClipboard(Sender: TWebEngineView; const Value: string);
    procedure EngineSelectionChanged(Sender: TWebEngineView);
    function EngineNavigationRequest(Sender: TWebEngineView; constref Url: TUrlRecord;
      constref Options: TNavigateOptions; AtResponse: Boolean): Boolean;
    function ProvideAboutPage(const Path: string; out Html: string): Boolean;
    procedure EnginePopupBlocked(Sender: TWebEngineView; const Url: string);
    function EngineFullscreenRequest(Sender: TWebEngineView; Enter: Boolean): Boolean;
    procedure HostLockPointer(Control: TControl; Lock: Boolean);
  public
    constructor Create(Context: TContentContext; ViewId: LongWord; constref Setup: TIpcViewSetup);
    destructor Destroy; override;
    { A message for this view (the caller frees it). }
    procedure Handle(Message: TIpcMessage);
    { After each turn of the loop: a frame if something changed and the
      browser took the last one; the selection and the pointer's shape
      if they changed. }
    function CopyDisplayPort(out Damage: TRectangle; out FixedChanged, StickyChanged: Boolean): Boolean;
    procedure CopyStickyLayers(var Canvas: TCanvas; out Changed: Boolean);
    procedure FinishTurn;
    procedure ScriptInterrupted;
    property ViewId: LongWord read FViewId;
    property Visible: Boolean read FVisible;
    { The hostname of the page shown ('' none), which the content
      blocker's events name. }
    function PageHostname: string;
    procedure SendBlockingEvents(const Text: string);
  end;

implementation

uses
  Math,
  Drawing.Surfaces,
  Image.Model,
  WebView.ViewportBacking,
  Windowing.Connection,
  Windowing.Windows,
  Url.Parser,
  WebIpc.Wire,
  WebView.Sites,
  WebView.PrintWire;

const
  { The display port's margin at most (device rows each side). }
  DisplayPortMarginLimit = 1024;
  DialogTimeout = -1;
  ClipboardTimeout = 5000;
  AboutTimeout = 10000;
  FaviconLimit = 256;

constructor TContentView.Create(Context: TContentContext; ViewId: LongWord; constref Setup: TIpcViewSetup);
begin
  inherited Create;
  FContext := Context;
  FViewId := ViewId;
  FHost := TContentControlHost.Create;
  FHost.Scale.ScalePercent := Setup.Geometry.ScalePercent;
  FHost.Scale.Dpi := Setup.Geometry.Dpi;
  UseScale(Setup.Geometry.ScalePercent, Setup.Geometry.Dpi);
  FRoot := CreateRootControl(FHost);
  FEngine := TWebEngineView.Create(FRoot);
  FEngine.Align := AlignClient;
  FEngine.NetworkContext := Context.Network;
  FEngine.LocalStorage := Context.Storage;
  FEngine.IndexedDb := Context.IndexedDb;
  FScriptingWanted := Setup.ScriptingEnabled;
  FEngine.ScriptingEnabled := Setup.ScriptingEnabled;
  FEngine.OnElementPicked := @EngineElementPicked;
  FEngine.OnTitleChanged := @EngineTitleChanged;
  FEngine.OnMediaSession := @EngineMediaSession;
  FEngine.OnLocationChanged := @EngineLocationChanged;
  FEngine.OnLoadingStateChanged := @EngineLoadingStateChanged;
  FEngine.OnFaviconChanged := @EngineFaviconChanged;
  FEngine.OnStatusText := @EngineStatusText;
  FEngine.OnHistoryChanged := @EngineHistoryChanged;
  FEngine.OnZoomChanged := @EngineZoomChanged;
  FEngine.OnLinkClicked := @EngineLinkClicked;
  FEngine.OnDownloadRequested := @EngineDownloadRequested;
  FEngine.OnNavigationFailed := @EngineNavigationFailed;
  FEngine.OnNavigationAborted := @EngineNavigationAborted;
  FEngine.OnContextMenuRequested := @EngineContextMenu;
  FEngine.OnConfirmUnload := @EngineConfirmUnload;
  FEngine.OnScriptAlert := @EngineScriptAlert;
  FEngine.OnPrintRequested := @EnginePrintRequested;
  FEngine.OnStartDrag := @EngineStartDrag;
  FEngine.OnScriptConfirm := @EngineScriptConfirm;
  FEngine.OnScriptPrompt := @EngineScriptPrompt;
  FEngine.OnConsoleMessage := @EngineConsole;
  FEngine.OnPopupMenu := @EnginePopupMenu;
  FEngine.OnFormPicker := @EngineFormPicker;
  FEngine.OnReadClipboard := @EngineReadClipboard;
  FEngine.OnWriteClipboard := @EngineWriteClipboard;
  FEngine.OnSelectionChanged := @EngineSelectionChanged;
  FEngine.OnNavigationRequest := @EngineNavigationRequest;
  FEngine.OnPopupBlocked := @EnginePopupBlocked;
  FEngine.OnFullscreenRequest := @EngineFullscreenRequest;
  FHost.OnLockPointer := @HostLockPointer;
  FEngine.Navigable.Fetcher.AboutPageProvider := @ProvideAboutPage;
  if Setup.Zoom <> 1 then
    FEngine.Zoom := Setup.Zoom;
  FVisible := True;
  ApplyGeometry(Setup.Geometry);
  SetVisible(Setup.Visible);
  SetFocused(Setup.Focused);
end;

destructor TContentView.Destroy;
begin
  FMenu.Free;
  FRoot.Free;
  FHost.Free;
  FSurface.Free;
  inherited Destroy;
end;

procedure TContentView.Send(Kind: Word; const Payload: TBytes);
begin
  FContext.Connection.Send(Kind, FViewId, Payload);
end;

function TContentView.Call(Kind: Word; const Payload: TBytes; Timeout: Int64): TIpcMessage;
begin
  Result := FContext.Connection.Call(Kind, FViewId, Payload, Timeout);
end;

procedure TContentView.ApplyGeometry(constref Geometry: TIpcViewGeometry);
var
  Info: TIpcSurfaceInfo;
  Section: Int64;
begin
  FHost.Scale.ScalePercent := Geometry.ScalePercent;
  FHost.Scale.Dpi := Geometry.Dpi;
  UseScale(Geometry.ScalePercent, Geometry.Dpi);
  FRoot.SetPixelBounds(MakeRectangle(0, 0, Geometry.Width, Geometry.Height));
  if (Geometry.Width <> FWidth) or (Geometry.Height <> FHeight) or (FSurface = nil) then
  begin
    FWidth := Geometry.Width;
    FHeight := Geometry.Height;
    FreeAndNil(FSurface);
    { Below the picture: the display port (the viewport and half its
      height above and below) and the fixed boxes' layer. }
    FPortMargin := Min(FHeight div 2, DisplayPortMarginLimit);
    FPortTop := FHeight;
    FFixedTop := FPortTop + FHeight + 2 * FPortMargin;
    FStickyTop := FFixedTop + FHeight;
    FSurface := TSharedSurface.CreateNew(FWidth, FStickyTop + FHeight);
    if FSurface = nil then
    begin
      { No memory for the port: the picture alone. }
      FPortMargin := 0;
      FPortTop := 0;
      FFixedTop := 0;
      FStickyTop := 0;
      FSurface := TSharedSurface.CreateNew(FWidth, FHeight);
    end;
    FEngine.DisplayPortMargin := FPortMargin;
    if FSurface <> nil then
    begin
      Inc(FSurfaceId);
      Info.SurfaceId := FSurfaceId;
      Info.Width := FWidth;
      Info.Height := FSurface.Surface.Height;
      Info.StrideBytes := FSurface.StrideBytes;
      Section := FSurface.DuplicateSection;
      if Section >= 0 then
        FContext.Connection.Send(IpcSurfaceCreated, FViewId, EncodeSurfaceInfo(Info), [Section]);
      { The old surface's frame is not waited for. }
      FAwaitingAck := False;
    end;
  end;
  FHost.DamageAll(FWidth, FHeight);
end;

procedure TContentView.SetVisible(Value: Boolean);
begin
  FVisible := Value;
  FEngine.Visible := Value;
  if Value then
    FHost.DamageAll(FWidth, FHeight);
end;

procedure TContentView.SetFocused(Value: Boolean);
begin
  if Value then
    FHost.FocusControl(FEngine)
  else
    FHost.FocusControl(nil);
end;

procedure TContentView.Handle(Message: TIpcMessage);
var
  X, Y: Double;
  First, Second: string;
  Number, Other: LongInt;
begin
  case Message.Kind of
    IpcNavigate: NavigateTo(Message.Payload);
    IpcLoadHtml:
      begin
        DecodeTexts(Message.Payload, First, Second);
        FEngine.LoadHtml(First, Second);
      end;
    IpcGoBack: FEngine.GoBack;
    IpcGoForward: FEngine.GoForward;
    IpcReload: FEngine.Reload(DecodeFlag(Message.Payload));
    IpcStop: FEngine.Stop;
    IpcResize: ApplyGeometry(DecodeGeometry(Message.Payload));
    IpcSetVisible: SetVisible(DecodeFlag(Message.Payload));
    IpcFullscreenChanged:
      if not DecodeFlag(Message.Payload) then
        FEngine.FullscreenEnded;
    IpcPointerLockChanged:
      if not DecodeFlag(Message.Payload) then
        FEngine.PointerLockEnded;
    IpcSetFocus: SetFocused(DecodeFlag(Message.Payload));
    IpcSetZoom: FEngine.Zoom := DecodeReal(Message.Payload);
    IpcInput: HandleInput(DecodeInputEvent(Message.Payload));
    IpcFind: Find(Message);
    IpcSelectAll: FEngine.SelectAll;
    IpcCopySelection: FEngine.CopySelection;
    IpcClearSelection: FEngine.ClearSelection;
    IpcScrollBy:
      begin
        DecodeReals(Message.Payload, X, Y);
        FEngine.ScrollBy(X, Y);
      end;
    IpcScrollTo:
      begin
        DecodeReals(Message.Payload, X, Y);
        FEngine.ScrollTo(X, Y);
      end;
    IpcFrameAck:
      if LongWord(DecodeNumber(Message.Payload)) = FFrameNumber then
        FAwaitingAck := False;
    IpcMenuChosen:
      begin
        DecodeNumbers(Message.Payload, Number, Other);
        ChooseMenuItem(LongWord(Number), Other);
      end;
    IpcSetScripting:
      begin
        FScriptingWanted := DecodeFlag(Message.Payload);
        ApplyScripting(FEngine.Url);
      end;
    IpcPickElement: HandlePicker(Message.Payload);
    IpcFormPickerAnswer: FEngine.AnswerFormPicker(DecodeFormPickerAnswer(Message.Payload));
    IpcDropFiles: DropFiles(Message.Payload);
    IpcDragEvent: TakeDragEvent(Message.Payload);
    IpcComposition: TakeComposition(Message.Payload);
    IpcMediaSessionAction: FEngine.MediaSessionAction(DecodeText(Message.Payload));
    IpcViewCommand: HandleCommand(DecodeNumber(Message.Payload));
    IpcGoToHistoryOffset: FEngine.GoToHistoryOffset(DecodeNumber(Message.Payload));
    IpcRestoreHistory: RestoreHistory(Message.Payload);
    IpcSetFindHighlight: SetFindHighlight(Message.Payload);
    IpcRequestPageInfo: AnswerPageInfo(Message);
    IpcPrintToPdf: AnswerPrint(Message);
    IpcSetDisplayOptions: ApplyDisplayOptions(Message.Payload);
  end;
end;

procedure TContentView.NavigateTo(const Payload: TBytes);
var
  Open: TIpcOpenUrl;
  Url: TUrlRecord;
  Options: TNavigateOptions;
begin
  Open := DecodeOpenUrl(Payload);
  if not ParseUrl(Open.Url, Url) then
    Exit;
  Options := DefaultNavigateOptions;
  Options.UserInitiated := Open.UserInitiated;
  Options.Replace := Open.Replace;
  if (Open.Method <> '') and (Open.Method <> 'GET') then
  begin
    Options.Method := Open.Method;
    Options.Body := Open.Body;
    Options.ContentType := Open.ContentType;
  end;
  FEngine.NavigateWith(Url, Options);
end;

procedure TContentView.Find(Message: TIpcMessage);
var
  Request: TIpcFindRequest;
  Answer: TIpcFindResult;
  MatchCount: Integer;
begin
  Request := DecodeFindRequest(Message.Payload);
  Answer.Found := FEngine.FindTextDetailed(Request.Needle, Request.Forward, Request.MatchCase, Answer.Wrapped,
    MatchCount);
  Answer.MatchCount := MatchCount;
  FContext.Connection.Reply(Message, EncodeFindResult(Answer));
end;

procedure TContentView.SetFindHighlight(const Payload: TBytes);
var
  Request: TIpcFindRequest;
begin
  Request := DecodeFindRequest(Payload);
  FEngine.SetFindHighlight(Request.Needle, Request.MatchCase);
end;

procedure TContentView.RestoreHistory(const Payload: TBytes);
var
  State: TIpcHistoryState;
  Entries: TWebHistoryList;
  Index: Integer;
begin
  State := DecodeHistoryState(Payload);
  Entries := nil;
  SetLength(Entries, Length(State.Entries));
  for Index := 0 to High(State.Entries) do
  begin
    Entries[Index].Url := State.Entries[Index].Url;
    Entries[Index].Title := State.Entries[Index].Title;
  end;
  FEngine.RestoreHistory(Entries, State.Index);
end;

procedure TContentView.ApplyDisplayOptions(const Payload: TBytes);
var
  Options: TIpcDisplayOptions;
begin
  Options := DecodeDisplayOptions(Payload);
  FEngine.ImagesEnabled := Options.ImagesEnabled;
  FEngine.TextOnlyZoom := Options.TextOnlyZoom;
  FEngine.AuthorStylesEnabled := Options.AuthorStylesEnabled;
  FEngine.PopupsBlocked := Options.PopupsBlocked;
  FEngine.EncodingOverride := Options.EncodingOverride;
  FEngine.ReducedMotion := Options.ReducedMotion;
end;

procedure TContentView.AnswerPageInfo(Message: TIpcMessage);
var
  Info: TWebPageInfo;
  Wire: TIpcPageInfo;
  Index: Integer;
begin
  Info := FEngine.PageInfo;
  Wire := Default(TIpcPageInfo);
  Wire.Url := Info.Url;
  Wire.Title := Info.Title;
  Wire.Referrer := Info.Referrer;
  Wire.ContentType := Info.ContentType;
  Wire.Encoding := Info.Encoding;
  Wire.RenderMode := Info.RenderMode;
  Wire.LastModified := Info.LastModified;
  SetLength(Wire.Meta, Length(Info.Meta));
  for Index := 0 to High(Info.Meta) do
  begin
    Wire.Meta[Index].Name := Info.Meta[Index].Name;
    Wire.Meta[Index].Content := Info.Meta[Index].Content;
  end;
  SetLength(Wire.Media, Length(Info.Media));
  for Index := 0 to High(Info.Media) do
  begin
    Wire.Media[Index].Url := Info.Media[Index].Url;
    Wire.Media[Index].Kind := Info.Media[Index].Kind;
    Wire.Media[Index].AltText := Info.Media[Index].AltText;
    Wire.Media[Index].Width := Info.Media[Index].Width;
    Wire.Media[Index].Height := Info.Media[Index].Height;
  end;
  Wire.FormCount := Info.FormCount;
  Wire.LinkCount := Info.LinkCount;
  FContext.Connection.Reply(Message, EncodePageInfo(Wire));
end;

procedure TContentView.AnswerPrint(Message: TIpcMessage);
var
  Answer: TIpcPrintResult;
  PageCount: Integer;
begin
  Answer := Default(TIpcPrintResult);
  Answer.Pdf := FEngine.PrintToPdf(PrintSettingsFromWire(DecodePrintRequest(Message.Payload)), PageCount);
  Answer.PageCount := PageCount;
  FContext.Connection.Reply(Message, EncodePrintResult(Answer));
end;

procedure TContentView.HandleCommand(Command: LongInt);
begin
  case Command of
    ViewCommandBack: FEngine.GoBack;
    ViewCommandForward: FEngine.GoForward;
    ViewCommandReload: FEngine.Reload;
    ViewCommandCopy: FEngine.CopySelection;
    ViewCommandSelectAll: FEngine.SelectAll;
    ViewCommandPageText: Send(IpcPageText, EncodeText(FEngine.PageText));
    ViewCommandCrash: FContext.CrashRequested := True;
    ViewCommandHang: FContext.HangRequested := True;
  end;
end;

procedure TContentView.ChooseMenuItem(MenuId: LongWord; Tag: LongInt);
var
  Index: Integer;
  Item: TMenuItem;
begin
  if (FMenu = nil) or (MenuId <> FMenuId) or not Assigned(FMenuChosen) then
    Exit;
  for Index := 0 to FMenu.Count - 1 do
  begin
    Item := FMenu.Items[Index];
    if Item.Tag = Tag then
    begin
      FMenuChosen(Item);
      Exit;
    end;
  end;
end;

{ ---- input, as a window gives it to its controls ---- }

procedure TContentView.PointerMoved(X, Y: LongInt; Buttons: LongWord);
var
  Target: TControl;
begin
  if FHost.Pressed <> nil then
  begin
    FHost.Pressed.HandlePointerMove(X, Y, Buttons);
    Exit;
  end;
  Target := FRoot.ControlAt(X, Y);
  if Target <> FHost.Hovered then
  begin
    if FHost.Hovered <> nil then
      FHost.Hovered.HandlePointerLeave;
    FHost.Hovered := Target;
    if Target <> nil then
      Target.HandlePointerEnter;
  end;
  if Target <> nil then
    Target.HandlePointerMove(X, Y, Buttons);
end;

procedure TContentView.HandleKeyDown(constref Input: TIpcInputEvent);
var
  Control: TControl;
begin
  Control := FHost.FocusedControl;
  if Control = nil then
    Control := FEngine;
  while Control <> nil do
  begin
    if Control.HandleKeyDown(Input.Code, Input.Character, Input.Modifiers) then
      Exit;
    Control := Control.Parent;
  end;
  Send(IpcKeyUnhandled, EncodeInputEvent(Input));
end;

procedure TContentView.HandleInput(constref Input: TIpcInputEvent);
var
  Target: TControl;
  Point: TPoint;
begin
  SetHeldModifiers(Input.Modifiers);
  case Input.Kind of
    InputPointerDown:
      begin
        Target := FRoot.ControlAt(Input.X, Input.Y);
        FHost.Pressed := Target;
        if Target <> nil then
          Target.HandlePointerDown(Input.X, Input.Y, Input.Button);
      end;
    InputPointerMove: PointerMoved(Input.X, Input.Y, Input.Button);
    InputPointerMoveLocked: FEngine.MoveLockedPointer(Input.X, Input.Y, Input.Button);
    InputPointerUp:
      begin
        Target := FHost.Pressed;
        FHost.Pressed := nil;
        if Target <> nil then
          Target.HandlePointerUp(Input.X, Input.Y, Input.Button);
      end;
    InputPointerLeave:
      begin
        if FHost.Hovered <> nil then
          FHost.Hovered.HandlePointerLeave;
        FHost.Hovered := nil;
      end;
    InputWheel:
      if FHost.Hovered <> nil then
        FHost.Hovered.HandleWheel(Input.Steps)
      else
        FEngine.HandleWheel(Input.Steps);
    InputKeyDown: HandleKeyDown(Input);
    InputKeyUp:
      if FHost.FocusedControl <> nil then
        FHost.FocusedControl.HandleKeyUp(Input.Code, Input.Modifiers);
    InputContextMenu:
      if Input.FromKeyboard then
      begin
        Point := FEngine.KeyboardContextPoint;
        FEngine.HandleContextMenu(FEngine.PixelBounds.Left + Point.X, FEngine.PixelBounds.Top + Point.Y, True);
      end
      else
        FEngine.HandleContextMenu(Input.X, Input.Y, False);
  end;
  FInputHandled := Input.Sequence;
  Send(IpcInputHandled, EncodeNumber(LongInt(FInputHandled)));
  CheckCursor;
end;

procedure TContentView.CheckCursor;
var
  Over: TControl;
begin
  Over := FHost.Hovered;
  if Over = nil then
    Over := FEngine;
  if Over.PointerShape = FLastCursor then
    Exit;
  FLastCursor := Over.PointerShape;
  Send(IpcCursorChanged, EncodeNumber(LongInt(FLastCursor)));
end;

{ ---- frames ---- }

{ The backing's display port rows painted since the last frame, and its
  fixed layer, copied below the view's picture (row PortTop: the port's
  first row, the backing's row 0). }
function TContentView.CopyDisplayPort(out Damage: TRectangle; out FixedChanged, StickyChanged: Boolean): Boolean;
var
  Canvas: TCanvas;
  Backing: TViewportBacking;
  Rows: TRectangle;
begin
  Result := False;
  Damage := MakeRectangle(0, 0, 0, 0);
  FixedChanged := False;
  StickyChanged := False;
  FStickyLayers := nil;
  Backing := FEngine.Backing;
  if (FPortTop = 0) or (Backing.Margin <> FPortMargin) or (Backing.Surface.Pixels = nil) then
    Exit;
  BeginCanvas(Canvas, FSurface.Surface);
  if Backing.TakePortDamage(Rows) and IntersectRectangles(Rows, MakeRectangle(0, 0, Min(FWidth,
    Backing.Surface.Width), Min(FHeight + 2 * FPortMargin, Backing.Surface.Height)), Damage) then
  begin
    { Whole rows: the browser copies rows. }
    Damage := MakeRectangle(0, Damage.Top, Min(FWidth, Backing.Surface.Width), RectangleHeight(Damage));
    DrawSurface(Canvas, Backing.Surface, Damage, 0, FPortTop + Damage.Top, False, 255);
    Result := True;
  end;
  if Backing.TakeFixedLayerChange and Backing.HasFixedLayer and (Backing.FixedLayer.Height <= FHeight) then
  begin
    DrawSurface(Canvas, Backing.FixedLayer, MakeRectangle(0, 0, Min(FWidth, Backing.FixedLayer.Width),
      Backing.FixedLayer.Height), 0, FFixedTop, False, 255);
    FixedChanged := True;
  end;
  CopyStickyLayers(Canvas, StickyChanged);
end;

{ The backing's sticky layers, one under another from row StickyTop
  (their pixels copied when they were painted again), and where each
  goes at the scroll of the moment with its constraints, for the frame. }
procedure TContentView.CopyStickyLayers(var Canvas: TCanvas; out Changed: Boolean);
var
  Backing: TViewportBacking;
  Index, Count: Integer;
  Row, X, Y: LongInt;
  Layer: TIpcStickyLayer;
  Pixels: TSurface;
begin
  Backing := FEngine.Backing;
  Changed := Backing.TakeStickyLayersChange;
  FStickyLayers := nil;
  if FStickyTop = 0 then
    Exit;
  Row := FStickyTop;
  Count := 0;
  for Index := 0 to High(Backing.StickyLayers) do
  begin
    if Count >= StickyLayerLimit then
      Break;
    Pixels := Backing.StickyLayers[Index].Surface;
    if (Pixels.Pixels = nil) or (Pixels.Width > FWidth) or (Row + Pixels.Height > FStickyTop + FHeight) then
      Continue;
    Layer := Default(TIpcStickyLayer);
    if not Backing.StickyLayerConstraints(Index, Layer.BoxTop, Layer.BoxHeight, Layer.LimitTop, Layer.LimitBottom,
      Layer.InsetTop, Layer.InsetBottom, Layer.HasTop, Layer.HasBottom) then
      Continue;
    Backing.StickyLayerPlace(Index, X, Y);
    Layer.SourceTop := Row;
    Layer.Width := Pixels.Width;
    Layer.Height := Pixels.Height;
    Layer.Left := X;
    Layer.Top := Y;
    if Changed then
      DrawSurface(Canvas, Pixels, MakeRectangle(0, 0, Pixels.Width, Pixels.Height), 0, Row, False, 255);
    Inc(Row, Pixels.Height);
    SetLength(FStickyLayers, Count + 1);
    FStickyLayers[Count] := Layer;
    Inc(Count);
  end;
end;

procedure TContentView.FinishTurn;
var
  PortDamage: TRectangle;
  PortChanged, FixedChanged, StickyChanged: Boolean;
  Area, Damage: TRectangle;
  Canvas: TCanvas;
  Info: TIpcFrameInfo;
  Text: string;
begin
  if FSelectionDirty then
  begin
    FSelectionDirty := False;
    Text := FEngine.SelectedText;
    if Length(Text) > SelectionTextLimit then
      SetLength(Text, SelectionTextLimit);
    Send(IpcSelectionChanged, EncodeText(Text));
  end;
  if (FSurface = nil) or FAwaitingAck or not FVisible then
    Exit;
  FHost.PerformPendingLayout;
  { The display port painted (what of it is in view becomes the view's
    damage) and copied below the picture. }
  if FPortMargin > 0 then
    FEngine.PaintDisplayPort;
  PortChanged := CopyDisplayPort(PortDamage, FixedChanged, StickyChanged);
  { A frame also when input was handled that changed nothing drawn (a
    wheel step at the end of the page): the browser, moving the last
    frame meanwhile, learns where the renderer's scrolling stands. }
  if not FHost.TakeDamage(Damage) or
     not IntersectRectangles(Damage, MakeRectangle(0, 0, FWidth, FHeight), Area) then
  begin
    if (FInputHandled = FInputPresented) and not PortChanged and not FixedChanged and not StickyChanged then
      Exit;
    Area := MakeRectangle(0, 0, 0, 0);
  end
  else
  begin
    BeginCanvas(Canvas, FSurface.Surface);
    NarrowCanvasClip(Canvas, Area);
    FRoot.PaintAll(Canvas);
  end;
  Inc(FFrameNumber);
  Info := Default(TIpcFrameInfo);
  Info.FrameNumber := FFrameNumber;
  Info.SurfaceId := FSurfaceId;
  Info.Width := FWidth;
  Info.Height := FHeight;
  Info.DamageLeft := Area.Left;
  Info.DamageTop := Area.Top;
  Info.DamageRight := Area.Right;
  Info.DamageBottom := Area.Bottom;
  FEngine.GetScrollState(Info.ScrollX, Info.ScrollY, Info.DocumentWidth, Info.DocumentHeight, Info.ViewportWidth,
    Info.ViewportHeight, Info.HasFixedBoxes);
  Info.BackgroundColor := FEngine.CanvasColor;
  if FPortTop > 0 then
  begin
    Info.PortTop := FPortTop;
    Info.PortRows := FHeight + 2 * FPortMargin;
    Info.PortMargin := FPortMargin;
    if PortChanged then
    begin
      Info.PortDamageTop := PortDamage.Top;
      Info.PortDamageBottom := PortDamage.Bottom;
    end;
    if FEngine.Backing.HasFixedLayer then
      Info.FixedTop := FFixedTop;
    Info.FixedChanged := FixedChanged;
    Info.StickyLayers := FStickyLayers;
    Info.StickyChanged := StickyChanged;
  end;
  Info.InputHandled := FInputHandled;
  FInputPresented := FInputHandled;
  Send(IpcFramePresented, EncodeFrameInfo(Info));
  FAwaitingAck := True;
end;

procedure TContentView.ScriptInterrupted;
begin
  Send(IpcScriptInterrupted, nil);
end;

{ ---- what the engine tells ---- }

{ The history with its entries, so the browser's drop-downs and its
  session store need not ask (sent again when a title changes). }
procedure TContentView.SendHistory;
var
  State: TIpcHistoryState;
  Entries: TWebHistoryList;
  Index: Integer;
begin
  State := Default(TIpcHistoryState);
  State.CanGoBack := FEngine.CanGoBack;
  State.CanGoForward := FEngine.CanGoForward;
  Entries := FEngine.HistoryEntries;
  SetLength(State.Entries, Length(Entries));
  for Index := 0 to High(Entries) do
  begin
    State.Entries[Index].Url := Entries[Index].Url;
    State.Entries[Index].Title := Entries[Index].Title;
  end;
  if Length(Entries) = 0 then
    State.Index := -1
  else
    State.Index := FEngine.HistoryIndex;
  Send(IpcHistoryState, EncodeHistoryState(State));
end;

procedure TContentView.EngineMediaSession(Sender: TWebEngineView; const Value: string);
begin
  Send(IpcMediaSessionState, EncodeText(Value));
end;

procedure TContentView.EngineTitleChanged(Sender: TWebEngineView; const Value: string);
begin
  Send(IpcTitleChanged, EncodeText(Value));
  SendHistory;
end;

{ The browser decides; it says IpcFullscreenChanged when it leaves (or
  refuses). }
function TContentView.EngineFullscreenRequest(Sender: TWebEngineView; Enter: Boolean): Boolean;
begin
  Send(IpcFullscreenRequest, EncodeFlag(Enter));
  Result := True;
end;

{ The pointer lock is the browser window's: it answers with
  IpcPointerLockChanged. }
procedure TContentView.HostLockPointer(Control: TControl; Lock: Boolean);
begin
  Send(IpcPointerLockRequest, EncodeFlag(Lock));
end;

procedure TContentView.EnginePopupBlocked(Sender: TWebEngineView; const Url: string);
begin
  Send(IpcPopupBlocked, EncodeText(Url));
end;

procedure TContentView.EngineLocationChanged(Sender: TWebEngineView; const Value: string);
begin
  Send(IpcLocationChanged, EncodeText(Value));
  SendHistory;
end;

procedure TContentView.EngineLoadingStateChanged(Sender: TWebEngineView; State: TLoadingState);
begin
  Send(IpcLoadingStateChanged, EncodeNumber(Ord(State)));
end;

procedure TContentView.EngineFaviconChanged(Sender: TWebEngineView);
var
  Icon: TIpcFavicon;
  Image: TImage;
begin
  Icon := Default(TIpcFavicon);
  Image := Sender.Favicon;
  if (Image <> nil) and (Image.Width <= FaviconLimit) and (Image.Height <= FaviconLimit) then
  begin
    Icon.Width := Image.Width;
    Icon.Height := Image.Height;
    SetLength(Icon.Pixels, Image.Width * Image.Height);
    if Length(Icon.Pixels) > 0 then
      Move(Image.Line(0)^, Icon.Pixels[0], Length(Icon.Pixels) * 4);
  end;
  Send(IpcFaviconChanged, EncodeFavicon(Icon));
end;

procedure TContentView.EngineStatusText(Sender: TWebEngineView; const Value: string);
begin
  Send(IpcStatusText, EncodeText(Value));
end;

procedure TContentView.EngineHistoryChanged(Sender: TWebEngineView);
begin
  SendHistory;
end;

procedure TContentView.EngineZoomChanged(Sender: TWebEngineView);
begin
  Send(IpcZoomChanged, EncodeReal(Sender.Zoom));
end;

procedure TContentView.EngineLinkClicked(Sender: TWebEngineView; const Url: string; Disposition: TLinkDisposition;
  var Handled: Boolean);
var
  Writer: TIpcWriter;
begin
  Writer := TIpcWriter.Create;
  try
    Writer.WriteString(Url);
    Writer.WriteByte(Ord(Disposition));
    Send(IpcLinkClicked, Writer.Data);
  finally
    Writer.Free;
  end;
  { A new tab or window is the browser's to open. }
  Handled := Disposition <> LinkInView;
end;

procedure TContentView.EngineDownloadRequested(Sender: TWebEngineView; constref Download: TDownloadInfo);
var
  Writer: TIpcWriter;
begin
  Writer := TIpcWriter.Create;
  try
    Writer.WriteString(Download.Url);
    Writer.WriteString(Download.MimeType);
    Writer.WriteString(Download.FileName);
    Send(IpcDownloadRequested, Writer.Data);
  finally
    Writer.Free;
  end;
end;

procedure TContentView.EngineNavigationFailed(Sender: TWebEngineView; const Url, Reason: string);
begin
  Send(IpcNavigationFailed, EncodeTexts(Url, Reason));
end;

{ The history goes with it: the entry the browser put up for the
  navigation is not one. }
procedure TContentView.EngineNavigationAborted(Sender: TWebEngineView);
begin
  Send(IpcNavigationAborted, nil);
  SendHistory;
end;

procedure TContentView.EngineContextMenu(Sender: TWebEngineView; constref Info: TWebContextInfo;
  var Handled: Boolean);
var
  Wire: TIpcContextInfo;
begin
  Wire.X := Info.X;
  Wire.Y := Info.Y;
  Wire.FromKeyboard := Info.FromKeyboard;
  Wire.LinkUrl := Info.LinkUrl;
  Wire.LinkText := Info.LinkText;
  Wire.ImageUrl := Info.ImageUrl;
  Wire.SelectedText := Info.SelectedText;
  Wire.InTextField := Info.InTextField;
  Wire.BackgroundImageUrl := Info.BackgroundImageUrl;
  Wire.IsEditable := Info.IsEditable;
  Wire.FrameUrl := Info.FrameUrl;
  Wire.CanCopy := Info.CanCopy;
  Send(IpcContextMenu, EncodeContextInfo(Wire));
  { The browser shows its menu (or the view's own). }
  Handled := True;
end;

function TContentView.EngineConfirmUnload(Sender: TWebEngineView): Boolean;
var
  Answer: TIpcMessage;
begin
  Result := True;
  Answer := Call(IpcConfirmUnload, nil, DialogTimeout);
  if Answer = nil then
    Exit;
  try
    Result := DecodeDialogAnswer(Answer.Payload).Accepted;
  finally
    Answer.Free;
  end;
end;

function AskDialog(View: TContentView; Kind: Byte; const Message, Suggested: string): TIpcDialogAnswer;
var
  Request: TIpcDialogRequest;
  Answer: TIpcMessage;
begin
  Result := Default(TIpcDialogAnswer);
  Request.Kind := Kind;
  Request.Message := Message;
  Request.DefaultText := Suggested;
  Answer := View.Call(IpcScriptDialog, EncodeDialogRequest(Request), DialogTimeout);
  if Answer = nil then
    Exit;
  try
    Result := DecodeDialogAnswer(Answer.Payload);
  finally
    Answer.Free;
  end;
end;

procedure TContentView.EnginePrintRequested(Sender: TWebEngineView);
begin
  Send(IpcPrintRequested, nil);
end;

procedure TContentView.EngineScriptAlert(Sender: TWebEngineView; const Value: string);
begin
  AskDialog(Self, DialogAlert, Value, '');
end;

function TContentView.EngineScriptConfirm(Sender: TWebEngineView; const Message: string): Boolean;
begin
  Result := AskDialog(Self, DialogConfirm, Message, '').Accepted;
end;

function TContentView.EngineScriptPrompt(Sender: TWebEngineView; const Message, Default: string;
  out Answer: string): Boolean;
var
  Reply: TIpcDialogAnswer;
begin
  Reply := AskDialog(Self, DialogPrompt, Message, Default);
  Answer := Reply.Text;
  Result := Reply.Accepted;
end;

procedure TContentView.EngineConsole(Sender: TWebEngineView; const Level, Value: string);
begin
  Send(IpcConsoleMessage, EncodeTexts(Level, Value));
end;

function TContentView.EnginePopupMenu(Sender: TWebEngineView; Menu: TMenuItem; X, Y: LongInt;
  OnChosen: TMenuItemEvent): Boolean;
var
  Wire: TIpcPopupMenu;
  Index: Integer;
  Item: TMenuItem;
begin
  Inc(FMenuId);
  FMenu := Menu;
  FMenuChosen := OnChosen;
  Wire.MenuId := FMenuId;
  Wire.X := X;
  Wire.Y := Y;
  Wire.Items := nil;
  SetLength(Wire.Items, Menu.Count);
  for Index := 0 to Menu.Count - 1 do
  begin
    Item := Menu.Items[Index];
    Wire.Items[Index] := Default(TIpcMenuItem);
    Wire.Items[Index].Caption := Item.Text;
    Wire.Items[Index].Shortcut := Item.ShortcutText;
    Wire.Items[Index].Tag := Item.Tag;
    Wire.Items[Index].Enabled := Item.Enabled;
    Wire.Items[Index].Checked := Item.Checked;
    Wire.Items[Index].Separator := Item.IsSeparator;
  end;
  Send(IpcPopupMenu, EncodePopupMenu(Wire));
  Result := True;
end;

function TContentView.EngineFormPicker(Sender: TWebEngineView; constref Request: TFormPickerRequest): Boolean;
begin
  Send(IpcFormPicker, EncodeFormPickerRequest(Request));
  Result := True;
end;

{ The point comes as the answer's value ("x,y"), the files as its files. }
procedure TContentView.DropFiles(const Payload: TBytes);
var
  Dropped: TFormPickerAnswer;
  Comma: Integer;
begin
  Dropped := DecodeFormPickerAnswer(Payload);
  Comma := Pos(',', Dropped.Value);
  if Comma = 0 then
    Exit;
  FEngine.DropFiles(StrToIntDef(Copy(Dropped.Value, 1, Comma - 1), -1),
    StrToIntDef(Copy(Dropped.Value, Comma + 1, MaxInt), -1), Dropped.Files);
end;

{ A drag from elsewhere (the browser's TWebView passes it on). }
procedure TContentView.TakeDragEvent(const Payload: TBytes);
var
  Event: TIpcDragEvent;
  Drag: TDragPayload;
begin
  Event := DecodeDragEvent(Payload);
  Drag := Default(TDragPayload);
  Drag.Text := Event.Text;
  Drag.Url := Event.Url;
  if Length(Event.Files) > 0 then
    Drag.Files := DecodeFormPickerAnswer(Event.Files).Files;
  case Event.Kind of
    IpcDragOver: FEngine.DragOverAt(Event.X, Event.Y, Drag);
    IpcDragLeave: FEngine.DragLeftView;
    IpcDragDrop: FEngine.DropAt(Event.X, Event.Y, Drag);
  end;
end;

procedure TContentView.TakeComposition(const Payload: TBytes);
var
  Composition: TIpcComposition;
begin
  Composition := DecodeComposition(Payload);
  case Composition.Kind of
    IpcCompositionUpdate: FEngine.SetCompositionText(Composition.Text);
    IpcCompositionCommit: FEngine.CommitCompositionText(Composition.Text);
    IpcCompositionCancel: FEngine.CancelCompositionText;
  end;
end;

{ The page started a drag: the browser starts the system's (the button
  let go, which comes as input, ends it here). }
function TContentView.EngineStartDrag(Sender: TWebEngineView; constref Payload: TDragPayload): Boolean;
begin
  Send(IpcStartDrag, EncodeTexts(Payload.Text, Payload.Url));
  Result := True;
end;

function TContentView.EngineReadClipboard(Sender: TWebEngineView): string;
var
  Answer: TIpcMessage;
begin
  Result := '';
  Answer := Call(IpcClipboardRead, nil, ClipboardTimeout);
  if Answer = nil then
    Exit;
  try
    Result := DecodeText(Answer.Payload);
  finally
    Answer.Free;
  end;
end;

procedure TContentView.EngineWriteClipboard(Sender: TWebEngineView; const Value: string);
begin
  Send(IpcClipboardWrite, EncodeText(Value));
end;

procedure TContentView.EngineSelectionChanged(Sender: TWebEngineView);
begin
  FSelectionDirty := True;
end;

{ A top-level navigation (or where its redirects ended) to another site
  goes to the browser, which moves the view to that site's process. }
function TContentView.EngineNavigationRequest(Sender: TWebEngineView; constref Url: TUrlRecord;
  constref Options: TNavigateOptions; AtResponse: Boolean): Boolean;
var
  Site: string;
  Open: TIpcOpenUrl;
begin
  Site := SiteOfUrl(Url);
  if (Site = '') or (Site = FContext.Site) then
  begin
    { The page's address is known at the response: "no-scripting". }
    if AtResponse then
      ApplyScripting(SerializeUrl(Url));
    Exit(True);
  end;
  Open := Default(TIpcOpenUrl);
  Open.Url := SerializeUrl(Url);
  Open.Disposition := Ord(LinkInView);
  Open.Method := Options.Method;
  Open.Body := Options.Body;
  Open.ContentType := Options.ContentType;
  Open.Replace := Options.Replace;
  Open.UserInitiated := Options.UserInitiated;
  Send(IpcOpenUrl, EncodeOpenUrl(Open));
  Result := False;
end;

procedure TContentView.ApplyScripting(const PageUrl: string);
var
  Allowed: Boolean;
begin
  Allowed := FScriptingWanted;
  if Allowed and (ContentBlocker <> nil) and (PageUrl <> '') then
    Allowed := not ContentBlocker.PageSwitchOn(PageUrl, SwitchNoScripting);
  if FEngine.ScriptingEnabled <> Allowed then
    FEngine.ScriptingEnabled := Allowed;
end;

function TContentView.PageHostname: string;
begin
  Result := HostnameFromUrl(FEngine.Url);
end;

procedure TContentView.SendBlockingEvents(const Text: string);
begin
  Send(IpcBlockingEvents, EncodeText(Text));
end;

{ The element picker: a number (1 pick, 0 stop, 2 preview, 3 hide, 4
  show the last hidden again) and a selector. }
procedure TContentView.HandlePicker(const Payload: TBytes);
var
  Command, Selector: string;
begin
  DecodeTexts(Payload, Command, Selector);
  case StrToIntDef(Command, -1) of
    0:
      begin
        FEngine.Picking := False;
        FEngine.PreviewSelector('');
      end;
    1: FEngine.Picking := True;
    2: FEngine.PreviewSelector(Selector);
    3: FEngine.HideSelector(Selector);
    4: FEngine.UnhideLastSelector;
  end;
end;

procedure TContentView.EngineElementPicked(Sender: TWebEngineView; const PathText, ResourceUrl, Selector: string);
begin
  Send(IpcElementPicked, EncodeTexts(PathText, ResourceUrl + #10 + Selector + #10 + FEngine.Url));
end;

function TContentView.ProvideAboutPage(const Path: string; out Html: string): Boolean;
var
  Answer: TIpcMessage;
  Reader: TIpcReader;
begin
  Html := '';
  Result := False;
  if FContext.Site <> SiteBrowserPages then
    Exit;
  Answer := Call(IpcAboutPage, EncodeText(Path), AboutTimeout);
  if Answer = nil then
    Exit;
  try
    Reader := TIpcReader.Create(Answer.Payload);
    try
      Result := Reader.ReadBoolean;
      Html := Reader.ReadString;
    finally
      Reader.Free;
    end;
  finally
    Answer.Free;
  end;
end;

end.
