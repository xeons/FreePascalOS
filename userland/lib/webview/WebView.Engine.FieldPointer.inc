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

{ The pointer in a text field or text area: a press puts the caret
  where it is (a double press selects the word, a triple one all of the
  text), dragging selects from there. The lines are laid out as the
  painter draws them (PaintCaret): a field's one line, a text area's
  lines one under another, unwrapped. }

{ The offset (UTF-16 code units) in Control's value nearest the view
  point (pixels); -1 when the control has no box. }
function TWebEngineView.FieldOffsetAt(Control: TElement; X, Y: LongInt): Integer;
var
  Box: TLayoutBox;
  TargetLayout: TDocumentLayout;
  OriginX, OriginY, BoxX, BoxY, ScrollX, ScrollY, CssX, CssY, LineHeight: Single;
  Kind: TFormControlKind;
  Value, Line, Shown: string;
  Font: TTextFont;
  LineIndex, LineStart, Index, Next, Best: Integer;
  Width, Previous: Single;
begin
  Result := -1;
  if (FLayout = nil) or (Control = nil) then
    Exit;
  Kind := FormControlKindOf(Control);
  if not (Kind in [FormControlText, FormControlPassword, FormControlTextArea]) then
    Exit;
  if not DocumentViewportOrigin(FLayout, Control.NodeDocument, OriginX, OriginY, TargetLayout) then
    Exit;
  Box := TargetLayout.BoxOf(Control);
  if Box = nil then
    Exit;
  Box.AbsolutePosition(BoxX, BoxY);
  TargetLayout.GetScrollOffset(nil, ScrollX, ScrollY);
  CssX := X / DeviceScale + ScrollX - OriginX - BoxX - Box.ContentLeft;
  CssY := Y / DeviceScale + ScrollY - OriginY - BoxY - Box.ContentTop;
  Value := ControlValue(Control);
  Font := TextFontOf(Box.Style);
  LineHeight := Max(1, Font.Ascent + Font.Descent);
  { The line under the pointer (a text area's) and where it starts. }
  LineStart := 1;
  Line := Value;
  if Kind = FormControlTextArea then
  begin
    LineIndex := Max(0, Trunc(CssY / LineHeight));
    while LineIndex > 0 do
    begin
      Next := Pos(#10, Copy(Value, LineStart, MaxInt));
      if Next = 0 then
        Break;
      LineStart := LineStart + Next;
      Dec(LineIndex);
    end;
    Line := Copy(Value, LineStart, MaxInt);
    if Pos(#10, Line) > 0 then
      Line := Copy(Line, 1, Pos(#10, Line) - 1);
  end;
  { The character boundary nearest CssX along that line. }
  Best := 0;
  Previous := 0;
  Index := 1;
  while Index <= Length(Line) do
  begin
    Next := Index + 1;
    while (Next <= Length(Line)) and ((Ord(Line[Next]) and $C0) = $80) do
      Inc(Next);
    if Kind = FormControlPassword then
      Shown := StringOfChar('*', Utf16CountOf(Copy(Line, 1, Next - 1)))
    else
      Shown := Copy(Line, 1, Next - 1);
    Width := Font.MeasureText(Shown, 1, Length(Shown));
    if CssX < (Previous + Width) / 2 then
      Break;
    Best := Next - 1;
    Previous := Width;
    Index := Next;
  end;
  Result := Utf16CountOf(Copy(Value, 1, LineStart - 1 + Best));
end;

{ A press in a focused text control. }
procedure TWebEngineView.PressInField(Control: TElement; X, Y: LongInt);
var
  Offset, Start, Finish, Last: Integer;
  Value: string;
begin
  FFieldSelecting := False;
  Offset := FieldOffsetAt(Control, X, Y);
  if Offset < 0 then
    Exit;
  Value := ControlValue(Control);
  if FClickCount >= 3 then
    SetTextSelection(Control, 0, Utf16CountOf(Value))
  else if FClickCount = 2 then
  begin
    { The word: the run of letters and digits around the offset. }
    Start := ByteIndexOfUtf16(Value, Offset);
    Finish := Start;
    while (Start > 1) and not (Value[Start - 1] in [#0..#47, #58..#64, #91..#96, #123..#127]) do
      Dec(Start);
    Last := Length(Value);
    while (Finish <= Last) and not (Value[Finish] in [#0..#47, #58..#64, #91..#96, #123..#127]) do
      Inc(Finish);
    SetTextSelection(Control, Utf16CountOf(Copy(Value, 1, Start - 1)), Utf16CountOf(Copy(Value, 1, Finish - 1)));
  end
  else
  begin
    FFieldSelecting := True;
    FFieldAnchor := Offset;
    SetTextSelection(Control, Offset, Offset);
  end;
  InvalidateViewport;
end;

{ Dragging from a press in a text control selects from where it began. }
function TWebEngineView.DragInField(X, Y: LongInt): Boolean;
var
  Offset: Integer;
begin
  Result := FFieldSelecting and (FPressedControl <> nil) and (FPressedControl = FFocusedElement);
  if not Result then
    Exit;
  Offset := FieldOffsetAt(FPressedControl, X, Y);
  if Offset < 0 then
    Exit;
  if Offset < FFieldAnchor then
    SetTextSelection(FPressedControl, Offset, FFieldAnchor, 'backward')
  else
    SetTextSelection(FPressedControl, FFieldAnchor, Offset, 'forward');
  InvalidateViewport;
end;
