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
  Edit boxes: one line of text to type.

  The caret and the selection are character positions (the text is
  UTF-8). Typing replaces the selection; Backspace and Delete remove a
  character or the selection; the arrows, Home and End move the caret
  (with Shift they extend the selection). The edit commands
  (Controls.EditCommands) cut, copy and paste through the clipboard and
  select everything, from their keys or the context menu a right click
  shows; pasted text stops at its first line break, as the box has one
  line. A click puts the caret at the nearest character boundary,
  dragging selects. The text scrolls sideways to keep the caret in view.
  Enter is left for the window (its default button). Every change of
  the text is announced (OnChange, NotifyChanged). A box that hides its
  text (HidesText: a password) shows a dot for each character (or
  MaskCharacter) and never lets it be copied or cut.

  For a toolkit's edit: the text aligned left, centred or right while
  it fits (Alignment); what is typed or pasted made upper or lower case
  (CharacterCase) or kept to digits (NumbersOnly; Controls.TextFilters);
  the selection read and set as a start and a length (SelectionStart,
  SelectionLength, SelectRange), replaced (ReplaceSelectedText) and
  shown also while the box has not the focus (HideSelection False); the
  caret moved (CaretPosition); one change taken back (CanUndo, Undo).
}
unit Controls.EditBox;

{$mode objfpc}
{$H+}

interface

uses
  Drawing.Rectangles,
  Drawing.Canvas,
  Controls.DragData,
  Controls.Base,
  Controls.Text,
  Controls.TextFilters,
  Controls.EditCommands;

