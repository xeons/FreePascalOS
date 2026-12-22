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

{ WebView.Engine: the page, its document, the event loop, navigation. }

const
  { Milliseconds of tasks run per turn of the program's message loop. }
  TaskBudgetMilliseconds = 12;
  FrameIntervalMilliseconds = 16;

constructor TWebEngineView.Create(AParent: TControl);
begin
  inherited Create(AParent);
  FBacking := TViewportBacking.Create;
  FSchedule := TFrameSchedule.Create;
  CanFocus := True;
  FScriptingEnabled := True;
  FImagesEnabled := True;
  FAuthorStylesEnabled := True;
  FZoom := 1;
  FState := LoadingIdle;
  FSink := TLayoutResourceSink.Create;
  FScriptLayout := TDocumentScriptLayout.Create;
  TDocumentScriptLayout(FScriptLayout).OnScrolled := @ScriptScrolled;
  FSelection := TPageSelection.Create;
  FDropSession := TDropSession.Create;
  FDragSource := TDragSourceSession.Create;
  FComposition := TFieldComposition.Create;
  FFrameSelection := TPageSelection.Create;
  FFieldEditor := TTextFieldEditor.Create;
  FFieldEditor.OnEdited := @FireInputEvent;
  FFieldEditor.OnSelectionMoved := @FieldSelectionMoved;
  FFieldEditor.OnSubmit := @SubmitImplicitly;
  FFieldEditor.OnReadClipboard := @ReadClipboard;
  FFieldEditor.OnWriteClipboard := @WriteClipboard;
  FVerticalBar := TScrollBar.Create(Self);
  FVerticalBar.Kind := ScrollVertical;
  FVerticalBar.Visible := False;
  FVerticalBar.Step := 40;
  FHorizontalBar := TScrollBar.Create(Self);
  FHorizontalBar.Kind := ScrollHorizontal;
  FHorizontalBar.Visible := False;
  FHorizontalBar.Step := 40;
  FLoopTimer := TTimer.Create(Self);
  FLoopTimer.OnTimer := @LoopTimerFired;
  FFrameTimer := TTimer.Create(Self);
  FFrameTimer.Interval := FrameIntervalMilliseconds;
  FFrameTimer.OnTimer := @FrameTimerFired;
  FImageFrameTimer := TTimer.Create(Self);
  FImageFrameTimer.OnTimer := @ImageFrameTimerFired;
  FImageFrameTimer.Enabled := False;
end;

destructor TWebEngineView.Destroy;
begin
  ForgetFormPickerAnswer(Self);
  FreeAndNil(FDropSession);
  FreeAndNil(FDragSource);
  FreeAndNil(FComposition);
  FLoopTimer.Free;
  FFrameTimer.Free;
  FImageFrameTimer.Free;
  if FPage <> nil then
  begin
    FPage.OnWake := nil;
    FPage.OnRenderingRequested := nil;
    FPage.Navigable.ObserverObject := nil;
  end;
  if FExecutor is TPageScriptExecutor then
    TPageScriptExecutor(FExecutor).Shutdown;
  ReleaseDocument;
  FPage.Free;
  FExecutor.Free;
  FObserver.Free;
  FSink.Free;
  FScriptLayout.Free;
  FSelection.Free;
  FFrameSelection.Free;
  FFieldEditor.Free;
  FFavicon.Free;
  FSelectMenu.Free;
  FOwnMenu.Free;
  FBacking.Free;
  FSchedule.Free;
  inherited Destroy;
end;

procedure TWebEngineView.ScriptScrolled;
begin
  UpdateScrollBars;
  InvalidateViewport;
  RequestFrame;
end;

procedure TWebEngineView.EnsurePage;
var
  Factory: TScriptExecutorFactory;
begin
  if FPage <> nil then
    Exit;
  if FNetworkContext <> nil then
    FPage := TWebPage.Create(FNetworkContext, FSink, nil)
  else
    FPage := TWebPage.Create(SharedNetworkContext, FSink, nil);
  FSink.AttachNavigable(FPage.Navigable);
  Factory := FScriptExecutorFactory;
  if not Assigned(Factory) then
    Factory := DefaultScriptExecutorFactory;
  if Assigned(Factory) then
    FExecutor := Factory(Self, FPage)
  else
  begin
    FExecutor := TPageScriptExecutor.Create(FPage.Navigable);
    TPageScriptExecutor(FExecutor).Environment.UserAgentText := WebViewUserAgent;
    if FLocalStorage <> nil then
      TPageScriptExecutor(FExecutor).Environment.LocalStorage := FLocalStorage
    else
      TPageScriptExecutor(FExecutor).Environment.LocalStorage := SharedLocalStorage;
    if FIndexedDb <> nil then
      TPageScriptExecutor(FExecutor).Environment.IndexedDb := FIndexedDb
    else
      TPageScriptExecutor(FExecutor).Environment.IndexedDb := SharedIndexedDb;
    TPageScriptExecutor(FExecutor).Environment.Layout := TDocumentScriptLayout(FScriptLayout);
    TPageScriptExecutor(FExecutor).OnAlert := @ScriptAlert;
    TPageScriptExecutor(FExecutor).OnPrint := @ScriptPrint;
    TPageScriptExecutor(FExecutor).OnConfirm := @ScriptConfirm;
    TPageScriptExecutor(FExecutor).OnPrompt := @ScriptPrompt;
    TPageScriptExecutor(FExecutor).OnConsoleMessage := @ScriptConsole;
    TPageScriptExecutor(FExecutor).OnOpenWindow := @ScriptOpenWindow;
    TPageScriptExecutor(FExecutor).OnReadClipboard := @ScriptReadClipboard;
    TPageScriptExecutor(FExecutor).OnWriteClipboard := @ScriptWriteClipboard;
    TPageScriptExecutor(FExecutor).OnMediaSessionChanged := @ScriptMediaSessionChanged;
    TPageScriptExecutor(FExecutor).OnScreenMode := @ScriptScreenMode;
  end;
  ApplyLoadingSettings;
  if FScriptingEnabled then
    FPage.Navigable.Executor := FExecutor;
  FObserver := TViewObserver.Create;
  TViewObserver(FObserver).View := Self;
  FPage.Navigable.ObserverObject := FObserver;
  FPage.OnWake := @PageWake;
  FPage.OnRenderingRequested := @RenderingRequested;
  AdoptDocument(FPage.Navigable.ActiveDocument);
end;

function TWebEngineView.GetNavigable: TNavigable;
begin
  EnsurePage;
  Result := FPage.Navigable;
end;

{ Element pointers die with their document: drop every one held. }
procedure TWebEngineView.ForgetElements;
var
  Index: Integer;
begin
  for Index := 0 to High(FHoverChain) do
    FHoverChain[Index].Release;
  FHoverChain := nil;
  for Index := 0 to High(FActiveChain) do
    FActiveChain[Index].Release;
  FActiveChain := nil;
  if FFocusedElement <> nil then
    FFocusedElement.Release;
  FFocusedElement := nil;
  if FPressedLink <> nil then
    FPressedLink.Release;
  FPressedLink := nil;
  if FPressedControl <> nil then
    FPressedControl.Release;
  FPressedControl := nil;
  if FRangeControl <> nil then
    FRangeControl.Release;
  FRangeControl := nil;
  if FPressedTarget <> nil then
    FPressedTarget.Release;
  FPressedTarget := nil;
  if FSelectElement <> nil then
    FSelectElement.Release;
  FSelectElement := nil;
  if FPickerElement <> nil then
    FPickerElement.Release;
  FPickerElement := nil;
  if FBarDragNode <> nil then
    FBarDragNode.Release;
  FBarDragNode := nil;
  if FPendingFragment <> nil then
    FPendingFragment.Release;
  FPendingFragment := nil;
  FHasPendingFragment := False;
end;

procedure TWebEngineView.ReleaseDocument;
begin
  ForgetElements;
  FSelection.Attach(nil, nil, nil);
  FFrameSelection.Attach(nil, nil, nil);
  FFrameSelectionLayout := nil;
  FFrameSelectionPainter := nil;
  if FSelectionDocument <> nil then
    FSelectionDocument.Release;
  FSelectionDocument := nil;
  FSelecting := False;
  TDocumentScriptLayout(FScriptLayout).Layout := nil;
  TDocumentScriptLayout(FScriptLayout).Painter := nil;
  FreeAndNil(FPainter);
  FreeAndNil(FLayout);
  if (FDocument <> nil) and (FDocumentObserver <> nil) then
    FDocument.RemoveObserver(FDocumentObserver);
  FreeAndNil(FDocumentObserver);
  if FDocument <> nil then
  begin
    FSink.DocumentGoing(FDocument);
    FreeDocumentResources(FDocument);
  end;
  FDocument := nil;
  FBacking.Invalidate;
  FFixedChecked := False;
  { The find highlight goes with its document. }
  FHighlightNeedle := '';
  FHighlights := nil;
  FHighlightsValid := False;
end;

procedure TWebEngineView.AdoptDocument(Document: TDocument);
begin
  if Document = FDocument then
    Exit;
  ReleaseDocument;
  FHasPendingRestore := False;
  SetStatus('');
  FDocument := Document;
  if Document = nil then
    Exit;
  FSink.PrepareDocument(Document);
  FDocumentObserver := TViewDocumentObserver.Create;
  TViewDocumentObserver(FDocumentObserver).View := Self;
  Document.AddObserver(FDocumentObserver);
  FLayout := TDocumentLayout.Create(Document);
  FPainter := TDocumentPainter.Create(FLayout);
  FSchedule.Start(GetTickCount64);
  FSelection.Attach(Document, FLayout, FPainter);
  TDocumentScriptLayout(FScriptLayout).Layout := FLayout;
  TDocumentScriptLayout(FScriptLayout).Painter := FPainter;
  ApplyDocumentOptions;
  ApplyViewport;
  RequestFrame;
  InvalidateViewport;
end;

{ ---- the event loop ---- }

{ Any thread: the page has work. }
procedure TWebEngineView.PageWake(Sender: TObject);
begin
  PostWake;
end;

procedure TWebEngineView.PostWake;
begin
  if InterlockedExchange(FWakePending, 1) = 0 then
    if not PostMessage(Self, MessageWebViewWake) then
      FWakePending := 0;
end;

procedure TWebEngineView.ReceiveMessage(var Message: TPostedMessage);
begin
  if Message.Code = MessageWebViewWake then
  begin
    FWakePending := 0;
    PumpEventLoop;
    Exit;
  end;
  if (Message.Code = MessageNotify) and ((TControl(Message.Parameter1) = FVerticalBar) or
     (TControl(Message.Parameter1) = FHorizontalBar)) then
  begin
    if Message.Parameter2 = NotifyChanged then
      ScrollBarMoved(TScrollBar(Message.Parameter1));
    Exit;
  end;
  inherited ReceiveMessage(Message);
end;

procedure TWebEngineView.PumpEventLoop;
var
  Delay: Double;
begin
  if FPage = nil then
    Exit;
  if FModalDepth > 0 then
  begin
    { A script waits for a prompt's answer: come back when it is given. }
    FLoopTimer.Interval := 50;
    FLoopTimer.Enabled := True;
    Exit;
  end;
  FPage.ProcessPendingWork(TaskBudgetMilliseconds);
  if FPage.Loop.HasReadyTask then
    PostWake;
  Delay := FPage.MillisecondsUntilNextTimer;
  if Delay >= 0 then
  begin
    FLoopTimer.Interval := Max(1, Ceil(Delay));
    FLoopTimer.Enabled := True;
  end
  else
    FLoopTimer.Enabled := False;
  RequestFrame;
end;

procedure TWebEngineView.LoopTimerFired(Sender: TTimer);
begin
  FLoopTimer.Enabled := False;
  PumpEventLoop;
end;

procedure TWebEngineView.RenderingRequested(Sender: TObject);
begin
  RequestFrame;
end;

{ A frame soon: something changed (input, a task, a layout). A frame
  put off by RequestAnimationFrame is brought forward. }
procedure TWebEngineView.RequestFrame;
begin
  if FFrameTimer.Enabled and (FFrameTimer.Interval = FrameIntervalMilliseconds) then
    Exit;
  FFrameTimer.Interval := FrameIntervalMilliseconds;
  FFrameTimer.Enabled := True;
end;

{ The next frame of running CSS animations: no sooner than twice what the
  last frame and paint cost, so the animations take at most half the GUI
  thread on a slow machine or a heavy page. }
procedure TWebEngineView.RequestAnimationFrame;
begin
  if FFrameTimer.Enabled then
    Exit;
  FFrameTimer.Interval := Max(FrameIntervalMilliseconds, 2 * (FFrameCost + FPaintCost));
  FFrameTimer.Enabled := True;
end;

procedure TWebEngineView.FrameTimerFired(Sender: TTimer);
begin
  FFrameTimer.Enabled := False;
  RenderFrame;
end;

procedure TWebEngineView.RenderFrame;
var
  Started: QWord;
begin
  if (FPage = nil) or (FModalDepth > 0) then
    Exit;
  Started := GetTickCount64;
  try
    RenderFrameSteps;
  finally
    FFrameCost := GetTickCount64 - Started;
  end;
  { Running CSS animations get their next frame, paced by what this one
    cost. }
  if (FLayout <> nil) and FLayout.AnimationsRunning and HasRoom then
    RequestAnimationFrame;
end;

procedure TWebEngineView.RenderFrameSteps;
begin
  FPage.RenderingOpportunity;
  if FLayout = nil then
    Exit;
  { A hidden view (a tab in the background) lays out when it is shown
    and has its size: Layout asks for a frame then. }
  if not HasRoom then
    Exit;
  { Style sheets that block rendering still loading, or only the
    parser's insertions due and its batch not yet: not this frame (the
    last picture stays; the previous page's, before the first). }
  if FLayout.NeedsUpdate and not FSchedule.MayLayOut(FLayout, GetTickCount64) then
  begin
    FFrameTimer.Interval := Round(FSchedule.WaitMilliseconds(FLayout, GetTickCount64));
    FFrameTimer.Enabled := True;
    if FPage.Loop.HasReadyTask then
      PostWake;
    Exit;
  end;
  { CSS animations and transitions move on with each frame. }
  if FLayout.AnimationsRunning then
    FLayout.AdvanceAnimations;
  AdvanceImageAnimations;
  if FLayout.NeedsUpdate then
    FSchedule.LaidOut(GetTickCount64);
  UpdateLayout;
  FLayout.QueueRenderingEvents(FPage.Loop);
  ApplyPendingScroll;
  { A selection dragged past the viewport's edge scrolls on by itself. }
  if AutoscrollSelection then
    RequestFrame;
  EnsureBacking;
  TakeLayoutDamage;
  LoadLazyImagesNearViewport;
  { Tasks the frame queued (animation frame callbacks, events). }
  if FPage.Loop.HasReadyTask then
    PostWake;
end;

{ ---- geometry ---- }

{ Zooming the text only leaves CSS pixels at the display's scale (the
  layout multiplies the font sizes instead). }
function TWebEngineView.DeviceScale: Double;
begin
  if FTextOnlyZoom then
    Result := DeviceScaleFor(Scaled(1000) / 1000, 1)
  else
    Result := DeviceScaleFor(Scaled(1000) / 1000, FZoom);
end;

function TWebEngineView.ViewportPixelWidth: LongInt;
begin
  Result := RectangleWidth(PixelBounds);
  if FVerticalBar.Visible then
    Dec(Result, RectangleWidth(FVerticalBar.PixelBounds));
  if Result < 1 then
    Result := 1;
end;

function TWebEngineView.ViewportPixelHeight: LongInt;
begin
  Result := RectangleHeight(PixelBounds);
  if FHorizontalBar.Visible then
    Dec(Result, RectangleHeight(FHorizontalBar.PixelBounds));
  if Result < 1 then
    Result := 1;
end;

function TWebEngineView.ViewportCssWidth: Double;
begin
  Result := ViewportPixelWidth / DeviceScale;
end;

function TWebEngineView.ViewportCssHeight: Double;
begin
  Result := ViewportPixelHeight / DeviceScale;
end;

function TWebEngineView.HasRoom: Boolean;
var
  Control: TControl;
begin
  Control := Self;
  while Control <> nil do
  begin
    if not Control.Visible then
      Exit(False);
    Control := Control.Parent;
  end;
  Result := (RectangleWidth(PixelBounds) > 1) and (RectangleHeight(PixelBounds) > 1);
end;

procedure TWebEngineView.ApplyViewport;
begin
  if not HasRoom then
    Exit;
  FSink.SetViewport(ViewportCssWidth, ViewportCssHeight, DeviceScale);
  if FLayout <> nil then
    FLayout.SetViewport(ViewportCssWidth, ViewportCssHeight, DeviceScale);
end;

const
  { Layouts quicker than this always run at once. }
  QuickLayoutMilliseconds = 25;

{ Whether a layout may run now: a slow one (a long page loading on a slow
  machine) waits until the GUI had twice its time to itself since the
  last, so input and painting go on between them. }
function TWebEngineView.LayoutDue: Boolean;
begin
  Result := (FLayoutCost < QuickLayoutMilliseconds) or (GetTickCount64 - FLayoutDoneAt >= 2 * FLayoutCost);
end;

{ Lays the page out, and again if the scroll bars came or went. Unless
  Force, a layout that is not due (LayoutDue) is left for a later frame:
  what is shown and hit tested meanwhile is the last layout. }
procedure TWebEngineView.UpdateLayout(Force: Boolean);
var
  Started: QWord;
begin
  if (FLayout = nil) or not HasRoom then
    Exit;
  if not Force and FLayout.NeedsUpdate and not LayoutDue then
  begin
    RequestFrame;
    Exit;
  end;
  Started := GetTickCount64;
  try
    UpdateLayoutRounds;
  finally
    FLayoutDoneAt := GetTickCount64;
    FLayoutCost := FLayoutDoneAt - Started;
  end;
end;

procedure TWebEngineView.UpdateLayoutRounds;
var
  Round_: Integer;
  HadVertical, HadHorizontal: Boolean;
begin
  for Round_ := 1 to 3 do
  begin
    ApplyViewport;
    if FLayout.NeedsUpdate then
      FLayout.Update;
    HadVertical := FVerticalBar.Visible;
    HadHorizontal := FHorizontalBar.Visible;
    UpdateScrollBars;
    if (HadVertical = FVerticalBar.Visible) and (HadHorizontal = FHorizontalBar.Visible) then
      Break;
    { The bars take room: place them now, the viewport is narrower. }
    Layout;
  end;
end;

procedure TWebEngineView.Layout;
begin
  inherited Layout;
  ApplyViewport;
  RequestFrame;
  InvalidateViewport;
end;

{ The scroll bars along the right and bottom edges (the theme's width). }
procedure TWebEngineView.PlaceChildren(const Area: TRectangle);
var
  BarWidth, BottomRoom, RightRoom: LongInt;
begin
  BarWidth := Scaled(Theme.ScrollBarWidth);
  BottomRoom := 0;
  RightRoom := 0;
  if FHorizontalBar.Visible then
    BottomRoom := BarWidth;
  if FVerticalBar.Visible then
    RightRoom := BarWidth;
  if FVerticalBar.Visible then
    PlaceChild(FVerticalBar, MakeRectangle(Area.Right - BarWidth, Area.Top, BarWidth,
      RectangleHeight(Area) - BottomRoom));
  if FHorizontalBar.Visible then
    PlaceChild(FHorizontalBar, MakeRectangle(Area.Left, Area.Bottom - BarWidth, RectangleWidth(Area) - RightRoom,
      BarWidth));
end;

{ ---- navigation ---- }

function TWebEngineView.Navigate(const Address: string): Boolean;
var
  ScrollX, ScrollY: Single;
begin
  EnsurePage;
  if FLayout <> nil then
  begin
    FLayout.GetScrollOffset(nil, ScrollX, ScrollY);
    FPage.Navigable.SaveScrollPosition(ScrollX, ScrollY);
  end;
  Result := FPage.NavigateTo(Address);
  PostWake;
end;

procedure TWebEngineView.NavigateWith(constref Url: TUrlRecord; constref Options: TNavigateOptions);
var
  ScrollX, ScrollY: Single;
begin
  EnsurePage;
  if FLayout <> nil then
  begin
    FLayout.GetScrollOffset(nil, ScrollX, ScrollY);
    FPage.Navigable.SaveScrollPosition(ScrollX, ScrollY);
  end;
  FPage.Navigable.Navigate(Url, Options);
  PostWake;
end;

procedure TWebEngineView.LoadHtml(const Html, BaseUrl: string);
var
  Base: TUrlRecord;
begin
  EnsurePage;
  if not ParseUrl(BaseUrl, Base) then
    ParseUrl('about:blank', Base);
  FPage.Navigable.LoadHtml(Html, Base);
  PostWake;
end;

procedure TWebEngineView.GoBack;
begin
  EnsurePage;
  FPage.Navigable.Back;
  PostWake;
end;

procedure TWebEngineView.GoForward;
begin
  EnsurePage;
  FPage.Navigable.Forward;
  PostWake;
end;

procedure TWebEngineView.Reload(BypassCache: Boolean);
begin
  EnsurePage;
  FPage.Navigable.Reload(BypassCache);
  PostWake;
end;

procedure TWebEngineView.Stop;
begin
  if FPage = nil then
    Exit;
  FPage.Navigable.Stop;
  PostWake;
end;

function TWebEngineView.GetCanGoBack: Boolean;
begin
  Result := (FPage <> nil) and FPage.Navigable.History.CanGoBack;
end;

function TWebEngineView.GetCanGoForward: Boolean;
begin
  Result := (FPage <> nil) and FPage.Navigable.History.CanGoForward;
end;

{ ---- zoom ---- }

procedure TWebEngineView.SetZoom(Value: Double);
var
  ScrollX, ScrollY: Single;
  Ratio: Double;
begin
  Value := ClampZoom(Value);
  if Abs(Value - FZoom) < 0.0001 then
    Exit;
  { Keep the same part of the page at the top. }
  ScrollX := 0;
  ScrollY := 0;
  Ratio := 0;
  if FLayout <> nil then
  begin
    FLayout.GetScrollOffset(nil, ScrollX, ScrollY);
    if FLayout.DocumentHeight > 0 then
      Ratio := ScrollY / FLayout.DocumentHeight;
  end;
  FZoom := Value;
  ApplyViewport;
  ApplyDocumentOptions;
  if FLayout <> nil then
  begin
    UpdateLayout(True);
    ScrollViewportTo(ScrollX, Ratio * FLayout.DocumentHeight);
  end;
  InvalidateViewport;
  if Assigned(FOnZoomChanged) then
    FOnZoomChanged(Self);
end;

procedure TWebEngineView.ZoomIn;
begin
  SetZoom(ZoomedIn(FZoom));
end;

procedure TWebEngineView.ZoomOut;
begin
  SetZoom(ZoomedOut(FZoom));
end;

procedure TWebEngineView.ResetZoom;
begin
  SetZoom(1);
end;

{ ---- what the navigable tells ---- }

procedure TWebEngineView.NavigableLocationChanged(const Url: string);
begin
  FUrl := Url;
  if Assigned(FOnLocationChanged) then
    FOnLocationChanged(Self, Url);
end;

procedure TWebEngineView.NavigableTitleChanged(const Title: string);
begin
  FTitle := Title;
  if Assigned(FOnTitleChanged) then
    FOnTitleChanged(Self, Title);
end;

procedure TWebEngineView.NavigableLoadingStateChanged(State: TLoadingState);
begin
  FState := State;
  if Assigned(FOnLoadingStateChanged) then
    FOnLoadingStateChanged(Self, State);
  RequestFrame;
end;

procedure TWebEngineView.NavigableFaviconChanged(Image: TImage);
begin
  FFavicon.Free;
  FFavicon := Image;
  if Assigned(FOnFaviconChanged) then
    FOnFaviconChanged(Self);
end;

procedure TWebEngineView.NavigableHistoryChanged;
begin
  if Assigned(FOnHistoryChanged) then
    FOnHistoryChanged(Self);
end;

procedure TWebEngineView.NavigableScrollToFragment(Element: TElement);
begin
  if FPendingFragment <> nil then
    FPendingFragment.Release;
  FPendingFragment := Element;
  if Element <> nil then
    Element.Retain;
  FHasPendingFragment := True;
  RequestFrame;
end;

procedure TWebEngineView.NavigableRestoreScrollPosition(X, Y: Double);
begin
  FHasPendingRestore := True;
  FPendingRestoreX := X;
  FPendingRestoreY := Y;
  RequestFrame;
end;

function TWebEngineView.NavigableConfirmUnload: Boolean;
begin
  if Assigned(FOnConfirmUnload) then
    Result := FOnConfirmUnload(Self)
  else
    Result := True;
end;

function TWebEngineView.NavigableNavigationAllowed(constref Url: TUrlRecord; constref Options: TNavigateOptions;
  AtResponse: Boolean): Boolean;
begin
  if Assigned(FOnNavigationRequest) then
    Result := FOnNavigationRequest(Self, Url, Options, AtResponse)
  else
    Result := True;
end;

procedure TWebEngineView.NavigableDownloadRequested(constref Download: TDownloadInfo);
begin
  if Assigned(FOnDownloadRequested) then
    FOnDownloadRequested(Self, Download);
end;

procedure TWebEngineView.NavigableFailed(const Url, Reason: string);
begin
  if Assigned(FOnNavigationFailed) then
    FOnNavigationFailed(Self, Url, Reason);
end;

procedure TWebEngineView.NavigableAborted;
begin
  if Assigned(FOnNavigationAborted) then
    FOnNavigationAborted(Self);
end;

{ ---- scripting ---- }

procedure TWebEngineView.SetScriptingEnabled(Value: Boolean);
begin
  FScriptingEnabled := Value;
  if FPage = nil then
    Exit;
  if Value then
    FPage.Navigable.Executor := FExecutor
  else
    FPage.Navigable.Executor := nil;
end;

procedure TWebEngineView.ScriptAlert(const Message: string);
begin
  if not Assigned(FOnScriptAlert) then
    Exit;
  Inc(FModalDepth);
  try
    FOnScriptAlert(Self, Message);
  finally
    Dec(FModalDepth);
  end;
end;

function TWebEngineView.ScriptConfirm(const Message: string): Boolean;
begin
  Result := False;
  if not Assigned(FOnScriptConfirm) then
    Exit;
  Inc(FModalDepth);
  try
    Result := FOnScriptConfirm(Self, Message);
  finally
    Dec(FModalDepth);
  end;
end;

function TWebEngineView.ScriptPrompt(const Message, Default: string; out Answer: string): Boolean;
begin
  Result := False;
  Answer := '';
  if not Assigned(FOnScriptPrompt) then
    Exit;
  Inc(FModalDepth);
  try
    Result := FOnScriptPrompt(Self, Message, Default, Answer);
  finally
    Dec(FModalDepth);
  end;
end;

procedure TWebEngineView.ScriptConsole(const Level, Line: string);
begin
  if Assigned(FOnConsoleMessage) then
    FOnConsoleMessage(Self, Level, Line);
end;
