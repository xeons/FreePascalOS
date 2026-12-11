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

{ Form control pickers (WebView.FormPickers): a click on a date, month,
  week, time or datetime-local field (or F4, Alt+Down in it), on a
  colour input or a file input asks for its picker - the host's
  (OnFormPicker: the browser shows it for a content process) or the
  view's own (WebView.PickerWindows). The control is held until the
  answer, which sets the value (or the files) and fires input and
  change; an answer for an older request, or for a control that left
  the document, is dropped. Files dropped on a file input are taken the
  same way. }

function TWebEngineView.FormPickerKindFor(Control: TElement): TFormPickerKind;
begin
  Result := FormPickerNone;
  if (Control = nil) or not Control.IsHtmlElement(Atomize('input')) then
    Exit;
  Result := FormPickerKindOf(InputType(Control));
end;

{ The control's border box in the view's pixels (a frame's control at
  its frame's place). }
function TWebEngineView.ControlViewBox(Control: TElement; out X, Y, Width, Height: LongInt): Boolean;
var
  TargetLayout: TDocumentLayout;
  OriginX, OriginY, BoxX, BoxY, BoxWidth, BoxHeight, ScrollX, ScrollY: Single;
  Scale: Double;
begin
  X := 0;
  Y := 0;
  Width := 0;
  Height := 0;
  Result := False;
  if (FLayout = nil) or not DocumentViewportOrigin(FLayout, Control.NodeDocument, OriginX, OriginY, TargetLayout) or
    not TargetLayout.NodeBounds(Control, BoxX, BoxY, BoxWidth, BoxHeight) then
    Exit;
  TargetLayout.GetScrollOffset(nil, ScrollX, ScrollY);
  Scale := DeviceScale;
  X := Round((BoxX - ScrollX + OriginX) * Scale);
  Y := Round((BoxY - ScrollY + OriginY) * Scale);
  Width := Round(BoxWidth * Scale);
  Height := Round(BoxHeight * Scale);
  Result := True;
end;

procedure TWebEngineView.OpenFormPicker(Control: TElement);
var
  Request: TFormPickerRequest;
  Window: TControlWindow;
begin
  Request := Default(TFormPickerRequest);
  Request.Kind := FormPickerKindFor(Control);
  if (Request.Kind = FormPickerNone) or IsDisabledControl(Control) or not Control.IsConnected then
    Exit;
  if (Request.Kind <> FormPickerFile) and Control.HasAttribute('readonly') then
    Exit;
  ControlViewBox(Control, Request.X, Request.Y, Request.Width, Request.Height);
  Inc(FPickerId);
  Request.PickerId := FPickerId;
  Request.Value := InputValue(Control);
  Request.Minimum := Control.GetAttribute('min');
  Request.Maximum := Control.GetAttribute('max');
  Request.Step := Control.GetAttribute('step');
  Request.Multiple := Control.HasAttribute('multiple');
  Request.Accept := Control.GetAttribute('accept');
  HoldElement(FPickerElement, Control);
  if Assigned(FOnFormPicker) and FOnFormPicker(Self, Request) then
    Exit;
  if (Host <> nil) and (Host.OwnerWindow is TControlWindow) then
    Window := TControlWindow(Host.OwnerWindow)
  else
    Window := nil;
  ShowFormPicker(Window, PixelBounds.Left, PixelBounds.Top, Request, @FormPickerAnswered);
end;

function TWebEngineView.PickerKeyDown(Code, Modifiers: LongWord): Boolean;
begin
  Result := False;
  if (FFocusedElement = nil) or not IsFieldPicker(FormPickerKindFor(FFocusedElement)) then
    Exit;
  if (Code = KeyF4) or ((Code = KeyArrowDown) and ((Modifiers and ModifierAlt) <> 0)) then
  begin
    OpenFormPicker(FFocusedElement);
    Result := True;
  end;
end;

procedure TWebEngineView.FormPickerAnswered(constref Answer: TFormPickerAnswer);
begin
  AnswerFormPicker(Answer);
end;

procedure TWebEngineView.AnswerFormPicker(constref Answer: TFormPickerAnswer);
var
  Control: TElement;
begin
  if (Answer.PickerId <> FPickerId) or (FPickerElement = nil) then
    Exit;
  Control := nil;
  HoldElement(Control, FPickerElement);
  HoldElement(FPickerElement, nil);
  try
    if not Answer.Chosen or not Control.IsConnected then
      Exit;
    if FormPickerKindFor(Control) = FormPickerFile then
      ChooseControlFiles(Control, Answer.Files)
    else if Answer.Value <> InputValue(Control) then
    begin
      SetInputValue(Control, Answer.Value);
      { change fires here, not again when the focus leaves the field. }
      if Control = FFocusedElement then
        FFocusValue := TextControlValue(Control);
      ControlEdited(Control);
      FireEvent(Control, 'change', True);
    end;
  finally
    HoldElement(Control, nil);
  end;
end;

procedure TWebEngineView.ChooseControlFiles(Control: TElement; const Files: TSelectedFiles);
var
  Chosen: TSelectedFiles;
begin
  Chosen := Files;
  { One file unless the input takes several. }
  if (Length(Chosen) > 1) and not Control.HasAttribute('multiple') then
    SetLength(Chosen, 1);
  SetInputFiles(Control, Chosen);
  ControlEdited(Control);
  FireEvent(Control, 'change', True);
end;

function TWebEngineView.DropFiles(X, Y: LongInt; const Files: TSelectedFiles): Boolean;
var
  Hit: THitTestResult;
  Path: TFramePath;
  Control: TElement;
  Scale: Double;
begin
  Result := False;
  if (FPainter = nil) or (Length(Files) = 0) then
    Exit;
  if FLayout.NeedsUpdate then
    UpdateLayout;
  Scale := DeviceScale;
  Hit := HitTestDeep(X / Scale, Y / Scale, Path);
  Control := FormControlOf(Hit.Node);
  if (Control = nil) or (FormPickerKindFor(Control) <> FormPickerFile) or IsDisabledControl(Control) then
    Exit;
  Control.Retain;
  try
    NoteUserGesture;
    ChooseControlFiles(Control, Files);
  finally
    Control.Release;
  end;
  Result := True;
end;
