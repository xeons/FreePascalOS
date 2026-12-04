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
  Combo boxes: a choice among items, shown in a field with a drop
  button; the items in a list that drops below it.

  A click on the field or the button opens the list (a pop-up); a click
  in it (or Enter) chooses and closes it, Escape or a click elsewhere
  closes it. With the list closed, the up and down arrows change the
  choice. A new choice is announced (OnChange, NotifyChanged).

  The text shown is always the chosen item's: when the items change
  (one renamed, inserted before it, or the list cleared), it follows,
  and so does an open list.

  An editable combo box (Editable) has an edit box in its field
  (EditBox: its selection, its limit, its case) where any text may be
  typed: the choice follows the text when it is one of the items, and
  each change is announced (OnChange); choosing an item puts its text
  there. The program may draw the items itself (OnDrawItem, in the list
  and in the field of a box that is not editable), say how many show at
  once (DropDownCount) and hear the list open and close (OnDropDown,
  OnCloseUp).
}
unit Controls.ComboBox;

{$mode objfpc}
{$H+}

interface

uses
  Classes,
  Drawing.Rectangles,
  Drawing.Canvas,
  Controls.Base,
  Controls.Popups,
  Controls.EditBox,
  Controls.ListBox;

type
  TComboBox = class;

  { Draws item Index in Row: in the dropped list, or in the field
    (InField) for the chosen one (-1: none chosen). }
  TComboDrawItemEvent = procedure(Sender: TComboBox; var Canvas: TCanvas; Index: LongInt; const Row: TRectangle;
    State: TListItemDrawStates; InField: Boolean) of object;

  { How high item Index is in the dropped list (pixels; Height starts as
    the list's line height). }
  TComboMeasureItemEvent = procedure(Sender: TComboBox; Index: LongInt; var Height: LongInt) of object;

  { The dropped list: a click chooses. }
  TComboList = class(TListBox)
  private
    FCombo: TComboBox;
  protected
    procedure PointerUp(X, Y: LongInt; Button: LongWord); override;
    function KeyDown(Code, Character, Modifiers: LongWord): Boolean; override;
  end;

  TComboBox = class(TControl)
  private
    FItems: TStringList;
    FItemIndex: LongInt;
    FPopup: TPopupWindow;
    FList: TComboList;
    FEdit: TEditBox;
    FSyncingText: Boolean;
    FDropDownCount: LongInt;
    FOnDropDown: TControlEvent;
    FOnCloseUp: TControlEvent;
    FOnDrawItem: TComboDrawItemEvent;
    FOnMeasureItem: TComboMeasureItemEvent;
    procedure FreeAndNilEdit;
    procedure ListMeasuresItem(Sender: TListBox; Index: LongInt; var Height: LongInt);
    function GetEditable: Boolean;
    procedure SetEditable(Value: Boolean);
    procedure EditChanged(Sender: TControl);
    procedure ListDrawsItem(Sender: TListBox; var Canvas: TCanvas; Index: LongInt; const Row: TRectangle;
      State: TListItemDrawStates);
    function FieldRectangle: TRectangle;
    function ArrowLeft: LongInt;
    procedure SetItemIndex(Value: LongInt);
    procedure ShowChosenItem;
    procedure ItemsChanged(Sender: TObject);
    procedure ListDismissed(Sender: TControl);
  protected
    procedure Paint(var Canvas: TCanvas); override;
    procedure PaintOutlined(var Canvas: TCanvas; const Box: TRectangle);
    procedure PointerDown(X, Y: LongInt; Button: LongWord); override;
    function KeyDown(Code, Character, Modifiers: LongWord): Boolean; override;
    procedure TextChanged; override;
    procedure Layout; override;
    procedure LooksChanged; override;
  public
    constructor Create(AParent: TControl); override;
    destructor Destroy; override;
    procedure DropDown;
    procedure CloseUp;
    { The list chose Index. }
    procedure Choose(Index: LongInt);
    function DroppedDown: Boolean;
    function PreferredSize: TSize; override;
    property Items: TStringList read FItems;
    property ItemIndex: LongInt read FItemIndex write SetItemIndex;
    { Any text may be typed in its field (False unless set). }
    property Editable: Boolean read GetEditable write SetEditable;
    { The edit box in the field of an editable box (nil otherwise). }
    property EditBox: TEditBox read FEdit;
    { The most items the dropped list shows at once (8 unless set). }
    property DropDownCount: LongInt read FDropDownCount write FDropDownCount;
    property OnDropDown: TControlEvent read FOnDropDown write FOnDropDown;
    property OnCloseUp: TControlEvent read FOnCloseUp write FOnCloseUp;
    property OnDrawItem: TComboDrawItemEvent read FOnDrawItem write FOnDrawItem;
    { Set, the dropped list's items have heights of their own (with
      OnDrawItem, for items drawn by the program). }
    property OnMeasureItem: TComboMeasureItemEvent read FOnMeasureItem write FOnMeasureItem;
  end;

implementation

uses
  Windowing.Displays,
  Controls.MenuPlacement,
  Controls.ControlLooks,
  Abi.SystemCalls,
  Drawing.Bevels,
  Drawing.Shapes,
  Windowing.Theme,
  Windowing.Connection,
  Controls.Keys,
  Controls.Text,
  Controls.Window,
  Controls.Buttons,
  Controls.LayoutRules,
  Controls.Painting,
  Controls.OutlinedParts,
  Controls.PartPainting,
  Drawing.Colors;

const
  MaximumDroppedItems = 8;

procedure TComboList.PointerUp(X, Y: LongInt; Button: LongWord);
begin
  inherited PointerUp(X, Y, Button);
  if (Button = ButtonLeft) and (ItemAt(Y) >= 0) then
    FCombo.Choose(ItemAt(Y));
end;

function TComboList.KeyDown(Code, Character, Modifiers: LongWord): Boolean;
begin
  if IsEnterKey(Code) then
  begin
    FCombo.Choose(ItemIndex);
    Exit(True);
  end;
  if Code = KeyEscape then
  begin
    FCombo.CloseUp;
    Exit(True);
  end;
  Result := inherited KeyDown(Code, Character, Modifiers);
end;

constructor TComboBox.Create(AParent: TControl);
begin
  inherited Create(AParent);
  CanFocus := True;
  FItems := TStringList.Create;
  FItems.OnChange := @ItemsChanged;
  FItemIndex := -1;
  FDropDownCount := MaximumDroppedItems;
end;

function TComboBox.GetEditable: Boolean;
begin
  Result := FEdit <> nil;
end;

procedure TComboBox.SetEditable(Value: Boolean);
begin
  if Value = (FEdit <> nil) then
    Exit;
  if Value then
  begin
    FEdit := TEditBox.Create(Self);
    FEdit.Borderless := True;
    FEdit.Text := Text;
    FEdit.OnChange := @EditChanged;
    FEdit.OwnFont := OwnFont;
    { The focus goes to the field, which passes the arrows on. }
    CanFocus := False;
  end
  else
  begin
    FreeAndNilEdit;
    CanFocus := True;
  end;
  RequestLayout;
  Invalidate;
end;

procedure TComboBox.FreeAndNilEdit;
var
  Edit: TEditBox;
begin
  Edit := FEdit;
  FEdit := nil;
  Edit.Free;
end;

{ Typed in the field: the text is the box's, the choice the item it
  names, if any. }
procedure TComboBox.EditChanged(Sender: TControl);
begin
  if FSyncingText then
    Exit;
  FSyncingText := True;
  try
    Text := FEdit.Text;
    FItemIndex := FItems.IndexOf(FEdit.Text);
  finally
    FSyncingText := False;
  end;
  Changed;
end;

procedure TComboBox.TextChanged;
begin
  if (FEdit <> nil) and not FSyncingText and (FEdit.Text <> Text) then
  begin
    FSyncingText := True;
    try
      FEdit.Text := Text;
      FEdit.SelectAll;
    finally
      FSyncingText := False;
    end;
  end;
  inherited TextChanged;
end;

function TComboBox.ArrowLeft: LongInt;
begin
  if Theme.OutlinedLook then
    Result := RectangleWidth(PixelBounds) - Scaled(Theme.ScrollBarWidth + 4)
  else
    Result := RectangleWidth(PixelBounds) - BevelWidth - Scaled(Theme.ScrollBarWidth);
end;

{ Where the text goes, own pixels. }
function TComboBox.FieldRectangle: TRectangle;
var
  Inset: LongInt;
begin
  if Theme.OutlinedLook then
    Inset := FieldInset
  else
    Inset := BevelWidth;
  Result := MakeRectangle(Inset + 1, Inset, ArrowLeft - Inset - 1, RectangleHeight(PixelBounds) - 2 * Inset);
end;

procedure TComboBox.Layout;
var
  Field: TRectangle;
begin
  inherited Layout;
  if FEdit = nil then
    Exit;
  Field := FieldRectangle;
  FEdit.AssignBounds(Unscaled(Field.Left), Unscaled(Field.Top), Unscaled(RectangleWidth(Field)),
    Unscaled(RectangleHeight(Field)));
  FEdit.UpdatePixelBounds;
end;

procedure TComboBox.ListMeasuresItem(Sender: TListBox; Index: LongInt; var Height: LongInt);
begin
  if Assigned(FOnMeasureItem) then
    FOnMeasureItem(Self, Index, Height);
end;

procedure TComboBox.ListDrawsItem(Sender: TListBox; var Canvas: TCanvas; Index: LongInt; const Row: TRectangle;
  State: TListItemDrawStates);
begin
  if Assigned(FOnDrawItem) then
    FOnDrawItem(Self, Canvas, Index, Row, State, False);
end;

destructor TComboBox.Destroy;
begin
  CloseUp;
  FItems.Free;
  inherited Destroy;
end;

{ The text shown is the chosen item's (or nothing, with none chosen). }
procedure TComboBox.ShowChosenItem;
begin
  if FItemIndex >= 0 then
    Text := FItems[FItemIndex]
  else if FEdit = nil then
    Text := '';
  Invalidate;
end;

procedure TComboBox.ItemsChanged(Sender: TObject);
begin
  if FItemIndex >= FItems.Count then
    FItemIndex := FItems.Count - 1;
  ShowChosenItem;
  if FList <> nil then
  begin
    FList.Items.Assign(FItems);
    FList.ItemIndex := FItemIndex;
  end;
end;

procedure TComboBox.SetItemIndex(Value: LongInt);
begin
  if Value >= FItems.Count then
    Value := FItems.Count - 1;
  if Value < -1 then
    Value := -1;
  if Value = FItemIndex then
  begin
    { The same choice: nothing to announce, but its text may be new. }
    ShowChosenItem;
    Exit;
  end;
  FItemIndex := Value;
  ShowChosenItem;
  Changed;
end;

function TComboBox.DroppedDown: Boolean;
begin
  Result := FPopup <> nil;
end;

procedure TComboBox.DropDown;
var
  Window: TControlWindow;
  Rows: LongInt;
  Height: LongInt;
  Index, ItemPixels, Pixels: LongInt;
  Box: TRectangle;
  Placement: TMenuPlacement;
begin
  if (FPopup <> nil) or (FItems.Count = 0) then
    Exit;
  Window := TControlWindow(Host.OwnerWindow);
  if Assigned(FOnDropDown) then
    FOnDropDown(Self);
  Rows := FItems.Count;
  if (FDropDownCount > 0) and (Rows > FDropDownCount) then
    Rows := FDropDownCount;
  if Assigned(FOnMeasureItem) then
  begin
    { As high as the first Rows items measure. }
    Pixels := 0;
    for Index := 0 to Rows - 1 do
    begin
      ItemPixels := TextHeight(ControlFace) + Scaled(2);
      FOnMeasureItem(Self, Index, ItemPixels);
      if ItemPixels < 1 then
        ItemPixels := 1;
      Inc(Pixels, ItemPixels);
    end;
    Height := Unscaled(Pixels + 4) + 1;
  end
  else
    Height := Unscaled(Rows * (TextHeight(ControlFace) + Scaled(2)) + 4) + 1;
  { Below the box, above it without room below, inside the work area
    (the list scrolls if it is cut to the room there is). }
  Box := MakeRectangle(Window.ScreenLeft + Unscaled(PixelBounds.Left), Window.ScreenTop + Unscaled(PixelBounds.Top),
    Unscaled(RectangleWidth(PixelBounds)), Unscaled(RectangleHeight(PixelBounds)));
  Placement := PlaceMenuFromBox(Box, RectangleWidth(Box), Height, False, WorkAreaAtPoint(Box.Left, Box.Top));
  FPopup := TPopupWindow.CreatePopup(Window, Placement.Left, Placement.Top, RectangleWidth(Box), Placement.Height);
  FPopup.OnDismiss := @ListDismissed;
  FList := TComboList.Create(FPopup.Root);
  FList.FCombo := Self;
  FList.Align := AlignClient;
  FList.OwnFont := OwnFont;
  if Assigned(FOnDrawItem) then
    FList.OnDrawItem := @ListDrawsItem;
  if Assigned(FOnMeasureItem) then
    FList.OnMeasureItem := @ListMeasuresItem;
  FList.Items.Assign(FItems);
  FList.ItemIndex := FItemIndex;
  FList.SetFocus;
  FPopup.Popup;
  Invalidate;
end;

procedure TComboBox.ListDismissed(Sender: TControl);
begin
  FPopup := nil;
  FList := nil;
  Invalidate;
  if FEdit <> nil then
    FEdit.SetFocus;
  if Assigned(FOnCloseUp) then
    FOnCloseUp(Self);
end;

procedure TComboBox.CloseUp;
begin
  if FPopup <> nil then
    FPopup.Dismiss;
end;

procedure TComboBox.Choose(Index: LongInt);
begin
  CloseUp;
  ItemIndex := Index;
  if FEdit <> nil then
    FEdit.SelectAll;
end;

{ The outlined look: a field (its outline the accent's while focused or
  open) with a chevron at its right end. }
procedure TComboBox.PaintOutlined(var Canvas: TCanvas; const Box: TRectangle);
var
  Arrow: TRectangle;
  Field: TRectangle;
  TextColor: TColor;
begin
  DrawFieldBox(Canvas, Box, FieldColor, Focused or DroppedDown or ((FEdit <> nil) and FEdit.Focused), Enabled);
  Arrow := MakeRectangle(Box.Right - Scaled(Theme.ScrollBarWidth + 4), 0, Scaled(Theme.ScrollBarWidth + 4),
    RectangleHeight(Box));
  TextColor := FieldTextColor;
  if not Enabled then
    TextColor := Theme.DisabledText;
  if DroppedDown then
    DrawChevronGlyph(Canvas, Arrow, ArrowUp, Scaled(8), Theme.Accent)
  else
    DrawChevronGlyph(Canvas, Arrow, ArrowDown, Scaled(8), TextColor);
  Field := MakeRectangle(FieldInset + Scaled(3), FieldInset, Arrow.Left - FieldInset - Scaled(3),
    RectangleHeight(Box) - 2 * FieldInset);
  if FEdit <> nil then
    Exit;
  if Assigned(FOnDrawItem) then
  begin
    FOnDrawItem(Self, Canvas, FItemIndex, Field, [], True);
    Exit;
  end;
  DrawStyledTextInBox(Canvas, ControlFace, OwnFont.Styles, ReadingText(Text), Field, MirroredAlignment(AlignTextLeft), TextColor);
end;

procedure TComboBox.Paint(var Canvas: TCanvas);
var
  Box: TRectangle;
  Button: TRectangle;
  Field: TRectangle;
  Inset: LongInt;
begin
  Box := MakeRectangle(0, 0, RectangleWidth(PixelBounds), RectangleHeight(PixelBounds));
  if Theme.OutlinedLook then
  begin
    PaintOutlined(Canvas, Box);
    Exit;
  end;
  Inset := BevelWidth;
  FillRectangle(Canvas, Box, FieldColor);
  DrawSunkenBevel(Canvas, Box);
  Button := MakeRectangle(Box.Right - Inset - Scaled(Theme.ScrollBarWidth), Inset, Scaled(Theme.ScrollBarWidth),
    RectangleHeight(Box) - 2 * Inset);
  DrawButtonFace(Canvas, Button, DroppedDown, False);
  DrawArrowGlyph(Canvas, Button, ArrowDown, RectangleWidth(Button) div 4, FaceTextColor);
  Field := MakeRectangle(Inset + 1, Inset + 1, Button.Left - Inset - 2, RectangleHeight(Box) - 2 * Inset - 2);
  if FEdit <> nil then
    Exit;
  if Assigned(FOnDrawItem) then
    FOnDrawItem(Self, Canvas, FItemIndex, Field, [], True)
  else if Focused and not DroppedDown then
  begin
    FillRectangle(Canvas, Field, Theme.Selection);
    DrawTextInBox(Canvas, ControlFace, Text, InflateRectangle(Field, -Scaled(2)), AlignTextLeft, Theme.SelectionText);
    DrawFocusFrame(Canvas, Field, Theme.SelectionText);
  end
  else
    DrawTextInBox(Canvas, ControlFace, Text, InflateRectangle(Field, -Scaled(2)), AlignTextLeft, FieldTextColor);
end;

const
  { Logical units: room around the text in the field, above and below. }
  ComboFieldRoom = 12;
  ComboRoomDown = 8;
  MinimumComboHeight = 22;

{ The widest item, the drop button beside it; a line high. }
function TComboBox.PreferredSize: TSize;
var
  Index: LongInt;
  Widest: LongInt;
  Height: LongInt;
begin
  Widest := TextWidth(ControlFace, Text);
  for Index := 0 to FItems.Count - 1 do
    if TextWidth(ControlFace, FItems[Index]) > Widest then
      Widest := TextWidth(ControlFace, FItems[Index]);
  Height := PixelsToLogicalCeiling(TextHeight(ControlFace)) + ComboRoomDown;
  if Height < MinimumComboHeight then
    Height := MinimumComboHeight;
  Result := MakeSize(PixelsToLogicalCeiling(Widest) + Theme.ScrollBarWidth + ComboFieldRoom, Height);
end;

procedure TComboBox.PointerDown(X, Y: LongInt; Button: LongWord);
begin
  if Button <> ButtonLeft then
    Exit;
  if DroppedDown then
    CloseUp
  else
    DropDown;
end;

procedure TComboBox.LooksChanged;
begin
  inherited LooksChanged;
  if FEdit <> nil then
  begin
    FEdit.OwnFont := OwnFont;
    FEdit.OwnColor := OwnColor;
    FEdit.OwnTextColor := OwnTextColor;
  end;
end;

function TComboBox.KeyDown(Code, Character, Modifiers: LongWord): Boolean;
begin
  Result := True;
  if (Code = KeyArrowDown) and ((Modifiers and ModifierAlt) <> 0) then
    DropDown
  else if Code = KeyArrowUp then
    ItemIndex := FItemIndex - 1
  else if Code = KeyArrowDown then
    ItemIndex := FItemIndex + 1
  else
    Result := False;
end;

end.
