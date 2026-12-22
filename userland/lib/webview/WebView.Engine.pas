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
  TWebEngineView: the page engine behind TWebView (WebView.Control), a
  control hosted by a browser's content process (/bin/webcontent, in a
  control host without a window) or by a view in the program itself.
  It owns a page (libweb's TWebPage: event loop, fetcher over its
  network context - the program's, or a content process's transport -
  navigable), the
  resource sink that hands loaded sheets, images and fonts to layout,
  and the active document's layout and painter.

    View := TWebEngineView.Create(Root);
    View.Align := AlignClient;
    View.OnTitleChanged := @TitleChanged;
    View.Navigate('https://example.com/');
    View.LoadHtml('<p>Hello</p>', 'about:blank');

  - The event loop runs on the GUI thread: other threads wake it with a
    posted message, its timers on a TTimer, rendering on a frame timer
    (layout, then a repaint when what is painted changed).
  - Painting: the viewport is painted into a surface of its own and
    copied to the window; only what changed is painted again (a scroll
    moves the pixels and paints the strip that came into view, unless
    the page has fixed boxes or the step is not whole pixels).
  - Scrolling: the theme's scroll bars for the viewport; the wheel, the
    arrow keys, Page Up and Down, Space, Home and End; the wheel scrolls
    a scroll container under the pointer first (with a thin bar of the
    theme's colours drawn in it).
  - The pointer: :hover and :active states, the CSS cursor (the hand
    over links, the text beam over text), links followed on a click
    (OnLinkClicked first: the host may handle it, as a new tab for a
    middle click or Ctrl+click), the hovered link's URL in
    OnStatusText; text selected by dragging (a double click selects a
    word), copied with Ctrl+C (the system clipboard).
  - The keyboard: Tab and Shift+Tab move the page's focus between links
    and form controls (:focus, :focus-visible), Enter follows a link or
    presses a button, Space toggles a check box.
  - Form controls: typing into text fields and text areas, check boxes,
    radio buttons, buttons (a submit button submits its form, GET or
    POST), selects (a pop-up menu of the options).
  - Find in page (FindText), zoom (Ctrl+plus, Ctrl+minus, Ctrl+0,
    Ctrl+wheel: the CSS-to-device scale is the display's times the
    zoom), context menus (OnContextMenu, else a menu of its own).
  - Scripting: libweb's TPageScriptExecutor (the DOM bindings over the
    page's loop) unless ScriptingEnabled is False, or the executor
    ScriptExecutorFactory (or DefaultScriptExecutorFactory) makes; the
    page's prompts come to OnScriptAlert, OnScriptConfirm and
    OnScriptPrompt (the page's tasks wait meanwhile), its console to
    OnConsoleMessage.
}
unit WebView.Engine;

{$mode objfpc}
{$H+}

interface

uses
  Classes,
  SysUtils,
  Drawing.Colors,
  Drawing.Canvas,
  Drawing.Surfaces,
  Drawing.Rectangles,
  Drawing.Regions,
  Image.Model,
  Css.ElementAdapter,
  WebView.DirtyAreas,
  WebView.ViewportBacking,
  Web.Layout.FrameSchedule,
  Windowing.Messages,
  Controls.Base,
  Controls.ScrollBar,
  Controls.Timers,
  Controls.Menus,
  Web.Dom,
  Web.Layout.Boxes,
  Web.Navigation.Navigables,
  Web.Navigation.Pages,
  Web.Loading.Scripts,
  Web.Loading.LayoutSink,
  Web.Layout.Document,
  Web.Paint.Painter,
  Web.Frames.Views,
  Web.Fetch.NetworkContexts,
  Web.Storage,
  Web.IndexedDb.Service,
  Web.ScriptEnvironment,
  Web.Loading.Images,
  Web.Script.PageScripting,
  WebView.PrintSettings,
  Url.Records,
  WebView.Types,
  WebView.TextIndex,
  WebView.TextGroups,
  WebView.PageSelection,
  WebView.FieldEditing,
  WebView.DragEvents,
  WebView.Composition,
  WebView.Elements,
  WebView.MouseEvents,
  WebView.PickerValues,
  WebView.FormPickers,
  Web.Dom.FormControls,
  Css.Stylesheets;

const
  { The web view's own messages (below MessageUser: a library's). }
  MessageWebViewWake = $0F01;

