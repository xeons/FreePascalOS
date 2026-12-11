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

{ WebView.Engine: drag and drop through the page (WebView.DragEvents).
  A drag coming in hears dragenter, dragover and dragleave at the
  element under the pointer, and drop where it is let go; unless the
  page cancels the drop, files go to a file input, text into a text
  field at the drop point (insertFromDrop) and an address dropped
  elsewhere is followed. A drag going out starts when the left button,
  pressed on a link, an image, the selected text or a draggable element,
  moves past the drag threshold: dragstart (the page may change the
  data or cancel), one drag, then the system's drag (OnStartDrag or
  BeginDrag) until the button is let go, which fires dragend. The
  window does not say what the drop did: dragend says copy. }

{ Whether a press at Position is inside the page's selection (a drag
  from there drags the selected text). }
function TWebEngineView.PressInsideSelection(constref Position: TTextPosition): Boolean;
var
  First, Last, Swap: TTextPosition;

  function Before(constref Left, Right: TTextPosition): Boolean;
  begin
    Result := (Left.Run < Right.Run) or ((Left.Run = Right.Run) and (Left.Offset < Right.Offset));
  end;

begin
  Result := False;
  if (Position.Run < 0) or not FSelection.HasSelection then
    Exit;
  First := FSelection.Anchor;
  Last := FSelection.Focus;
  if Before(Last, First) then
  begin
    Swap := First;
    First := Last;
    Last := Swap;
  end;
  Result := not Before(Position, First) and Before(Position, Last);
end;

{ The address of an element's URL attribute (an image's src), resolved
  against its document. }
function ResolvedAttributeUrl(Engine: TWebEngineView; Element: TElement; const Name: string): string;
var
  Target: TUrlRecord;
  Source: TNavigable;
begin
  Result := '';
  Source := Engine.NavigableForNode(Element);
  if (Source = nil) or (Source.Loader = nil) or not Element.HasAttribute(Name) then
    Exit;
  if Source.Loader.ResolveUrl(Trim(Element.GetAttribute(Name)), Target) then
    Result := SerializeUrl(Target);
end;

{ The text a system drag carries: a link's or an image's address, else
  the text. }
function SystemDragText(constref Payload: TDragPayload): string;
begin
  if Payload.Url <> '' then
    Result := Payload.Url
  else
    Result := Payload.Text;
end;

function TWebEngineView.TryStartDragOut(X, Y: LongInt): Boolean;
var
  Source, Element, Link: TElement;
  Node: TNode;
  Payload, Outgoing: TDragPayload;
  Scale: Double;
  Draggable: string;
  Started: Boolean;
