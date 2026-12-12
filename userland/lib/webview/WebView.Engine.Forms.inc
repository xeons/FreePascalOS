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

{ WebView.Engine: form controls, labels and details. }

procedure TWebEngineView.ControlEdited(Element: TElement);
begin
  FireEvent(Element, 'input', True);
  InvalidateViewport;
  RequestFrame;
  PostWake;
end;

procedure TWebEngineView.FireInputEvent(Element: TElement; const InputType, Data: string);
begin
  DispatchInputEvent(Element, InputType, Data, (InputType = 'insertText') or (InputType = 'insertFromPaste'));
  InvalidateViewport;
  RequestFrame;
  PostWake;
end;

function TWebEngineView.DispatchKeyboardEvent(const EventType: string; Code, Character, Modifiers: LongWord): Boolean;
var
  Target: TObject;
begin
  Result := True;
  if FDocument = nil then
    Exit;
  if (FFocusedElement <> nil) and FFocusedElement.IsConnected then
    Target := FFocusedElement
  else if FDocument.Body <> nil then
    Target := FDocument.Body
  else if FDocument.DocumentElement <> nil then
    Target := FDocument.DocumentElement
  else
    Target := FDocument;
  Result := DispatchKeyEvent(Target, EventType, Code, Character, Modifiers);
  PostWake;
end;

{ HTML 4.10.21.2: Enter in a field presses the form's default button (its
  first submit button) or, without one, submits the form. }
procedure TWebEngineView.SubmitImplicitly(Field: TElement);
var
  Form, Button: TElement;
begin
  Form := FormOwnerOf(Field);
  if Form = nil then
    Exit;
  Button := DefaultButtonOf(Form);
  if Button = nil then
    SubmitForm(Form, nil)
  else if not IsDisabledControl(Button) then
    ActivateControl(Button);
end;