type
  TEditBox = class(TControl)
  private
    FCaret: LongInt;
    FAnchor: LongInt;
    FScroll: LongInt;
    FSelecting: Boolean;
    FMaximumLength: LongInt;
    FReadOnly: Boolean;
    FHidesText: Boolean;
    FBorderless: Boolean;
    FPlaceholder: string;
    FAlignment: THorizontalAlignment;
    FCharacterCase: TCharacterCase;
    FNumbersOnly: Boolean;
    FHideSelection: Boolean;
    FMaskCharacter: LongWord;
    { The text and the caret before the last change (Undo). }
    FUndoText: string;
    FUndoCaret: LongInt;
    FCanUndo: Boolean;
    procedure SetAlignment(Value: THorizontalAlignment);
    procedure SetCharacterCase(Value: TCharacterCase);
    procedure SetHideSelection(Value: Boolean);
    procedure SetMaskCharacter(Value: LongWord);
    procedure SetCaretIndex(Value: LongInt);
    function AlignmentShift: LongInt;
    function Filtered(const Inserted: string): string;
    procedure SetBorderless(Value: Boolean);
    procedure SetPlaceholder(const Value: string);
    function TextLeft: LongInt;
    function ShownText: string;
    procedure SetHidesText(Value: Boolean);
    function CaretX(Position: LongInt): LongInt;
    function PositionAt(X: LongInt): LongInt;
    procedure MoveCaret(Position: LongInt; Extend: Boolean);
    procedure ReplaceSelection(const Inserted: string);
    procedure ScrollToCaret;
  protected
    procedure Paint(var Canvas: TCanvas); override;
    procedure PaintCaret(var Canvas: TCanvas; TextTop: LongInt; const Face: TRectangle);
    procedure PointerDown(X, Y: LongInt; Button: LongWord); override;
    procedure PointerMove(X, Y: LongInt; Buttons: LongWord); override;
    procedure PointerUp(X, Y: LongInt; Button: LongWord); override;
    function KeyDown(Code, Character, Modifiers: LongWord): Boolean; override;
    procedure TextChanged; override;
    { The edit menu, unless OnContextMenu is set: then the program's. }
    procedure ContextMenu(X, Y: LongInt; FromKeyboard: Boolean); override;
    { Text (or files, as their paths) dropped goes where it is let go. }
    function DragOver(Data: TDragData; X, Y: LongInt; Modifiers: LongWord): TDropEffect; override;
    procedure DragDrop(Data: TDragData; X, Y: LongInt; Effect: TDropEffect); override;
  public
    constructor Create(AParent: TControl); override;
    function PreferredSize: TSize; override;
    procedure SelectAll;
    { Opens the edit menu (cut, copy, paste, select all) at (X, Y), its
      own pixels: what a right click does when the program has no
      context menu of its own. }
    procedure OpenEditMenu(X, Y: LongInt);
    { Selects Count characters from character First (the caret at their
      end). }
    procedure SelectRange(First, Count: LongInt);
    function SelectedText: string;
    { The selection's first character, its end, its length (characters;
      the caret's place when nothing is selected). }
    function SelectionStart: LongInt;
    function SelectionEnd: LongInt;
    function SelectionLength: LongInt;
    function HasSelection: Boolean;
    { The selection replaced by NewText (inserted at the caret if there
      is none), as the program's change: read-only or not, filtered as
      typing is, announced. }
    procedure ReplaceSelectedText(const NewText: string);
    { Whether there is a change to take back, and taking it back (the
      text and caret before the last change). }
    function CanUndo: Boolean;
    procedure Undo;
    procedure CutToClipboard;
    procedure CopyToClipboard;
    procedure PasteFromClipboard;
    procedure RunEditCommand(Command: TEditCommand);
    { The caret's place (characters); set, it moves there and nothing is
      selected. }
    property CaretPosition: LongInt read FCaret write SetCaretIndex;
    { The text's place while it fits (left unless set). }
    property Alignment: THorizontalAlignment read FAlignment write SetAlignment;
    { What typed and pasted letters become (as typed unless set; set, the
      text there is changed too). }
    property CharacterCase: TCharacterCase read FCharacterCase write SetCharacterCase;
    { Only digits are taken (typed or pasted). }
    property NumbersOnly: Boolean read FNumbersOnly write FNumbersOnly;
    { True (the default): the selection shows only while it has the
      focus. }
    property HideSelection: Boolean read FHideSelection write SetHideSelection;
    { The character a hidden text shows for each of its own (0, the
      default: a dot, U+2022). }
    property MaskCharacter: LongWord read FMaskCharacter write SetMaskCharacter;
    { 0: no limit (characters). }
    property MaximumLength: LongInt read FMaximumLength write FMaximumLength;
    property ReadOnly: Boolean read FReadOnly write FReadOnly;
    { Shows dots instead of the characters (a password box). }
    property HidesText: Boolean read FHidesText write SetHidesText;
    { No bevel of its own: the field inside a control that draws the
      frame (an address bar with buttons in it). }
    property Borderless: Boolean read FBorderless write SetBorderless;
    { Shown greyed while the box is empty and has not the focus (what
      a search box searches with). }
    property Placeholder: string read FPlaceholder write SetPlaceholder;
  end;

implementation

uses
  SysUtils,
  Controls.TextPositions,
  Controls.ControlLooks,
  Abi.SystemCalls,
  Drawing.Bevels,
  Windowing.InputMetrics,
  Windowing.Protocol,
  Windowing.Theme,
  Windowing.Connection,
  Controls.Keys,
  Windowing.PrimarySelection,
  Controls.Clipboard,
  Controls.SystemDrag,
  Controls.LayoutRules,
  Controls.Painting,
  Controls.OutlinedParts;

constructor TEditBox.Create(AParent: TControl);
begin
  inherited Create(AParent);
  CanFocus := True;
  PointerShape := PointerTextBeam;
  FHideSelection := True;
end;

const
  { Logical units: the width a box without one of its own gets, and the
    room above and below a line of text (the bevel and a gap). }
  DefaultEditWidth = 120;
  EditRoomDown = 8;
  MinimumEditHeight = 22;

{ Its width is the program's (what it is now); its height fits a line. }
function TEditBox.PreferredSize: TSize;
var
  Width: LongInt;
  Height: LongInt;
begin
  Width := RectangleWidth(Bounds);
  if Width <= 0 then
    Width := DefaultEditWidth;
  Height := PixelsToLogicalCeiling(TextHeight(ControlFace)) + EditRoomDown;
  if Height < MinimumEditHeight then
    Height := MinimumEditHeight;
  Result := MakeSize(Width, Height);
end;

function TEditBox.TextLeft: LongInt;
begin
  if FBorderless then
    Result := Scaled(2)
  else
    Result := Scaled(4);
end;

procedure TEditBox.SetBorderless(Value: Boolean);
begin
  FBorderless := Value;
  Invalidate;
end;

procedure TEditBox.SetPlaceholder(const Value: string);
begin
  FPlaceholder := Value;
  Invalidate;
end;

const
  { U+2022, the bullet, in UTF-8. }
  HiddenCharacter = #$E2#$80#$A2;

function TEditBox.ShownText: string;
begin
  if not FHidesText then
    Exit(Text);
  if FMaskCharacter = 0 then
    Result := MaskText(Text, HiddenCharacter)
  else
    Result := MaskText(Text, EncodeCodePoint(FMaskCharacter));
end;

procedure TEditBox.SetMaskCharacter(Value: LongWord);
begin
  FMaskCharacter := Value;
  Invalidate;
end;

procedure TEditBox.SetAlignment(Value: THorizontalAlignment);
begin
  FAlignment := Value;
  Invalidate;
end;

procedure TEditBox.SetHideSelection(Value: Boolean);
begin
  FHideSelection := Value;
  Invalidate;
end;

procedure TEditBox.SetCharacterCase(Value: TCharacterCase);
begin
  FCharacterCase := Value;
  if Value <> CaseAsTyped then
    Text := ApplyCharacterCase(Text, Value);
end;

procedure TEditBox.SetCaretIndex(Value: LongInt);
begin
  MoveCaret(Value, False);
end;

{ How far right the text starts: nothing for left alignment or text that
  does not fit (it scrolls), else what centres or right-aligns it. }
function TEditBox.AlignmentShift: LongInt;
var
  Room: LongInt;
begin
  Result := 0;
  if MirroredAlignment(FAlignment) = AlignTextLeft then
    Exit;
  Room := RectangleWidth(PixelBounds) - 2 * TextLeft - TextWidth(ControlFace, ShownText);
  if Room <= 0 then
    Exit;
  if MirroredAlignment(FAlignment) = AlignTextCenter then
    Result := Room div 2
  else
    Result := Room;
end;

{ What of Inserted the box takes: digits only, in its case. }
function TEditBox.Filtered(const Inserted: string): string;
begin
  Result := Inserted;
  if FNumbersOnly then
    Result := KeepDigits(Result);
  Result := ApplyCharacterCase(Result, FCharacterCase);
end;

function TEditBox.SelectionLength: LongInt;
begin
  Result := SelectionEnd - SelectionStart;
end;

procedure TEditBox.ReplaceSelectedText(const NewText: string);
var
  WasReadOnly: Boolean;
begin
  WasReadOnly := FReadOnly;
  FReadOnly := False;
  try
    ReplaceSelection(NewText);
  finally
    FReadOnly := WasReadOnly;
  end;
end;

function TEditBox.CanUndo: Boolean;
begin
  Result := FCanUndo;
end;

procedure TEditBox.Undo;
var
  Previous: string;
  PreviousCaret: LongInt;
begin
  if not FCanUndo then
    Exit;
  Previous := FUndoText;
  PreviousCaret := FUndoCaret;
  { Undo again takes the undo back. }
  FUndoText := Text;
  FUndoCaret := FCaret;
  Text := Previous;
  MoveCaret(PreviousCaret, False);
end;

procedure TEditBox.SetHidesText(Value: Boolean);
begin
  FHidesText := Value;
  Invalidate;
end;

function TEditBox.CaretX(Position: LongInt): LongInt;
begin
  Result := TextLeft + AlignmentShift - FScroll + TextWidth(ControlFace, CharactersOf(ShownText, 0, Position));
end;

function TEditBox.PositionAt(X: LongInt): LongInt;
var
  Count: LongInt;
  Position: LongInt;
begin
  Count := CharacterCountOf(Text);
  for Position := 0 to Count - 1 do
    { Past the middle of the character: after it. }
    if X < (CaretX(Position) + CaretX(Position + 1)) div 2 then
      Exit(Position);
  Result := Count;
end;

function TEditBox.SelectionStart: LongInt;
begin
  if FAnchor < FCaret then
    Result := FAnchor
  else
    Result := FCaret;
end;

function TEditBox.SelectionEnd: LongInt;
begin
  if FAnchor > FCaret then
    Result := FAnchor
  else
    Result := FCaret;
end;

function TEditBox.SelectedText: string;
begin
  Result := CharactersOf(Text, SelectionStart, SelectionEnd - SelectionStart);
end;

function TEditBox.HasSelection: Boolean;
begin
  Result := FAnchor <> FCaret;
end;

procedure TEditBox.CopyToClipboard;
begin
  if HasSelection and not FHidesText then
    SetClipboardText(SelectedText);
end;

procedure TEditBox.CutToClipboard;
begin
  if not HasSelection or FReadOnly or FHidesText then
    Exit;
  SetClipboardText(SelectedText);
  ReplaceSelection('');
end;

{ The clipboard's text up to its first line break: a line of it. }
function FirstLineOf(const Text: string): string;
var
  Index: LongInt;
begin
  for Index := 1 to Length(Text) do
    if (Text[Index] = #10) or (Text[Index] = #13) then
      Exit(Copy(Text, 1, Index - 1));
  Result := Text;
end;

procedure TEditBox.PasteFromClipboard;
var
  Pasted: string;
begin
  if FReadOnly then
    Exit;
  Pasted := ClipboardText;
  if Pasted <> '' then
    ReplaceSelection(FirstLineOf(Pasted));
end;

function TEditBox.DragOver(Data: TDragData; X, Y: LongInt; Modifiers: LongWord): TDropEffect;
var
  Dropped: string;
begin
  Result := DropNone;
  { (Its own text is not dragged out of it.) }
  if FReadOnly or not Enabled or (Data.Source = Self) or not DragDataAsText(Data, Dropped) then
    Exit;
  Result := DropCopy;
end;

procedure TEditBox.DragDrop(Data: TDragData; X, Y: LongInt; Effect: TDropEffect);
var
  Dropped: string;
begin
  if FReadOnly or not DragDataAsText(Data, Dropped) then
    Exit;
  SetFocus;
  MoveCaret(PositionAt(X), False);
  ReplaceSelection(FirstLineOf(StringReplace(Dropped, #10, ' ', [rfReplaceAll])));
end;

procedure TEditBox.RunEditCommand(Command: TEditCommand);
begin
  case Command of
    EditCommandCut: CutToClipboard;
    EditCommandCopy: CopyToClipboard;
    EditCommandPaste: PasteFromClipboard;
    EditCommandSelectAll: SelectAll;
  end;
end;

procedure TEditBox.SelectAll;
begin
  FAnchor := 0;
  FCaret := CharacterCountOf(Text);
  ScrollToCaret;
  Invalidate;
end;

procedure TEditBox.SelectRange(First, Count: LongInt);
begin
  MoveCaret(First, False);
  MoveCaret(First + Count, True);
end;

procedure TEditBox.ScrollToCaret;
var
  X: LongInt;
  Width: LongInt;
begin
  Width := RectangleWidth(PixelBounds);
  X := CaretX(FCaret);
  if X < TextLeft then
    FScroll := FScroll - (TextLeft - X)
  else if X > Width - TextLeft then
    FScroll := FScroll + (X - (Width - TextLeft));
  if FScroll < 0 then
    FScroll := 0;
end;

procedure TEditBox.MoveCaret(Position: LongInt; Extend: Boolean);
begin
  if Position < 0 then
    Position := 0;
  if Position > CharacterCountOf(Text) then
    Position := CharacterCountOf(Text);
  FCaret := Position;
  if not Extend then
    FAnchor := Position;
  ScrollToCaret;
  Invalidate;
end;

procedure TEditBox.ReplaceSelection(const Inserted: string);
var
  Taken: string;
  Count: LongInt;
  NewText: string;
  Start: LongInt;
begin
  if FReadOnly then
    Exit;
  Taken := Filtered(Inserted);
  { Something typed that the box does not take (a letter in a box of
    digits) changes nothing. }
  if (Taken = '') and (Inserted <> '') then
    Exit;
  Count := CharacterCountOf(Text);
  Start := SelectionStart;
  if (FMaximumLength > 0) and (Count - (SelectionEnd - Start) + CharacterCountOf(Taken) > FMaximumLength) then
    Exit;
  NewText := CharactersOf(Text, 0, Start) + Taken + CharactersOf(Text, SelectionEnd, Count);
  if NewText <> Text then
  begin
    FUndoText := Text;
    FUndoCaret := FCaret;
    FCanUndo := True;
  end;
  FCaret := Start + CharacterCountOf(Taken);
  FAnchor := FCaret;
  { Text's setter announces the change; the caret is set already. }
  Text := NewText;
  ScrollToCaret;
end;

procedure TEditBox.TextChanged;
var
  Count: LongInt;
begin
  Count := CharacterCountOf(Text);
  if FCaret > Count then
    FCaret := Count;
  if FAnchor > Count then
    FAnchor := Count;
  Changed;
end;

function TEditBox.KeyDown(Code, Character, Modifiers: LongWord): Boolean;
var
  Extend: Boolean;
  Command: TEditCommand;
begin
  Result := True;
  Extend := (Modifiers and ModifierShift) <> 0;
  if EditCommandOfKey(Code, Modifiers, Command) then
  begin
    RunEditCommand(Command);
    Exit;
  end;
  case Code of
    KeyArrowLeft: MoveCaret(FCaret - 1, Extend);
    KeyArrowRight: MoveCaret(FCaret + 1, Extend);
    KeyHome: MoveCaret(0, Extend);
    KeyEnd: MoveCaret(CharacterCountOf(Text), Extend);
    KeyBackspace:
      begin
        if FAnchor = FCaret then
          FAnchor := FCaret - 1;
        if FAnchor < 0 then
          FAnchor := 0;
        ReplaceSelection('');
      end;
    KeyDelete:
      begin
        if FAnchor = FCaret then
          FAnchor := FCaret + 1;
        if FAnchor > CharacterCountOf(Text) then
          FAnchor := CharacterCountOf(Text);
        ReplaceSelection('');
      end;
  else
    if (Character >= 32) and (Character <> 127) and ((Modifiers and ModifierControl) = 0) then
      ReplaceSelection(Utf8Of(Character))
    else
      Result := False;
  end;
end;

procedure TEditBox.PointerDown(X, Y: LongInt; Button: LongWord);
var
  Pasted: string;
begin
  { The middle button pastes the primary selection where it is pressed. }
  if (Button = ButtonMiddle) and not FReadOnly then
  begin
    MoveCaret(PositionAt(X), False);
    if ReadPrimarySelectionText(Pasted) and (Pasted <> '') then
      ReplaceSelection(FirstLineOf(Pasted));
    Exit;
  end;
  if Button <> ButtonLeft then
    Exit;
  FSelecting := True;
  MoveCaret(PositionAt(X), False);
end;

procedure TEditBox.PointerMove(X, Y: LongInt; Buttons: LongWord);
begin
  if FSelecting then
    MoveCaret(PositionAt(X), True);
end;

procedure TEditBox.PointerUp(X, Y: LongInt; Button: LongWord);
begin
  { What the pointer selected is the primary selection (a hidden text's
    never is). }
  if FSelecting and (Button = ButtonLeft) and HasSelection and not FHidesText then
    WritePrimarySelectionText(SelectedText);
  FSelecting := False;
end;

{ The window asks for the context menu as the right button is let go,
  so the release does not land on the menu. }
procedure TEditBox.ContextMenu(X, Y: LongInt; FromKeyboard: Boolean);
begin
  if Assigned(OnContextMenu) then
    inherited ContextMenu(X, Y, FromKeyboard)
  else
    OpenEditMenu(X, Y);
end;

procedure TEditBox.OpenEditMenu(X, Y: LongInt);
begin
  ShowEditMenu(Self, X, Y, AvailableEditCommands(HasSelection and not FHidesText, FReadOnly), @RunEditCommand);
end;

procedure TEditBox.Paint(var Canvas: TCanvas);
var
  Box: TRectangle;
  Inner: TCanvas;
  Face: TRectangle;
  TextTop: LongInt;
  SelectionLeft: LongInt;
  SelectionRight: LongInt;
begin
  Box := MakeRectangle(0, 0, RectangleWidth(PixelBounds), RectangleHeight(PixelBounds));
  if FBorderless then
  begin
    if Enabled and not FReadOnly then
      FillRectangle(Canvas, Box, FieldColor)
    else
      FillRectangle(Canvas, Box, FaceColor);
  end
  else if Enabled and not FReadOnly then
    DrawFieldBox(Canvas, Box, FieldColor, Focused, True)
  else
    DrawFieldBox(Canvas, Box, FaceColor, Focused and Enabled, Enabled);
  if ControlFace = nil then
    Exit;
  { Text stays inside the bevel. }
  Inner := Canvas;
  if FBorderless then
    Face := Box
  else
    Face := InflateRectangle(Box, -BevelWidth);
  NarrowCanvasClip(Inner, Face);
  TextTop := (RectangleHeight(Box) - TextHeight(ControlFace)) div 2;
  { The placeholder stays while the box is focused, until something is
    typed, as in browsers; the caret is drawn over it. }
  if (Text = '') and (FPlaceholder <> '') then
  begin
    DrawTextInBox(Inner, ControlFace, FPlaceholder, MakeRectangle(TextLeft, TextTop, RectangleWidth(Face),
      TextHeight(ControlFace)), AlignTextLeft, Theme.DisabledText);
    PaintCaret(Inner, TextTop, Face);
    Exit;
  end;
  if Enabled then
    DrawStyledTextInBox(Inner, ControlFace, OwnFont.Styles, ShownText, MakeRectangle(TextLeft + AlignmentShift - FScroll,
      TextTop, 1 shl 20, TextHeight(ControlFace)), AlignTextLeft, FieldTextColor)
  else
    DrawDisabledText(Inner, ControlFace, ShownText, TextLeft + AlignmentShift - FScroll, TextTop);
  if (Focused or not FHideSelection) and (SelectionStart <> SelectionEnd) then
  begin
    SelectionLeft := CaretX(SelectionStart);
    SelectionRight := CaretX(SelectionEnd);
    FillRectangle(Inner, MakeRectangle(SelectionLeft, TextTop, SelectionRight - SelectionLeft, TextHeight(ControlFace)),
      Theme.Selection);
    DrawStyledTextInBox(Inner, ControlFace, OwnFont.Styles, CharactersOf(ShownText, SelectionStart,
      SelectionEnd - SelectionStart), MakeRectangle(SelectionLeft, TextTop, 1 shl 20,
      TextHeight(ControlFace)), AlignTextLeft, Theme.SelectionText);
  end;
  PaintCaret(Inner, TextTop, Face);
end;

{ The caret, blinked by the window (it places it, only it is painted
  again as it blinks), and drawn when it shows; inside Face. }
procedure TEditBox.PaintCaret(var Canvas: TCanvas; TextTop: LongInt; const Face: TRectangle);
var
  Bar: TRectangle;
begin
  if not Focused then
    Exit;
  Bar := MakeRectangle(CaretX(FCaret), TextTop, Scaled(CaretWidth), TextHeight(ControlFace));
  if not IntersectRectangles(Bar, Face, Bar) then
    Bar := MakeRectangle(0, 0, 0, 0);
  PlaceOwnCaret(Bar);
  if OwnCaretShowsNow then
    FillRectangle(Canvas, Bar, FieldTextColor);
end;

end.