begin
  Result := False;
  if (FPressButton <> ButtonLeft) or FDragSource.Active or (FPressedTarget = nil) or
     not FPressedTarget.IsConnected then
    Exit;
  Source := nil;
  Payload := Default(TDragPayload);
  if FPressInSelection then
  begin
    Source := FPressedTarget;
    Payload.Text := SelectedText;
  end
  else if FPressedControl = nil then
  begin
    { The nearest draggable element: draggable="true", else an image or
      a link (draggable="false" stops it). }
    Node := FPressedTarget;
    while (Node <> nil) and (Source = nil) do
    begin
      if Node.IsElement then
      begin
        Element := TElement(Node);
        Draggable := LowerCase(Trim(Element.GetAttribute('draggable')));
        if Draggable = 'false' then
          Exit;
        if Draggable = 'true' then
          Source := Element
        else if (Element.LocalName = 'img') and (ResolvedAttributeUrl(Self, Element, 'src') <> '') then
        begin
          Source := Element;
          Link := LinkElementOf(Element);
          { An image in a link drags the link's address. }
          if Link <> nil then
            Payload := LinkDragPayload(ResolveLink(Link), '')
          else
            Payload := LinkDragPayload(ResolvedAttributeUrl(Self, Element, 'src'), '');
        end
        else if (Element.LocalName = 'a') and Element.HasAttribute('href') then
        begin
          Source := Element;
          Payload := LinkDragPayload(ResolveLink(Element), '');
        end;
      end;
      Node := Node.ParentNode;
    end;
  end;
  if Source = nil then
    Exit;
  Scale := DeviceScale;
  Source.Retain;
  try
    FSelecting := False;
    if not FDragSource.Start(Source, Payload, X / Scale, Y / Scale, Outgoing) then
      Exit;
    Result := True;
    FDragSource.Moved(X / Scale, Y / Scale);
    if Assigned(FOnStartDrag) then
      Started := FOnStartDrag(Self, Outgoing)
    else
      Started := BeginDrag(TDragData.Create(DragFormatText, SystemDragText(Outgoing), Self));
    if not Started then
      FDragSource.Finish('none');
  finally
    Source.Release;
    PostWake;
  end;
end;

{ The button let go ends a drag the page started: dragend, and the press
  is over (no mouseup or click). }
function TWebEngineView.FinishDragOut: Boolean;
begin
  Result := FDragSource.Active;
  if not Result then
    Exit;
  FPressButton := 0;
  FPressInSelection := False;
  HoldElement(FPressedLink, nil);
  HoldElement(FPressedControl, nil);
  HoldElement(FPressedTarget, nil);
  SetChain(FActiveChain, nil);
  FDragSource.Finish('copy');
  InvalidateViewport;
  PostWake;
end;

{ The element a drag at (X, Y) is over: the one hit, else the body. }
function TWebEngineView.DropTargetAt(X, Y: LongInt): TElement;
var
  Hit: THitTestResult;
  Path: TFramePath;
  Scale: Double;
begin
  Result := nil;
  if (FPainter = nil) or (FDocument = nil) then
    Exit;
  if FLayout.NeedsUpdate then
    UpdateLayout;
  Scale := DeviceScale;
  Hit := HitTestDeep(X / Scale, Y / Scale, Path);
  Result := Hit.Element;
  if Result = nil then
    Result := FDocument.Body;
end;

function TWebEngineView.DragOverAt(X, Y: LongInt; constref Payload: TDragPayload): Boolean;
var
  Target, Control: TElement;
  Scale: Double;
begin
  Result := False;
  Target := DropTargetAt(X, Y);
  if Target = nil then
    Exit;
  Scale := DeviceScale;
  Target.Retain;
  try
    Result := FDropSession.Over(Target, Payload, X / Scale, Y / Scale);
    if Result then
      Exit;
    Control := FormControlOf(Target);
    if (Control <> nil) and IsDisabledControl(Control) then
      Control := nil;
    if Length(Payload.Files) > 0 then
      Result := (Control <> nil) and (FormPickerKindFor(Control) = FormPickerFile)
    else if (Control <> nil) and IsEditableTextField(Control) then
      Result := not Control.HasAttribute('readonly')
    else
      Result := (Payload.Url <> '') or LooksLikeUrl(Payload.Text);
  finally
    Target.Release;
    PostWake;
  end;
end;

procedure TWebEngineView.DragLeftView;
begin
  FDropSession.Leave;
  PostWake;
end;

function TWebEngineView.DropIntoField(Field: TElement; X, Y: LongInt; const Dropped: string): Boolean;
var
  Edit: TTextEdit;
  Offset: Integer;
begin
  Result := False;
  if Field.HasAttribute('readonly') then
    Exit;
  Field.Retain;
  try
    SetFocusedElement(Field, False);
    if not IsEditableTextField(Field) then
      Exit;
    Offset := FieldOffsetAt(Field, X, Y);
    Edit.Value := TextControlValue(Field);
    Edit.SetSelection(Offset, Offset, 'none');
    Edit.Insert(Dropped, Field.LocalName = 'textarea');
    SetTextControlValue(Field, Edit.Value);
    SetTextSelection(Field, Edit.SelectionStart, Edit.SelectionEnd, 'none');
    FireInputEvent(Field, 'insertFromDrop', Dropped);
    Result := True;
  finally
    Field.Release;
  end;
end;

function TWebEngineView.DropAt(X, Y: LongInt; constref Payload: TDragPayload): Boolean;
var
  Target, Control: TElement;
  Scale: Double;
  Address: string;
begin
  Result := False;
  Target := DropTargetAt(X, Y);
  if Target = nil then
    Exit;
  NoteUserGesture;
  Scale := DeviceScale;
  Target.Retain;
  try
    if FDropSession.Drop(Target, Payload, X / Scale, Y / Scale) then
      Exit(True);
    if Length(Payload.Files) > 0 then
      Exit(DropFiles(X, Y, Payload.Files));
    { The drop's listeners may have changed the page. }
    Control := FormControlOf(DropTargetAt(X, Y));
    if (Control <> nil) and (Payload.Text <> '') and IsEditableTextField(Control) then
      Exit(DropIntoField(Control, X, Y, Payload.Text));
    Address := Payload.Url;
    if (Address = '') and LooksLikeUrl(Payload.Text) then
      Address := Trim(Payload.Text);
    if Address <> '' then
      Result := Navigate(Address);
  finally
    Target.Release;
    PostWake;
  end;
end;