{ The editing a key does in the focused text control (after the page let
  its keydown through), as a WebView.FieldEditing action: characters,
  Backspace and Delete (Ctrl: a word), the arrows, Home and End (Shift
  extends the selection), Ctrl+A, Ctrl+C, Ctrl+X and Ctrl+V, Enter (a line
  break in a text area, the form's submission in a field). }
function TWebEngineView.TypeIntoField(Code, Character, Modifiers: LongWord): Boolean;
var
  Action: TFieldAction;
  Options: TFieldActionOptions;
  Typed: string;
begin
  Result := IsEditableTextField(FFocusedElement) and FieldActionOfKey(Code, Character, Modifiers, Action, Options,
    Typed) and FFieldEditor.Perform(FFocusedElement, Action, Typed, Options);
end;

procedure TWebEngineView.FieldSelectionMoved(Element: TElement);
begin
  InvalidateViewport;
  RequestFrame;
end;

function TWebEngineView.ReadClipboard: string;
begin
  if Assigned(FOnReadClipboard) then
    Result := FOnReadClipboard(Self)
  else
    Result := ClipboardText;
end;

{ navigator.clipboard (the engine asked for the user's activation). }
function TWebEngineView.ScriptReadClipboard(out Contents: string): Boolean;
begin
  Contents := ReadClipboard;
  Result := True;
end;

function TWebEngineView.ScriptWriteClipboard(const Contents: string): Boolean;
begin
  WriteClipboard(Contents);
  Result := True;
end;

{ navigator.mediaSession, for the host's media controls. }
procedure TWebEngineView.ScriptMediaSessionChanged(const State: string);
begin
  if Assigned(FOnMediaSession) then
    FOnMediaSession(Self, State);
end;

procedure TWebEngineView.MediaSessionAction(const Action: string);
begin
  if (FExecutor = nil) or (FDocument = nil) then
    Exit;
  TPageScriptExecutor(FExecutor).MediaSessionAction(FDocument, Action);
  PostWake;
end;

procedure TWebEngineView.WriteClipboard(const Value: string);
begin
  if Assigned(FOnWriteClipboard) then
    FOnWriteClipboard(Self, Value)
  else
    SetClipboardText(Value);
end;

{ A click in a list box (a select with multiple or a size above 1, its
  options shown as rows) selects the option under it, alone. }
procedure TWebEngineView.ChooseListBoxOption(Select: TElement; Target: TNode);
var
  Options: TSelectOptionArray;
  Index: Integer;
  Option: TElement;
begin
  while (Target <> nil) and (Target <> Select) and not (Target.IsElement and
    (TElement(Target).LocalName = 'option')) do
    Target := Target.ParentNode;
  if (Target = nil) or (Target = Select) then
    Exit;
  Option := TElement(Target);
  if Option.HasAttribute('disabled') then
    Exit;
  Options := SelectOptions(Select);
  for Index := 0 to High(Options) do
    if Options[Index].Element <> Option then
      SetOptionSelected(Options[Index].Element, False);
  ChooseSelectOption(Select, Option);
  ControlEdited(Select);
  FireEvent(Select, 'change', True);
end;

procedure TWebEngineView.ActivateControl(Control: TElement; Target: TNode);
var
  Kind: TFormControlKind;
begin
  if (Control = nil) or IsDisabledControl(Control) then
    Exit;
  Kind := FormControlKindOf(Control);
  if Kind in [FormControlText, FormControlPassword, FormControlTextArea] then
  begin
    SetFocusedElement(Control, FFocusVisible and (Control = FFocusedElement));
    InvalidateViewport;
    { A date or time field drops its picker and still takes typing. }
    if IsFieldPicker(FormPickerKindFor(Control)) then
      OpenFormPicker(Control);
    Exit;
  end;
  { The click's listeners may remove the control or move the focus away
    (which releases the focused element): it is held until its
    activation is done. }
  Control.Retain;
  try
    if not FireClick(Control) then
      Exit;
    case Kind of
      FormControlCheckbox:
        begin
          ToggleCheckbox(Control);
          ControlEdited(Control);
          FireEvent(Control, 'change', True);
        end;
      FormControlRadio:
        if not Control.HasAttribute('checked') then
        begin
          CheckRadioButton(Control);
          ControlEdited(Control);
          FireEvent(Control, 'change', True);
        end;
      FormControlSubmit:
        SubmitForm(FormOwnerOf(Control), Control);
      FormControlSelect:
        if not Control.IsConnected then
        else if Control.HasAttribute('multiple') or (StrToIntDef(Trim(Control.GetAttribute('size')), 1) > 1) then
          ChooseListBoxOption(Control, Target)
        else
          OpenSelectMenu(Control);
      FormControlColor, FormControlFile:
        if Control.IsConnected then
          OpenFormPicker(Control);
    end;
  finally
    Control.Release;
  end;
  PostWake;
end;

{ A click on something that is not a link or a control: a label acts on
  its control, a summary opens or closes its details. }
procedure TWebEngineView.ClickElement(Element: TElement);
begin
  Element.Retain;
  try
    if FireClick(Element) then
      ActOnClick(Element);
  finally
    Element.Release;
  end;
  PostWake;
end;

procedure TWebEngineView.ActOnClick(Element: TElement);
var
  Node, Inner: TNode;
  Target: TElement;
  Id: string;
begin
  Node := Element;
  while Node <> nil do
  begin
    if Node.IsElement then
    begin
      if TElement(Node).LocalName = 'label' then
      begin
        Target := nil;
        Id := TElement(Node).GetAttribute('for');
        if Id <> '' then
          Target := Node.NodeDocument.GetElementById(Id)
        else
        begin
          Inner := Node.NextInTree(Node);
          while Inner <> nil do
          begin
            if Inner.IsElement and (FormControlKindOf(TElement(Inner)) <> FormControlNone) then
            begin
              Target := TElement(Inner);
              Break;
            end;
            Inner := Inner.NextInTree(Node);
          end;
        end;
        if (Target <> nil) and (FormControlKindOf(Target) <> FormControlNone) then
        begin
          SetFocusedElement(Target, False);
          if not (FormControlKindOf(Target) in [FormControlText, FormControlPassword, FormControlTextArea]) then
            ActivateControl(Target);
        end;
        Exit;
      end;
      if (TElement(Node).LocalName = 'summary') and (TElement(Node).ParentElement <> nil) and
         (TElement(Node).ParentElement.LocalName = 'details') then
      begin
        { The open attribute's change queues the toggle event. }
        TElement(Node).ParentElement.ToggleAttribute('open');
        RequestFrame;
        PostWake;
        Exit;
      end;
    end;
    Node := Node.ParentNode;
  end;
end;

procedure TWebEngineView.SubmitForm(Form, Submitter: TElement);
var
  ScrollX, ScrollY: Single;
  Source, Destination: TNavigable;
begin
  { A form in a frame submits from (and by default into) its frame. }
  if (Form = nil) or (FPage = nil) then
    Exit;
  Source := NavigableForNode(Form);
  if Source = nil then
    Exit;
  Destination := Source.ChooseNavigable(Trim(Form.GetAttribute('target')));
  if ((Destination = nil) or (Destination = FPage.Navigable)) and (FLayout <> nil) then
  begin
    FLayout.GetScrollOffset(nil, ScrollX, ScrollY);
    FPage.Navigable.SaveScrollPosition(ScrollX, ScrollY);
  end;
  SubmitFormIn(Source, Form, Submitter);
  PostWake;
end;

procedure TWebEngineView.OpenSelectMenu(Select: TElement);
var
  Options: TSelectOptionArray;
  Index: Integer;
  Item: TMenuItem;
  Window: TControlWindow;
  X, Y, Width, Height: Single;
  ScrollX, ScrollY: Single;
  Scale: Double;
begin
  if (Host = nil) or (FLayout = nil) then
    Exit;
  if not FLayout.NodeBounds(Select, X, Y, Width, Height) then
    Exit;
  Options := SelectOptions(Select);
  if Length(Options) = 0 then
    Exit;
  FSelectMenu.Free;
  FSelectMenu := TMenuItem.Create('');
  for Index := 0 to High(Options) do
  begin
    Item := FSelectMenu.Add(StringReplace(Options[Index].Text, '&', '&&', [rfReplaceAll]));
    Item.Tag := Index;
    Item.Checked := Options[Index].Selected;
    Item.Enabled := not Options[Index].Disabled;
  end;
  HoldElement(FSelectElement, Select);
  FLayout.GetScrollOffset(nil, ScrollX, ScrollY);
  Scale := DeviceScale;
  PopupMenu(FSelectMenu, Round((X - ScrollX) * Scale), Round((Y + Height - ScrollY) * Scale), @SelectOptionChosen);
end;

procedure TWebEngineView.SelectOptionChosen(Item: TMenuItem);
var
  Options: TSelectOptionArray;
begin
  if (FSelectElement = nil) or not FSelectElement.IsConnected then
    Exit;
  Options := SelectOptions(FSelectElement);
  if (Item.Tag < 0) or (Item.Tag > High(Options)) then
    Exit;
  ChooseSelectOption(FSelectElement, Options[Item.Tag].Element);
  ControlEdited(FSelectElement);
  FireEvent(FSelectElement, 'change', True);
end;
