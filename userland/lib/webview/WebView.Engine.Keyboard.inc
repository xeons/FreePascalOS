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

{ WebView.Engine: keys. }

const
  { Scan codes (set 1) the view looks at beyond Controls.Keys'. }
  KeyEquals = $0D;
  KeyMinus = $0C;
  KeyZero = $0B;
  KeyNumpadPlus = $4E;
  KeyNumpadMinus = $4A;
  { CSS pixels an arrow key scrolls. }
  ArrowStep = 40;

procedure TWebEngineView.KeyUp(Code, Modifiers: LongWord);
var
  Character: LongWord;
begin
  Character := 0;
  if Code <= High(FKeyCharacters) then
    Character := FKeyCharacters[Code];
  DispatchKeyboardEvent('keyup', Code, Character, Modifiers);
  inherited KeyUp(Code, Modifiers);
end;

{ The element whose assigned access key (Web.Dom.AccessKeys) the key is:
  focused and activated as a click would (a link followed, a control
  activated, a label's control). False when no element has the key. }
function TWebEngineView.ActivateAccessKey(Code, Character: LongWord): Boolean;
var
  KeyCode, Key: string;
  Element: TElement;
begin
  Result := False;
  KeyCode := DomKeyOf(Code, Character).Code;
  if (Length(KeyCode) = 4) and (Copy(KeyCode, 1, 3) = 'Key') then
    Key := LowerCase(KeyCode[4])
  else if (Length(KeyCode) = 6) and (Copy(KeyCode, 1, 5) = 'Digit') then
    Key := KeyCode[6]
  else
    Exit;
  Element := FindAccessKeyElement(FDocument, Key);
  if Element = nil then
    Exit;
  Result := True;
  Element.Retain;
  try
    if LinkElementOf(Element) = Element then
    begin
      SetFocusedElement(Element, True);
      ActivateLink(Element, DispositionFor(ButtonLeft, 0, Element));
    end
    else if FormControlKindOf(Element) <> FormControlNone then
    begin
      SetFocusedElement(Element, True);
      ActivateControl(Element);
    end
    else
    begin
      if IsFocusableElement(Element) then
        SetFocusedElement(Element, True);
      ClickElement(Element);
    end;
  finally
    Element.Release;
  end;
end;

function TWebEngineView.KeyDown(Code, Character, Modifiers: LongWord): Boolean;
var
  Control: Boolean;
  Kind: TFormControlKind;
  Next: TElement;
  ViewHeight: Double;
begin
  Result := True;
  { Escape is the user's way out of the pointer lock and fullscreen. }
  if (Code = KeyEscape) and LeaveScreenModeByKey then
    Exit;
  NoteUserGesture;
  Control := (Modifiers and ModifierControl) <> 0;
  if Code <= High(FKeyCharacters) then
    FKeyCharacters[Code] := Character;
  { The page sees the key first (keydown, then keypress for a character);
    cancelling either stops what the key would do. }
  if not DispatchKeyboardEvent('keydown', Code, Character, Modifiers) then
    Exit;
  if (Character >= 32) and (Character <> 127) and not Control and ((Modifiers and ModifierAlt) = 0) and
    not DispatchKeyboardEvent('keypress', Code, Character, Modifiers) then
    Exit;
  { Alt+Shift and an element's access key activates it, also from a
    text field. }
  if ((Modifiers and ModifierAlt) <> 0) and ((Modifiers and ModifierShift) <> 0) and not Control and
     ActivateAccessKey(Code, Character) then
    Exit;
  if PickerKeyDown(Code, Modifiers) then
    Exit;
  { A text field with the focus takes what it types. }
  if TypeIntoField(Code, Character, Modifiers) then
    Exit;
  if Control and ((Code = KeyEquals) or (Code = KeyNumpadPlus)) then
  begin
    ZoomIn;
    Exit;
  end;
  if Control and ((Code = KeyMinus) or (Code = KeyNumpadMinus)) then
  begin
    ZoomOut;
    Exit;
  end;
  if Control and (Code = KeyZero) then
  begin
    ResetZoom;
    Exit;
  end;
  if Control and (Code = KeyC) then
  begin
    CopySelection;
    Exit;
  end;
  if Control and (Code = KeyA) then
  begin
    SelectAll;
    Exit;
  end;
  if ((Modifiers and ModifierAlt) <> 0) and (Code = KeyArrowLeft) then
  begin
    GoBack;
    Exit;
  end;
  if ((Modifiers and ModifierAlt) <> 0) and (Code = KeyArrowRight) then
  begin
    GoForward;
    Exit;
  end;
  if (Code = KeyTab) and not Control then
  begin
    Next := NextFocusableElement(FDocument, FFocusedElement, (Modifiers and ModifierShift) = 0);
    if Next = nil then
    begin
      SetFocusedElement(nil, False);
      Exit(False);
    end;
    SetFocusedElement(Next, True);
    if FLayout <> nil then
      ScrollToElement(Next);
    Exit;
  end;
  if (FFocusedElement <> nil) and (IsEnterKey(Code) or (Code = KeySpace)) and not Control then
  begin
    Kind := FormControlKindOf(FFocusedElement);
    if (Kind <> FormControlNone) and ((Code = KeySpace) or (Kind in [FormControlSubmit, FormControlReset,
       FormControlButton, FormControlSelect, FormControlColor, FormControlFile])) then
    begin
      ActivateControl(FFocusedElement);
      Exit;
    end;
    if IsEnterKey(Code) and (LinkElementOf(FFocusedElement) = FFocusedElement) then
    begin
      ActivateLink(FFocusedElement, DispositionFor(ButtonLeft, Modifiers, FFocusedElement));
      Exit;
    end;
  end;
  if (FFocusedElement <> nil) and not Control and (FormControlKindOf(FFocusedElement) = FormControlRange) and
     RangeKeyDown(FFocusedElement, Code) then
    Exit;
  ViewHeight := ViewportCssHeight;
  case Code of
    KeyArrowDown:
      ScrollBy(0, ArrowStep);
    KeyArrowUp:
      ScrollBy(0, -ArrowStep);
    KeyArrowRight:
      ScrollBy(ArrowStep, 0);
    KeyArrowLeft:
      ScrollBy(-ArrowStep, 0);
    KeyPageDown:
      ScrollBy(0, ViewHeight - ArrowStep);
    KeyPageUp:
      ScrollBy(0, -(ViewHeight - ArrowStep));
    KeySpace:
      if (Modifiers and ModifierShift) <> 0 then
        ScrollBy(0, -(ViewHeight - ArrowStep))
      else
        ScrollBy(0, ViewHeight - ArrowStep);
    KeyHome:
      if (FLayout <> nil) and ViewportShowsBar(FLayout.Document, cpOverflowY) then
        ScrollViewportTo(0, 0);
    KeyEnd:
      if (FLayout <> nil) and ViewportShowsBar(FLayout.Document, cpOverflowY) then
        ScrollViewportTo(0, FLayout.DocumentHeight);
    KeyEscape:
      if HasSelection then
        ClearSelection
      else
        Result := False;
  else
    Result := inherited KeyDown(Code, Character, Modifiers);
  end;
end;