type
  TWebEngineView = class;

  { Makes the script engine for a view's page (the DOM bindings). }
  TScriptExecutorFactory = function(View: TWebEngineView; Page: TWebPage): TScriptExecutor;

  TLinkDisposition = WebView.Types.TLinkDisposition;
  TWebContextInfo = WebView.Types.TWebContextInfo;

  { An element and its ancestors (each retained while listed). }
  TElementChain = array of TElement;

  TWebEngineViewEvent = procedure(Sender: TWebEngineView) of object;
  TWebEngineViewTextEvent = procedure(Sender: TWebEngineView; const Text: string) of object;
  { The element picker picked an element: it and its ancestors
    (ContentBlocking.PickerFilters' text), its resource's address and
    its place in the document as a selector. }
  TWebEngineViewPickedEvent = procedure(Sender: TWebEngineView; const PathText, ResourceUrl, Selector: string)
    of object;
  { The content blocker's sheets over a page: the picker's outline, a
    filter's preview, what was hidden. }
  TOverlaySlot = (OverlayHighlight, OverlayPreview, OverlayHidden);
  { The page asks to show an element fullscreen (Enter) or to leave: True
    when the host does (the browser window fills the screen). }
  TWebEngineViewFullscreenEvent = function(Sender: TWebEngineView; Enter: Boolean): Boolean of object;
  TWebEngineViewLoadingEvent = procedure(Sender: TWebEngineView; State: TLoadingState) of object;
  TWebEngineViewLinkEvent = procedure(Sender: TWebEngineView; const Url: string; Disposition: TLinkDisposition;
    var Handled: Boolean) of object;
  TWebEngineViewDownloadEvent = procedure(Sender: TWebEngineView; constref Download: TDownloadInfo) of object;
  TWebEngineViewFailureEvent = procedure(Sender: TWebEngineView; const Url, Reason: string) of object;
  TWebEngineViewContextEvent = procedure(Sender: TWebEngineView; constref Info: TWebContextInfo; var Handled: Boolean) of object;
  TWebEngineViewConfirmEvent = function(Sender: TWebEngineView): Boolean of object;
  TWebEngineViewScriptConfirmEvent = function(Sender: TWebEngineView; const Message: string): Boolean of object;
  TWebEngineViewScriptPromptEvent = function(Sender: TWebEngineView; const Message, Default: string; out Answer: string): Boolean
    of object;
  TWebEngineViewConsoleEvent = procedure(Sender: TWebEngineView; const Level, Text: string) of object;
  { A pop-up menu at (X, Y) of the view's pixels: True when the host
    shows it (and calls OnChosen with the item picked). }
  TWebEngineViewMenuEvent = function(Sender: TWebEngineView; Menu: TMenuItem; X, Y: LongInt;
    OnChosen: TMenuItemEvent): Boolean of object;
  TWebEngineViewClipboardReadEvent = function(Sender: TWebEngineView): string of object;
  { A form control's picker (a date, a colour, files): True when the host
    shows it (and calls AnswerFormPicker with the choice). }
  TWebEngineViewPickerEvent = function(Sender: TWebEngineView; constref Request: TFormPickerRequest): Boolean
    of object;
  { The page started a drag of Payload (WebView.DragEvents): True when
    the host carries it on (the button let go ends it, PointerUp). }
  TWebEngineViewDragEvent = function(Sender: TWebEngineView; constref Payload: TDragPayload): Boolean of object;
  TWebEngineViewNavigationEvent = function(Sender: TWebEngineView; constref Url: TUrlRecord;
    constref Options: TNavigateOptions; AtResponse: Boolean): Boolean of object;

  TWebEngineView = class(TControl)
  private
    FPage: TWebPage;
    FSink: TLayoutResourceSink;
    FObserver: TNavigableObserver;
    FExecutor: TScriptExecutor;
    FScriptExecutorFactory: TScriptExecutorFactory;
    FScriptingEnabled: Boolean;
    { Script prompts (modal dialogs) are open: the page waits. }
    FModalDepth: Integer;
    FOnScriptAlert: TWebEngineViewTextEvent;
    FOnPrintRequested: TWebEngineViewEvent;
    { Drags into the page and out of it, and text being composed
      (WebView.Engine.DragDrop.inc, WebView.Engine.Composition.inc). }
    FDropSession: TDropSession;
    FDragSource: TDragSourceSession;
    FPressInSelection: Boolean;
    FComposition: TFieldComposition;
    FOnStartDrag: TWebEngineViewDragEvent;
    FOnScriptConfirm: TWebEngineViewScriptConfirmEvent;
    FOnScriptPrompt: TWebEngineViewScriptPromptEvent;
    FOnConsoleMessage: TWebEngineViewConsoleEvent;
    FDocument: TDocument;
    FLayout: TDocumentLayout;
    FPainter: TDocumentPainter;
    { Painting: the viewport's picture and what in it is out of date. }
    FBacking: TViewportBacking;
    { Rows of display port painted above and below the viewport (a host
      that moves the picture itself sets them). }
    FDisplayPortMargin: LongInt;
    { Whether a frame lays out: render-blocking sheets, parser batches. }
    FSchedule: TFrameSchedule;
    { How long the last layout took and when it ended (milliseconds):
      a slow page is laid out again only after the GUI had twice that
      to itself (UpdateLayout). }
    FLayoutCost: QWord;
    FLayoutDoneAt: QWord;
    { How long the last frame's work and the last paint took
      (milliseconds): while CSS animations run, the next frame waits
      twice as long as both together (RequestAnimationFrame), so a page
      whose frames are costly leaves the GUI half its time. }
    FFrameCost: QWord;
    FPaintCost: QWord;
    FListHasFixed: Boolean;
    FFixedCheckedVersion: LongWord;
    FFixedChecked: Boolean;
    { Scrolling. }
    FVerticalBar: TScrollBar;
    FHorizontalBar: TScrollBar;
    FSyncingBars: Boolean;
    FHasPendingRestore: Boolean;
    FPendingRestoreX, FPendingRestoreY: Double;
    FPendingFragment: TElement;
    FHasPendingFragment: Boolean;
    { The loop. }
    FWakePending: LongInt;
    FLoopTimer: TTimer;
    FFrameTimer: TTimer;
    { State told to the host. }
    FUrl: string;
    FTitle: string;
    FState: TLoadingState;
    FFavicon: TImage;
    FStatusText: string;
    FZoom: Double;
    { The pointer and the focus. }
    FHoverChain: TElementChain;
    FActiveChain: TElementChain;
    FFocusedElement: TElement;
    FFocusVisible: Boolean;
    { The value a focused text control had when it got the focus (change
      fires when it leaves with another). }
    FFocusValue: string;
    { Hears the document's focus changes (script's focus() too). }
    FDocumentObserver: TDocumentObserver;
    { Script's layout questions (getBoundingClientRect ...). }
    FScriptLayout: TObject;
    { The character each key typed when pressed (keyup's key). }
    FKeyCharacters: array[0..511] of LongWord;
    FPressedLink: TElement;
    FPressedControl: TElement;
    { The element the left button went down on (click goes to it when it
      comes up there), the buttons held (MouseEvent.buttons). }
    FPressedTarget: TElement;
    FButtonsHeld: Word;
    FPressButton: LongWord;
    FPressX, FPressY: LongInt;
    FDragged: Boolean;
    { A range input being dragged, and its value when the drag began. }
    FRangeControl: TElement;
    FRangeStartValue: string;
    { An inner scroll container's thumb being dragged: the container,
      the axis, where the pointer and the scroll were when it began, and
      the scroll per pointer pixel. }
    FBarDragNode: TNode;
    FBarDragVertical: Boolean;
    FBarDragStart: LongInt;
    FBarDragScroll: Single;
    FBarDragRatio: Double;
    { A drag selecting in the pressed text control, from FFieldAnchor
      (UTF-16 code units). }
    FFieldSelecting: Boolean;
    FFieldAnchor: Integer;
    FLastPointerX, FLastPointerY: LongInt;
    FLastClickTime: QWord;
    FLastClickX, FLastClickY: LongInt;
    { Selection and find. }
    { The user's selection over the page's text (the document's
      Selection both ways). }
    FSelection: TPageSelection;
    { A selection in a frame's document (WebView.Engine.FrameSelection.inc):
      the document (held; nil: none) and the layout and painter it is
      attached to. }
    FFrameSelection: TPageSelection;
    FSelectionDocument: TDocument;
    FFrameSelectionLayout: TDocumentLayout;
    FFrameSelectionPainter: TDocumentPainter;
    FSelecting: Boolean;
    { Clicks in a row at one place (1 a click, 2 a double click, 3 a
      triple click): the word, then the line. }
    FClickCount: Integer;
    FFindText: string;
    { Every match of a needle painted highlighted (WebView.Engine.Find.inc),
      found again whenever the text index is built again. }
    FHighlightNeedle: string;
    FHighlightMatchCase: Boolean;
    FHighlights: TTextMatchArray;
    FHighlightGeneration: LongWord;
    FHighlightsValid: Boolean;
    { Display options (WebView.Engine.Options.inc). }
    FImagesEnabled: Boolean;
    FTextOnlyZoom: Boolean;
    FAuthorStylesEnabled: Boolean;
    FReducedMotion: Boolean;
    FImageFrameTimer: TTimer;
    FPopupsBlocked: Boolean;
    { The element picker (WebView.Engine.Picker.inc). }
    FPicking: Boolean;
    FPickerHovered: string;
    FOverlaySheets: array[TOverlaySlot] of TCssStyleSheet;
    FOverlayDocument: TDocument;
    { What the zapper hid, in order (UnhideLastSelector takes the last
      back). }
    FHiddenSelectors: array of string;
    FOnElementPicked: TWebEngineViewPickedEvent;
    FEncodingOverride: string;
    { Fullscreen and the pointer lock (WebView.Engine.ScreenModes.inc). }
    FOnFullscreenRequest: TWebEngineViewFullscreenEvent;
    FPointerLockWanted: Boolean;
    FMovementX, FMovementY: Double;
    FOnPopupBlocked: TWebEngineViewTextEvent;
    { Typing into the focused text field. }
    FFieldEditor: TTextFieldEditor;
    { A select's pop-up. }
    FSelectMenu: TMenuItem;
    FSelectElement: TElement;
    { The control whose picker is open (WebView.Engine.FormPickers.inc)
      and the number its request carries. }
    FPickerElement: TElement;
    FPickerId: LongWord;
    FOnFormPicker: TWebEngineViewPickerEvent;
    FOwnMenu: TMenuItem;
    FMenuLink: string;
    { Events. }
    FOnTitleChanged: TWebEngineViewTextEvent;
    FOnLocationChanged: TWebEngineViewTextEvent;
    FOnLoadingStateChanged: TWebEngineViewLoadingEvent;
    FOnFaviconChanged: TWebEngineViewEvent;
    FOnStatusText: TWebEngineViewTextEvent;
    FOnHistoryChanged: TWebEngineViewEvent;
    FOnZoomChanged: TWebEngineViewEvent;
    FOnLinkClicked: TWebEngineViewLinkEvent;
    FOnDownloadRequested: TWebEngineViewDownloadEvent;
    FOnNavigationFailed: TWebEngineViewFailureEvent;
    FOnNavigationAborted: TWebEngineViewEvent;
    FOnContextMenuRequested: TWebEngineViewContextEvent;
    FOnConfirmUnload: TWebEngineViewConfirmEvent;
    FOnPopupMenu: TWebEngineViewMenuEvent;
    FOnReadClipboard: TWebEngineViewClipboardReadEvent;
    FOnWriteClipboard: TWebEngineViewTextEvent;
    FOnMediaSession: TWebEngineViewTextEvent;
    FOnSelectionChanged: TWebEngineViewEvent;
    FOnNavigationRequest: TWebEngineViewNavigationEvent;
    FNetworkContext: TNetworkContext;
    FLocalStorage: TWebStorageRegistry;
    FIndexedDb: TIndexedDbBackend;
    { Shows Menu at (X, Y) of the view's pixels (OnPopupMenu, else the
      window's pop-up). }
    procedure PopupMenu(Menu: TMenuItem; X, Y: LongInt; OnChosen: TMenuItemEvent);
    procedure SelectionChanged;
    procedure SetScriptingEnabled(Value: Boolean);
    procedure ScriptAlert(const Message: string);
    procedure ScriptPrint;
    procedure FirePrintEvent(const EventType: string);
    function ScriptConfirm(const Message: string): Boolean;
    function ScriptPrompt(const Message, Default: string; out Answer: string): Boolean;
    procedure ScriptConsole(const Level, Line: string);
    { The page and its document. }
    procedure EnsurePage;
    procedure AdoptDocument(Document: TDocument);
    procedure ReleaseDocument;
    procedure ForgetElements;
    { The loop. }
    procedure PageWake(Sender: TObject);
    procedure PostWake;
    procedure PumpEventLoop;
    procedure LoopTimerFired(Sender: TTimer);
    procedure FrameTimerFired(Sender: TTimer);
    procedure RenderingRequested(Sender: TObject);
    procedure RequestFrame;
    procedure RequestAnimationFrame;
    procedure RenderFrameSteps;
    procedure RenderFrame;
    { Geometry. }
    function DeviceScale: Double;
    function ViewportPixelWidth: LongInt;
    function ViewportPixelHeight: LongInt;
    function ViewportCssWidth: Double;
    function ViewportCssHeight: Double;
    { Shown, with a size: a hidden view is not laid out. }
    function HasRoom: Boolean;
    procedure ApplyViewport;
    procedure UpdateLayout(Force: Boolean = False);
    function LayoutDue: Boolean;
    procedure UpdateLayoutRounds;
    { Painting (WebView.Engine.Painting.inc). }
    procedure EnsureBacking;
    procedure PaintBacking;
    procedure InvalidateViewport;
    procedure TakeLayoutDamage;
    function PageHasFixedBoxes: Boolean;
    procedure PaintSelection(var Canvas: TCanvas);
    function FrameSelectionPlace(out OriginX, OriginY: Single; out FrameLayout: TDocumentLayout): Boolean;
    procedure BeginFrameSelection(Document: TDocument);
    procedure EndFrameSelection;
    function FrameTextPositionAt(X, Y: LongInt): TTextPosition;
    procedure PressInFrameText(Document: TDocument; X, Y: LongInt);
    function ExtendFrameSelectionTo(X, Y: LongInt): Boolean;
    procedure PaintFrameSelection(var Canvas: TCanvas);
    { Lazy images near the viewport (WebView.Engine.LazyImages.inc). }
    procedure LoadLazyImagesNearViewport;
    procedure ScrolledNearLazyImages;
    { Animated images (WebView.Engine.ImageAnimations.inc). }
    procedure AdvanceImageAnimations;
    procedure ImageFrameTimerFired(Sender: TTimer);
    { Find (WebView.Engine.Find.inc). }
    procedure EnsureHighlights;
    procedure PaintFindHighlights(var Canvas: TCanvas);
    procedure PaintTextRectangles(var Canvas: TCanvas; constref Rectangles: TTextRectangleArray; Color: LongWord);
    { Display options and pop-ups (WebView.Engine.Options.inc). }
    procedure ApplyDocumentOptions;
    procedure ApplyLoadingSettings;
    procedure SetImagesEnabled(Value: Boolean);
    procedure SetTextOnlyZoom(Value: Boolean);
    procedure SetAuthorStylesEnabled(Value: Boolean);
    procedure SetReducedMotion(Value: Boolean);
    procedure SetEncodingOverride(const Value: string);
    function ScriptOpenWindow(const Url, Target, Features: string; UserActivated: Boolean): Boolean;
    function ScriptReadClipboard(out Contents: string): Boolean;
    function ScriptWriteClipboard(const Contents: string): Boolean;
    procedure ScriptMediaSessionChanged(const State: string);
    function PopupBlockedByFilters(const Url: string): Boolean;
    procedure ApplyHiddenSelectors;
    function ScriptScreenMode(Kind: TScreenModeKind; Enter: Boolean): TScriptPermission;
    { Escape leaves the pointer lock, else fullscreen: True when it did. }
    function LeaveScreenModeByKey: Boolean;
    procedure PaintCaret(var Canvas: TCanvas);
    function ShowsAt(Container: TNode; X, Y: Single): Boolean;
    { Inner scroll containers' bars (WebView.Engine.InnerBars.inc). }
    function InnerBarGeometry(constref Info: TScrollContainerInfo; Vertical: Boolean;
      out Track, Thumb: TRectangle): Boolean;
    procedure PaintInnerScrollBars(var Canvas: TCanvas);
    function InnerBarPress(X, Y: LongInt): Boolean;
    function InnerBarDrag(X, Y: LongInt): Boolean;
    function InnerBarRelease: Boolean;
    { The pointer in text controls (WebView.Engine.FieldPointer.inc). }
    function FieldOffsetAt(Control: TElement; X, Y: LongInt): Integer;
    procedure PressInField(Control: TElement; X, Y: LongInt);
    function PressInsideSelection(constref Position: TTextPosition): Boolean;
    function TryStartDragOut(X, Y: LongInt): Boolean;
    function FinishDragOut: Boolean;
    function DropTargetAt(X, Y: LongInt): TElement;
    function DropIntoField(Field: TElement; X, Y: LongInt; const Dropped: string): Boolean;
    function DragInField(X, Y: LongInt): Boolean;
    { Scrolling (WebView.Engine.Scrolling.inc). }
    procedure UpdateScrollBars;
    procedure ScrollBarMoved(Bar: TScrollBar);
    procedure ScrollViewportTo(X, Y: Double);
    function ScrollInnerContainer(CssX, CssY, DeltaX, DeltaY: Double): Boolean;
    procedure ApplyPendingScroll;
    procedure ScrollRectangleIntoView(X, Y, Width, Height: Double);
    procedure ScrollToElement(Element: TElement);
    { The pointer (WebView.Engine.Pointer.inc). }
    procedure UpdateHover(CssX, CssY: Double);
    { The pointer pressed and released over what Hit found (its node and
      element retained by the caller). }
    procedure PressAt(constref Hit: THitTestResult; InFrame: Boolean; X, Y: LongInt; Button: LongWord);
    procedure FireBoundaryEvents(constref OldChain, NewChain: TElementChain; Entering: Boolean);
    function ActivateAccessKey(Code, Character: LongWord): Boolean;
    procedure ReleaseAt(constref Hit: THitTestResult; Button: LongWord);
    procedure CountClick(X, Y: LongInt; Button: LongWord);
    procedure FireMoveWhilePressed(CssX, CssY: Double);
    procedure ClearHover;
    procedure SetChain(var Chain: TElementChain; Element: TElement);
    procedure ApplyStates(Element: TElement);
    function StatesOf(Element: TElement): TCssElementStates;
    procedure SetStatus(const Value: string);
    function ResolveLink(Link: TElement): string;
    { A link activated from the keyboard: its click, then the link. }
    procedure ActivateLink(Link: TElement; Disposition: TLinkDisposition);
    { Fires the click (auxclick for the middle button) at ClickTarget, the
      element under the pointer, and follows the link unless a handler
      cancelled it. }
    procedure ActivateClickedLink(Link: TElement; Disposition: TLinkDisposition; ClickTarget: TElement;
      Button: LongWord);
    function DispositionFor(Button, Modifiers: LongWord; Link: TElement): TLinkDisposition;
    procedure SetFocusedElement(Element: TElement; ShowFocus: Boolean);
    { Script scrolled the viewport or a scroll container. }
    procedure ScriptScrolled;
    { The document's focus moved to Element (nil: the viewport). }
    procedure FocusMoved(Element: TElement);
    { A KeyboardEvent at the focused element (or the body); False when the
      page cancelled it. }
    function DispatchKeyboardEvent(const EventType: string; Code, Character, Modifiers: LongWord): Boolean;
    { An InputEvent after an edit of a text control. }
    procedure FireInputEvent(Element: TElement; const InputType, Data: string);
    { Implicit submission (Enter in a field): the form's default button,
      else the form. }
    procedure SubmitImplicitly(Field: TElement);
    { Frames (WebView.Engine.Frames.inc). }
    function HitTestDeep(CssX, CssY: Double; out Path: TFramePath): THitTestResult;
    function LayoutForDocument(Document: TDocument): TDocumentLayout;
    function NavigableForNode(Node: TNode): TNavigable;
    function ViewportOriginOf(Document: TDocument; out X, Y: Single): Boolean;
    procedure FillMouseInit(Target: TNode; out Init: TMouseEventInit);
    function FireMouse(Target: TNode; const EventType: string; Button: SmallInt; Detail: LongInt): Boolean;
    { A trusted click (a MouseEvent) at Element; False when cancelled. }
    function FireClick(Element: TElement): Boolean;
    function ScrollThroughFrames(CssX, CssY, DeltaX, DeltaY: Double): Boolean;
    function ScrollBoxChain(DocumentLayout: TDocumentLayout; Box: TLayoutBox; DeltaX, DeltaY: Double): Boolean;
    { Form controls (WebView.Engine.Forms.inc). }
    procedure ClickElement(Element: TElement);
    procedure ActOnClick(Element: TElement);
    procedure ActivateControl(Control: TElement; Target: TNode = nil);
    procedure ChooseListBoxOption(Select: TElement; Target: TNode);
    procedure SubmitForm(Form, Submitter: TElement);
    procedure OpenSelectMenu(Select: TElement);
    procedure SelectOptionChosen(Item: TMenuItem);
    { Form control pickers (WebView.Engine.FormPickers.inc). }
    function FormPickerKindFor(Control: TElement): TFormPickerKind;
    function ControlViewBox(Control: TElement; out X, Y, Width, Height: LongInt): Boolean;
    procedure OpenFormPicker(Control: TElement);
    { F4 or Alt+Down in a field with a picker opens it. }
    function PickerKeyDown(Code, Modifiers: LongWord): Boolean;
    procedure FormPickerAnswered(constref Answer: TFormPickerAnswer);
    procedure ChooseControlFiles(Control: TElement; const Files: TSelectedFiles);
    function TypeIntoField(Code, Character, Modifiers: LongWord): Boolean;
    procedure FieldSelectionMoved(Element: TElement);
    function ReadClipboard: string;
    procedure WriteClipboard(const Value: string);
    procedure ControlEdited(Element: TElement);
    { Range inputs (WebView.Engine.Ranges.inc). }
    function RangeFractionAt(Control: TElement; X: LongInt; out Fraction: Double): Boolean;
    procedure ChangeRangeValue(Control: TElement; const Value: string);
    procedure MoveRangeTo(Control: TElement; X: LongInt);
    procedure StartRangeDrag(Control: TElement; X: LongInt);
    procedure EndRangeDrag;
    function RangeKeyDown(Control: TElement; Code: LongWord): Boolean;
    { Selection (WebView.Engine.Selection.inc). }
    { The page laid out (when due) and the text index brought up to its
      display list. }
    procedure EnsureTextIndex;
    function TextViewport: TTextViewport;
    function TextPositionAt(X, Y: LongInt): TTextPosition;
    procedure SetSelection(constref Anchor, Focus: TTextPosition);
    { A drag that selects: the focus to the pointer (control pixels). }
    procedure ExtendSelectionTo(X, Y: LongInt);
    { Dragging past an edge of the viewport scrolls it, again every frame
      while the button is held there. }
    function AutoscrollSelection: Boolean;
    procedure DocumentSelectionChanged;
    { Context menus. }
    procedure ShowOwnContextMenu(constref Info: TWebContextInfo);
    procedure OwnMenuChosen(Item: TMenuItem);
    function GetCanGoBack: Boolean;
    function GetCanGoForward: Boolean;
    procedure SetZoom(Value: Double);
    function GetNavigable: TNavigable;
    { What the navigable tells (through the observer). }
    procedure NavigableLocationChanged(const Url: string);
    procedure NavigableTitleChanged(const Title: string);
    procedure NavigableLoadingStateChanged(State: TLoadingState);
    procedure NavigableFaviconChanged(Image: TImage);
    procedure NavigableHistoryChanged;
    procedure NavigableScrollToFragment(Element: TElement);
    procedure NavigableRestoreScrollPosition(X, Y: Double);
    function NavigableConfirmUnload: Boolean;
    function NavigableNavigationAllowed(constref Url: TUrlRecord; constref Options: TNavigateOptions;
      AtResponse: Boolean): Boolean;
    procedure NavigableDownloadRequested(constref Download: TDownloadInfo);
    procedure NavigableFailed(const Url, Reason: string);
    procedure NavigableAborted;
    { The element picker (WebView.Engine.Picker.inc). }
    function PickerPointer(X, Y: LongInt; Pressed: Boolean): Boolean;
    function ElementResourceUrl(Element: TElement): string;
    procedure SetPicking(Value: Boolean);
  protected
    procedure Paint(var Canvas: TCanvas); override;
    procedure Layout; override;
    procedure PlaceChildren(const Area: TRectangle); override;
    procedure PointerDown(X, Y: LongInt; Button: LongWord); override;
    procedure PointerMove(X, Y: LongInt; Buttons: LongWord); override;
    procedure PointerMoveLocked(DeltaX, DeltaY: LongInt; Buttons: LongWord); override;
    procedure PointerLockChanged(Locked: Boolean); override;
    procedure PointerUp(X, Y: LongInt; Button: LongWord); override;
    procedure PointerLeave; override;
    procedure Wheel(Steps: LongInt); override;
    function KeyDown(Code, Character, Modifiers: LongWord): Boolean; override;
    procedure KeyUp(Code, Modifiers: LongWord); override;
    procedure FocusChanged; override;
    procedure ContextMenu(X, Y: LongInt; FromKeyboard: Boolean); override;
  public
    constructor Create(AParent: TControl); override;
    destructor Destroy; override;
    procedure ReceiveMessage(var Message: TPostedMessage); override;
    { Navigates to a URL (False when Text is not one). }
    function Navigate(const Address: string): Boolean;
    { Navigates with options (a form's POST, replacing the entry). }
    procedure NavigateWith(constref Url: TUrlRecord; constref Options: TNavigateOptions);
    { Shows Html as a document at BaseUrl (its base for relative URLs). }
    procedure LoadHtml(const Html, BaseUrl: string);
    procedure GoBack;
    procedure GoForward;
    procedure Reload(BypassCache: Boolean = False);
    procedure Stop;
    { Scrolls the viewport by CSS pixels. }
    procedure ScrollBy(DeltaX, DeltaY: Double);
    procedure ScrollTo(X, Y: Double);
    procedure ZoomIn;
    procedure ZoomOut;
    procedure ResetZoom;
    { Finds Text after the selection (or before it), selects it and
      scrolls to it; False when the page has no such text. }
    function FindText(const Needle: string; Forward: Boolean = True; MatchCase: Boolean = False): Boolean;
    { The same, and whether the search wrapped around the end (or the
      start), and how many matches the page has (-1 unknown). }
    function FindTextDetailed(const Needle: string; Forward, MatchCase: Boolean; out Wrapped: Boolean;
      out MatchCount: Integer): Boolean;
    { Paints every match of Needle highlighted ('' clears); kept until
      cleared or the document goes. }
    procedure SetFindHighlight(const Needle: string; MatchCase: Boolean);
    { The session history (oldest first) and the current entry's index
      in it (WebView.Engine.History.inc). }
    function HistoryEntries: TWebHistoryList;
    function HistoryIndex: Integer;
    { Goes Offset entries back (negative) or forward. }
    procedure GoToHistoryOffset(Offset: Integer);
    { The history becomes Entries and Entries[Index] is loaded (session
      restore; the other entries load when gone to). }
    procedure RestoreHistory(const Entries: TWebHistoryList; Index: Integer);
    { Page Info of the document shown. }
    function PageInfo: TWebPageInfo;
    { The document printed to a PDF (WebView.Engine.Printing.inc), with
      beforeprint and afterprint; nil without a document. PageCount: the
      document's pages (the PDF holds those in the settings' range). }
    function PrintToPdf(constref Settings: TPrintSettings; out PageCount: Integer): TBytes;
    procedure ClearSelection;
    procedure SelectAll;
    function SelectedText: string;
    function HasSelection: Boolean;
    procedure CopySelection;
    { The page's whole text as shown. }
    function PageText: string;
    { The choice of the picker OnFormPicker showed (one of an older
      request is ignored). }
    procedure AnswerFormPicker(constref Answer: TFormPickerAnswer);
    { Files dropped at (X, Y) of the view's pixels: a file input there
      takes them (True). }
    function DropFiles(X, Y: LongInt; const Files: TSelectedFiles): Boolean;
    { A drag from elsewhere (another program, the browser's bars) over
      (X, Y) of the view's pixels: dragenter, dragleave and dragover;
      True when a drop there would do something. }
    function DragOverAt(X, Y: LongInt; constref Payload: TDragPayload): Boolean;
    { The drag left the view: dragleave. }
    procedure DragLeftView;
    { The drag dropped at (X, Y): drop, then, unless the page cancelled
      it, files to a file input, text into a field, an address followed;
      True when something took it. }
    function DropAt(X, Y: LongInt; constref Payload: TDragPayload): Boolean;
    { Text an input method is composing in the focused field (there is
      no system input method; WebView.Composition): shown underlined
      until committed or cancelled. }
    procedure SetCompositionText(const Composed: string);
    procedure CommitCompositionText(const Composed: string);
    procedure CancelCompositionText;
    function IsComposing: Boolean;
    { Where the viewport is and how big the document is, in device
      pixels, and the viewport's size without the scroll bars: what a
      host needs to scroll the last picture itself while the page is
      busy. False before there is a layout. }
    function GetScrollState(out ScrollX, ScrollY, DocumentWidth, DocumentHeight: Double;
      out ViewportWidth, ViewportHeight: LongInt; out HasFixedBoxes: Boolean): Boolean;
    { The page's background as painted on the canvas (the root's or the
      body's; white before there is a layout). }
    function CanvasColor: TColor;
    { Paints what of the backing (display port included) is out of
      date, without waiting for the view to be painted: a host sending
      the port along calls it before taking the view's damage. }
    procedure PaintDisplayPort;
    { The pixels of the viewport and the display port around it, and the
      fixed boxes' layer (WebView.ViewportBacking). }
    property Backing: TViewportBacking read FBacking;
    property DisplayPortMargin: LongInt read FDisplayPortMargin write FDisplayPortMargin;
    property Page: TWebPage read FPage;
    property Navigable: TNavigable read GetNavigable;
    property Document: TDocument read FDocument;
    property DocumentLayout: TDocumentLayout read FLayout;
    property Url: string read FUrl;
    property Title: string read FTitle;
    property LoadingState: TLoadingState read FState;
    { The page's icon, nil when it has none (the view owns it). }
    property Favicon: TImage read FFavicon;
    property StatusText: string read FStatusText;
    property CanGoBack: Boolean read GetCanGoBack;
    property CanGoForward: Boolean read GetCanGoForward;
    property Zoom: Double read FZoom write SetZoom;
    { Set before the first navigation (the page is made then). }
    property ScriptExecutorFactory: TScriptExecutorFactory read FScriptExecutorFactory write FScriptExecutorFactory;
    { JavaScript (on unless set): a change applies from the next document. }
    property ScriptingEnabled: Boolean read FScriptingEnabled write SetScriptingEnabled;
    { window.alert, confirm and prompt (unanswered: confirm is False and
      prompt gives nothing). }
    property OnScriptAlert: TWebEngineViewTextEvent read FOnScriptAlert write FOnScriptAlert;
    { window.print(): the host shows its print dialog (later, not inside
      the script). }
    property OnPrintRequested: TWebEngineViewEvent read FOnPrintRequested write FOnPrintRequested;
    { The page started a drag (a link, an image, a selection, a draggable
      element): without a handler the view starts it itself (BeginDrag). }
    property OnStartDrag: TWebEngineViewDragEvent read FOnStartDrag write FOnStartDrag;
    property OnScriptConfirm: TWebEngineViewScriptConfirmEvent read FOnScriptConfirm write FOnScriptConfirm;
    property OnScriptPrompt: TWebEngineViewScriptPromptEvent read FOnScriptPrompt write FOnScriptPrompt;
    { The page's console (console.log, uncaught errors). }
    property OnConsoleMessage: TWebEngineViewConsoleEvent read FOnConsoleMessage write FOnConsoleMessage;
    property OnTitleChanged: TWebEngineViewTextEvent read FOnTitleChanged write FOnTitleChanged;
    property OnLocationChanged: TWebEngineViewTextEvent read FOnLocationChanged write FOnLocationChanged;
    property OnLoadingStateChanged: TWebEngineViewLoadingEvent read FOnLoadingStateChanged write FOnLoadingStateChanged;
    property OnFaviconChanged: TWebEngineViewEvent read FOnFaviconChanged write FOnFaviconChanged;
    { The URL of the link under the pointer ('' when it leaves). }
    property OnStatusText: TWebEngineViewTextEvent read FOnStatusText write FOnStatusText;
    property OnHistoryChanged: TWebEngineViewEvent read FOnHistoryChanged write FOnHistoryChanged;
    property OnZoomChanged: TWebEngineViewEvent read FOnZoomChanged write FOnZoomChanged;
    { A link was clicked: Handled stops the view from following it. }
    property OnLinkClicked: TWebEngineViewLinkEvent read FOnLinkClicked write FOnLinkClicked;
    property OnDownloadRequested: TWebEngineViewDownloadEvent read FOnDownloadRequested write FOnDownloadRequested;
    property OnNavigationFailed: TWebEngineViewFailureEvent read FOnNavigationFailed write FOnNavigationFailed;
    { The page's navigation ended without a new document (a download,
      204 or 205): the page shown stays. }
    property OnNavigationAborted: TWebEngineViewEvent read FOnNavigationAborted write FOnNavigationAborted;
    { A context menu is wanted: Handled stops the view's own menu. }
    property OnContextMenuRequested: TWebEngineViewContextEvent read FOnContextMenuRequested write FOnContextMenuRequested;
    { The page asked to stay (beforeunload): True leaves it. }
    property OnConfirmUnload: TWebEngineViewConfirmEvent read FOnConfirmUnload write FOnConfirmUnload;
    { For a host that is not the window the view is in (a content
      process): pop-up menus (a select's options), the clipboard, the
      selection changing, top-level navigations (AtResponse: after
      redirects) it may take elsewhere (False). }
    property OnPopupMenu: TWebEngineViewMenuEvent read FOnPopupMenu write FOnPopupMenu;
    { Unset: the view shows the pickers itself (WebView.PickerWindows). }
    property OnFormPicker: TWebEngineViewPickerEvent read FOnFormPicker write FOnFormPicker;
    property OnReadClipboard: TWebEngineViewClipboardReadEvent read FOnReadClipboard write FOnReadClipboard;
    property OnWriteClipboard: TWebEngineViewTextEvent read FOnWriteClipboard write FOnWriteClipboard;
    { The page's media session changed (TScriptEnvironment.MediaSessionChanged's
      lines): the host's media controls show it. }
    property OnMediaSession: TWebEngineViewTextEvent read FOnMediaSession write FOnMediaSession;
    property OnSelectionChanged: TWebEngineViewEvent read FOnSelectionChanged write FOnSelectionChanged;
    property OnNavigationRequest: TWebEngineViewNavigationEvent read FOnNavigationRequest write FOnNavigationRequest;
    { The network and local storage of the page (set before the first
      navigation; nil: the program's shared ones, WebView.Network). }
    property NetworkContext: TNetworkContext read FNetworkContext write FNetworkContext;
    property LocalStorage: TWebStorageRegistry read FLocalStorage write FLocalStorage;
    { IndexedDB, the Cache API and navigator.storage (nil: the program's
      shared service, WebView.Network). }
    property IndexedDb: TIndexedDbBackend read FIndexedDb write FIndexedDb;
    { Script prompts are open (the page waits for their answers). }
    property ModalDepth: Integer read FModalDepth;
    { Images load (on unless turned off; from the next document). }
    property ImagesEnabled: Boolean read FImagesEnabled write SetImagesEnabled;
    { Zoom scales the text (font sizes) only, not images and boxes. }
    property TextOnlyZoom: Boolean read FTextOnlyZoom write SetTextOnlyZoom;
    { False: author style sheets and style attributes are ignored (the
      user agent's sheet only); applies at once. }
    property AuthorStylesEnabled: Boolean read FAuthorStylesEnabled write SetAuthorStylesEnabled;
    { Less motion: prefers-reduced-motion matches "reduce" and animated
      images show their first frame. }
    property ReducedMotion: Boolean read FReducedMotion write SetReducedMotion;
    { An encoding label documents are decoded with ('': detect); setting
      another reloads the document. }
    property EncodingOverride: string read FEncodingOverride write SetEncodingOverride;
    { window.open without the window's transient activation (a click or
      key press in the page in the last five seconds, not used by another
      pop-up yet) is refused while True, and its URL told to
      OnPopupBlocked. }
    property PopupsBlocked: Boolean read FPopupsBlocked write FPopupsBlocked;
    property OnPopupBlocked: TWebEngineViewTextEvent read FOnPopupBlocked write FOnPopupBlocked;
    { The content blocker's element picker: while True the pointer picks
      elements (OnElementPicked) instead of reaching the page. }
    property Picking: Boolean read FPicking write SetPicking;
    property OnElementPicked: TWebEngineViewPickedEvent read FOnElementPicked write FOnElementPicked;
    { One of the content blocker's sheets over the page ('' none). }
    procedure SetOverlayCss(Slot: TOverlaySlot; const Css: string);
    { Hides what Selector matches until the page is left (a filter just
      saved, the zapper). }
    procedure HideSelector(const Selector: string);
    { Shows again what the last HideSelector hid (the zapper's undo). }
    procedure UnhideLastSelector;
    { Hides what Selector matches for a preview ('' shows it again). }
    procedure PreviewSelector(const Selector: string);
    { Element.requestFullscreen and exitFullscreen (nil: no fullscreen). }
    property OnFullscreenRequest: TWebEngineViewFullscreenEvent read FOnFullscreenRequest write FOnFullscreenRequest;
    { The host left fullscreen by itself (F11, Escape in its window): the
      page hears fullscreenchange. }
    procedure FullscreenEnded;
    { The host's media controls ask the page's media session for an
      action (play, pause, previoustrack, nexttrack, stop...). }
    procedure MediaSessionAction(const Action: string);
    { For a host that locks the pointer elsewhere (the content process's
      browser): the lock's motion, and its end or refusal. }
    procedure MoveLockedPointer(DeltaX, DeltaY: LongInt; Buttons: LongWord);
    procedure PointerLockEnded;
  end;

var
  { A program's own script engine for every view (nil: libweb's
    TPageScriptExecutor while ScriptingEnabled). }
  DefaultScriptExecutorFactory: TScriptExecutorFactory = nil;

implementation

uses
  Math,
  Css.Parser,
  ContentBlocking.PickerFilters,
  WebView.ContentBlocking,
  WebView.BlockedElements,
  Web.Layout.Damage,
  Web.Paint.ScrollDamage,
  Web.Paint.AnimatedImages,
  WebView.LazyImages,
  Web.Dom.Exceptions,
  Web.Layout.ScrollSnap,
  Web.Layout.ViewportOverflow,
  Css.Keywords,
  Css.PropertyIds,
  Abi.SystemCalls,
  Url.Parser,
  Windowing.Theme,
  Windowing.Connection,
  Windowing.Windows,
  Windowing.Protocol,
  Controls.Window,
  Controls.DragData,
  Controls.Keys,
  Controls.Clipboard,
  Controls.Painting,
  Web.Atoms,
  Web.Navigation.Events,
  Web.Navigation.DownloadLinks,
  Web.Navigation.Windows,
  Web.Layout.Resources,
  Web.Paint.DisplayList,
  Web.Text.FontInstances,
  Web.Dom.Focus,
  Web.Dom.InputValues,
  WebView.PickerWindows,
  WebView.Network,
  WebView.Zoom,
  WebView.Forms,
  WebView.KeyNames,
  WebView.TextEditing,
  WebView.ClipboardEvents,
  Web.Dom.AccessKeys,
  WebView.PageInfo,
  WebView.PrintJob,
  Web.Navigation.SessionHistory,
  Web.Loading.Contexts,
  Web.Script.Layout;

type
  { The view's ear on its document. }
  TViewDocumentObserver = class(TDocumentObserver)
  public
    View: TWebEngineView;
    procedure FocusChanged(Old, New: TElement); override;
    procedure SelectionChanged(Document: TDocument); override;
  end;

procedure TViewDocumentObserver.FocusChanged(Old, New: TElement);
begin
  View.FocusMoved(New);
end;

procedure TViewDocumentObserver.SelectionChanged(Document: TDocument);
begin
  View.DocumentSelectionChanged;
end;

{$I WebView.Engine.Frames.inc}
{$I WebView.Engine.Observer.inc}
{$I WebView.Engine.Core.inc}
{$I WebView.Engine.Painting.inc}
{$I WebView.Engine.Scrolling.inc}
{$I WebView.Engine.Pointer.inc}
{$I WebView.Engine.Ranges.inc}
{$I WebView.Engine.Keyboard.inc}
{$I WebView.Engine.Forms.inc}
{$I WebView.Engine.Selection.inc}
{$I WebView.Engine.Find.inc}
{$I WebView.Engine.History.inc}
{$I WebView.Engine.Options.inc}
{$I WebView.Engine.ScreenModes.inc}
{$I WebView.Engine.Picker.inc}
{$I WebView.Engine.FormPickers.inc}
{$I WebView.Engine.InnerBars.inc}
{$I WebView.Engine.FieldPointer.inc}
{$I WebView.Engine.FrameSelection.inc}
{$I WebView.Engine.LazyImages.inc}
{$I WebView.Engine.ImageAnimations.inc}
{$I WebView.Engine.Printing.inc}
{$I WebView.Engine.DragDrop.inc}
{$I WebView.Engine.Composition.inc}

end.
