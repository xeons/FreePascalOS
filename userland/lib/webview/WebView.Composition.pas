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
  Text being composed in a text field (UI Events 3.8, composition
  events). The system has no input method framework: a program (or a
  future input method) gives the web view the text it is composing, and
  this puts it in the focused field in place of the selection, as text
  still to be confirmed - compositionstart the first time, then for each
  change compositionupdate and an InputEvent insertCompositionText with
  isComposing - and ends it when the text is committed (compositionend
  with the final text) or given up (the text taken out again). The view
  paints the composed range underlined (Range).
}
unit WebView.Composition;

{$mode objfpc}
{$H+}

interface

uses
  Web.Dom;

type
  TFieldComposition = class
  private
    FElement: TElement;
    FStart, FLength: Integer;
    function Replace(const Text: string; Composing: Boolean; const InputType: string): Boolean;
    procedure Release;
  public
    destructor Destroy; override;
    { Element's composed text becomes Text (a composition starts there
      when none is going on; one going on elsewhere is committed
      first). False when Element is not an editable text field. }
    function Update(Element: TElement; const Text: string): Boolean;
    { The composed text becomes Text and is confirmed. }
    procedure Commit(const Text: string);
    { The composed text is taken out again. }
    procedure Cancel;
    function Active: Boolean;
    { The composed text in Element (UTF-16 offsets of its value). }
    function Range(Element: TElement; out Start, Finish: Integer): Boolean;
    property Element: TElement read FElement;
  end;

implementation

uses
  SysUtils,
  Web.Dom.Events,
  Web.Dom.UiEvents,
  Web.Dom.FormControls,
  WebView.FieldEditing,
  WebView.TextEditing;

procedure FireComposition(Target: TElement; const EventType, Data: string);
var
  Event: TCompositionEvent;
begin
  if (Target = nil) or not Target.IsConnected then
    Exit;
  Event := TCompositionEvent.Create(EventType, True, EventType = 'compositionstart');
  try
    Event.IsTrusted := True;
    Event.Composed := True;
    Event.HasView := True;
    Event.Data := Data;
    Target.DispatchEvent(Event);
  finally
    Event.Release;
  end;
end;

procedure FireCompositionInput(Target: TElement; const InputType, Data: string; Composing: Boolean);
var
  Event: TInputEvent;
begin
  if (Target = nil) or not Target.IsConnected then
    Exit;
  Event := TInputEvent.Create('input', True, False);
  try
    Event.IsTrusted := True;
    Event.Composed := True;
    Event.HasView := True;
    Event.InputType := InputType;
    Event.Data := Data;
    Event.HasData := True;
    Event.IsComposing := Composing;
    Target.DispatchEvent(Event);
  finally
    Event.Release;
  end;
end;

function Editable(Element: TElement): Boolean;
begin
  Result := IsEditableTextField(Element) and not Element.HasAttribute('readonly');
end;

destructor TFieldComposition.Destroy;
begin
  Release;
  inherited Destroy;
end;

procedure TFieldComposition.Release;
begin
  if FElement <> nil then
    FElement.Release;
  FElement := nil;
  FStart := 0;
  FLength := 0;
end;

function TFieldComposition.Active: Boolean;
begin
  Result := FElement <> nil;
end;

function TFieldComposition.Range(Element: TElement; out Start, Finish: Integer): Boolean;
begin
  Result := (FElement <> nil) and (Element = FElement) and (FLength > 0);
  Start := FStart;
  Finish := FStart + FLength;
end;

{ The composed range becomes Text, the caret after it; then
  compositionupdate (while composing) and the InputEvent. }
function TFieldComposition.Replace(const Text: string; Composing: Boolean; const InputType: string): Boolean;
var
  Edit: TTextEdit;
  Target: TElement;
  Total: Integer;
begin
  Target := FElement;
  Result := Editable(Target);
  if not Result then
    Exit;
  Target.Retain;
  try
    if Composing then
      FireComposition(Target, 'compositionupdate', Text);
    if not Editable(Target) or (Target <> FElement) then
      Exit(False);
    Edit.Value := TextControlValue(Target);
    Total := Utf16CountOf(Edit.Value);
    if FStart > Total then
      FStart := Total;
    if FStart + FLength > Total then
      FLength := Total - FStart;
    Edit.SetSelection(FStart, FStart + FLength, 'none');
    Edit.Insert(Text, Target.LocalName = 'textarea');
    FLength := Edit.SelectionEnd - FStart;
    SetTextControlValue(Target, Edit.Value);
    SetTextSelection(Target, Edit.SelectionStart, Edit.SelectionEnd, 'none');
    FireCompositionInput(Target, InputType, Text, Composing);
  finally
    Target.Release;
  end;
end;

function TFieldComposition.Update(Element: TElement; const Text: string): Boolean;
var
  Start, Finish: Integer;
  Direction: string;
begin
  if (FElement <> nil) and (FElement <> Element) then
    Commit('');
  Result := Editable(Element);
  if not Result then
    Exit;
  if FElement = nil then
  begin
    Element.Retain;
    FElement := Element;
    GetTextSelection(Element, Start, Finish, Direction);
    FStart := Start;
    FLength := Finish - Start;
    FireComposition(Element, 'compositionstart', '');
    if (FElement <> Element) or not Editable(Element) then
    begin
      Release;
      Exit(False);
    end;
  end;
  Result := Replace(Text, True, 'insertCompositionText');
  if not Result then
    Release;
end;

procedure TFieldComposition.Commit(const Text: string);
var
  Target: TElement;
  Final: string;
  Edit: TTextEdit;
begin
  Target := FElement;
  if Target = nil then
    Exit;
  Target.Retain;
  try
    Final := Text;
    if Final = '' then
    begin
      { Committed as it stands. }
      Edit.Value := TextControlValue(Target);
      Final := Copy(Edit.Value, ByteIndexOfUtf16(Edit.Value, FStart),
        ByteIndexOfUtf16(Edit.Value, FStart + FLength) - ByteIndexOfUtf16(Edit.Value, FStart));
    end
    else
      Replace(Final, True, 'insertCompositionText');
    Release;
    FireComposition(Target, 'compositionend', Final);
  finally
    Target.Release;
  end;
end;

procedure TFieldComposition.Cancel;
var
  Target: TElement;
begin
  Target := FElement;
  if Target = nil then
    Exit;
  Target.Retain;
  try
    Replace('', True, 'deleteCompositionText');
    Release;
    FireComposition(Target, 'compositionend', '');
  finally
    Target.Release;
  end;
end;

end.
