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
  Push buttons.

  Pressed with the left button (it looks pressed while the pointer
  stays on it; let go there and it clicks) or with Space while it has
  the focus, or with Alt and its mnemonic ("&OK"). The window's default
  button (Enter) has a dark outline; a button lights up (the theme's
  hot face) while the pointer is over it.

  A flat button (Flat) has no edge until the pointer is over it. A
  split button (Kind ButtonSplit) has an arrow part at its right,
  separated by an etched line, that opens its DropDownMenu below it
  (the rest clicks as usual); a drop-down button (ButtonDropDown) opens
  the menu wherever it is pressed (Space, Enter, its mnemonic and Alt
  with Down do too; Alt with Down also opens a split button's menu).

  In the outlined look (Controls.OutlinedParts) a button is a rounded
  square with a gradient: the default button in the accent's, the
  others neutral with an accent-tinted edge under the pointer; the focus
  shows as the focus ring around it.
}
unit Controls.Buttons;

{$mode objfpc}
{$H+}

interface

uses
  Drawing.Colors,
  Drawing.Rectangles,
  Drawing.Canvas,
  Controls.Base,
  Controls.ImageList,
  Controls.Menus;

type
  { How a button looks: as it is, lit under the pointer, or held down. }
  TButtonLook = (ButtonLookNormal, ButtonLookHot, ButtonLookPressed);
  TButtonKind = (ButtonPush, ButtonSplit, ButtonDropDown);
  { Where a button's picture is: before its text, after it, above or
    below it. }
  TPictureLayout = (PictureBeforeText, PictureAfterText, PictureAboveText, PictureBelowText);

  TButton = class(TControl)
  private
    FHeld: Boolean;
    FPointerInside: Boolean;
    FHot: Boolean;
    FIsDefault: Boolean;
    FFlat: Boolean;
    FKind: TButtonKind;
    FDropDownMenu: TMenuItem;
    FOnDropDownChoose: TMenuItemEvent;
    FStaysDown: Boolean;
    FDown: Boolean;
    FImages: TImageList;
    FImageIndex: LongInt;
    FPictureSize: LongInt;
    FPictureLayout: TPictureLayout;
    FPictureSpacing: LongInt;
    procedure SetDown(Value: Boolean);
    procedure SetImages(Value: TImageList);
    procedure SetImageIndex(Value: LongInt);
    procedure SetPictureLayout(Value: TPictureLayout);
    function HasPicture: Boolean;
    procedure PaintContent(var Canvas: TCanvas; const Box: TRectangle; TextColor: TColor);
    procedure SetIsDefault(Value: Boolean);
    procedure SetFlat(Value: Boolean);
    procedure SetKind(Value: TButtonKind);
    function ArrowPartLeft: LongInt;
    function OnArrowPart(X: LongInt): Boolean;
    function Inside(X, Y: LongInt): Boolean;
    function CurrentLook: TButtonLook;
    procedure PaintOutlined(var Canvas: TCanvas; const Box: TRectangle; Look: TButtonLook);
  protected
    procedure Paint(var Canvas: TCanvas); override;
    procedure PointerEnter; override;
    procedure PointerLeave; override;
    procedure PointerDown(X, Y: LongInt; Button: LongWord); override;
    procedure PointerMove(X, Y: LongInt; Buttons: LongWord); override;
    procedure PointerUp(X, Y: LongInt; Button: LongWord); override;
    function KeyDown(Code, Character, Modifiers: LongWord): Boolean; override;
    procedure EnabledChanged; override;
    function ShowsFocusRing: Boolean; override;
  public
    constructor Create(AParent: TControl); override;
    function MatchesMnemonic(Character: LongWord): Boolean; override;
    procedure ActivateMnemonic(Character: LongWord); override;
    function PreferredSize: TSize; override;
    { Opens DropDownMenu below the button (nothing without one). }
    procedure DropDown;
    { Drawn with the default outline (whether Enter presses it is the
      window's DefaultControl). }
    property IsDefault: Boolean read FIsDefault write SetIsDefault;
    property Flat: Boolean read FFlat write SetFlat;
    property Kind: TButtonKind read FKind write SetKind;
    { The menu a split or drop-down button opens (not owned), and what
      runs when one of its items is chosen (besides the item's own
      OnClick). }
    property DropDownMenu: TMenuItem read FDropDownMenu write FDropDownMenu;
    property OnDropDownChoose: TMenuItemEvent read FOnDropDownChoose write FOnDropDownChoose;
    { A toggle button: each click (or Space) presses it in or lets it
      out (Down), announced as a change (OnChange) besides the click. }
    property StaysDown: Boolean read FStaysDown write FStaysDown;
    { Drawn pressed in (a toggle button that is on). }
    property Down: Boolean read FDown write SetDown;
    { A picture beside its text: Images[ImageIndex] (the list is shared,
      not owned; -1, the default: none), PictureSize logical units square
      (16 unless set), placed by PictureLayout, PictureSpacing from the
      text. }
    property Images: TImageList read FImages write SetImages;
    property ImageIndex: LongInt read FImageIndex write SetImageIndex;
    property PictureSize: LongInt read FPictureSize write FPictureSize;
    property PictureLayout: TPictureLayout read FPictureLayout write SetPictureLayout;
    property PictureSpacing: LongInt read FPictureSpacing write FPictureSpacing;
  end;

{ The pressed or raised look of a button in Box. }
procedure DrawButtonFace(const Canvas: TCanvas; const Box: TRectangle; Pressed, Outlined: Boolean);
{ The same in any of the looks. }
procedure DrawButtonFaceLook(const Canvas: TCanvas; const Box: TRectangle; Look: TButtonLook; Outlined: Boolean);
{ A flat button's look: nothing of its own as it is (what it sits on
  shows), the face with a thin raised edge when hot and a sunken one when
  pressed. }
procedure DrawFlatButtonFace(const Canvas: TCanvas; const Box: TRectangle; Look: TButtonLook);

implementation

uses
  Controls.ControlLooks,
  Abi.SystemCalls,
  Drawing.Bevels,
  Windowing.Theme,
  Windowing.Connection,
  Controls.Keys,
  Controls.Text,
  Controls.Painting,
  Controls.OutlinedParts,
  Controls.Window,
  Controls.LayoutRules;

const
  { Logical units: the arrow part of a split or drop-down button. }
  ArrowPartWidth = 18;

function ButtonFaceColor(Look: TButtonLook): TColor;
begin
  case Look of
    ButtonLookHot: Result := Theme.HotButtonFace;
    ButtonLookPressed: Result := Theme.PressedButtonFace;
  else
    Result := Theme.Face;
  end;
end;

const
  OutlinedStates: array[TButtonLook] of TPartState = (PartStateNormal, PartStateHot, PartStatePressed);

procedure DrawButtonFaceLook(const Canvas: TCanvas; const Box: TRectangle; Look: TButtonLook; Outlined: Boolean);
var
  Inner: TRectangle;
  Outline: LongInt;
begin
  if Theme.OutlinedLook then
  begin
    { Outlined: the default (primary) button in the accent. }
    if Outlined then
      DrawOutlinedButton(Canvas, Box, OutlinedStates[Look], EmphasisPrimary)
    else
      DrawOutlinedButton(Canvas, Box, OutlinedStates[Look], EmphasisPlain);
    Exit;
  end;
  Inner := Box;
  FillRectangle(Canvas, Box, ButtonFaceColor(Look));
  if Outlined then
  begin
    Outline := Theme.DefaultButtonOutline * BevelLine;
    DrawThickOutline(Canvas, Box, Outline, Theme.DarkShadow);
    Inner := InflateRectangle(Box, -Outline);
  end;
  if Look = ButtonLookPressed then
    DrawThickOutline(Canvas, Inner, BevelLine, Theme.Shadow)
  else
    DrawRaisedBevel(Canvas, Inner);
end;

procedure DrawButtonFace(const Canvas: TCanvas; const Box: TRectangle; Pressed, Outlined: Boolean);
begin
  if Pressed then
    DrawButtonFaceLook(Canvas, Box, ButtonLookPressed, Outlined)
  else
    DrawButtonFaceLook(Canvas, Box, ButtonLookNormal, Outlined);
end;

procedure DrawFlatButtonFace(const Canvas: TCanvas; const Box: TRectangle; Look: TButtonLook);
begin
  if Theme.OutlinedLook then
  begin
    DrawOutlinedFlatPart(Canvas, Box, OutlinedStates[Look], False);
    Exit;
  end;
  { As it is, it shows what it sits on. }
  case Look of
    ButtonLookHot:
      begin
        FillRectangle(Canvas, Box, ButtonFaceColor(Look));
        DrawRaisedEdge(Canvas, Box);
      end;
    ButtonLookPressed:
      begin
        FillRectangle(Canvas, Box, ButtonFaceColor(Look));
        DrawSunkenEdge(Canvas, Box);
      end;
  end;
end;

constructor TButton.Create(AParent: TControl);
begin
  inherited Create(AParent);
  CanFocus := True;
  FImageIndex := -1;
  FPictureSize := 16;
  FPictureSpacing := 4;
end;

procedure TButton.SetIsDefault(Value: Boolean);
begin
  FIsDefault := Value;
  Invalidate;
end;

procedure TButton.SetFlat(Value: Boolean);
begin
  FFlat := Value;
  Invalidate;
end;

procedure TButton.SetKind(Value: TButtonKind);
begin
  FKind := Value;
  Invalidate;
end;

function TButton.ArrowPartLeft: LongInt;
begin
  Result := RectangleWidth(PixelBounds) - Scaled(ArrowPartWidth);
end;

function TButton.OnArrowPart(X: LongInt): Boolean;
begin
  Result := (FKind = ButtonDropDown) or ((FKind = ButtonSplit) and (X >= ArrowPartLeft));
end;

function TButton.Inside(X, Y: LongInt): Boolean;
begin
  Result := (X >= 0) and (Y >= 0) and (X < RectangleWidth(PixelBounds)) and (Y < RectangleHeight(PixelBounds));
end;

{ Held with the pointer on it: pressed; under the pointer (and not held
  elsewhere): lit. }
procedure TButton.SetImages(Value: TImageList);
begin
  FImages := Value;
  Invalidate;
  if AutoSize and (Parent <> nil) then
    Parent.RequestLayout;
end;

procedure TButton.SetImageIndex(Value: LongInt);
begin
  FImageIndex := Value;
  Invalidate;
  if AutoSize and (Parent <> nil) then
    Parent.RequestLayout;
end;

procedure TButton.SetPictureLayout(Value: TPictureLayout);
begin
  FPictureLayout := Value;
  Invalidate;
end;

function TButton.HasPicture: Boolean;
begin
  Result := (FImages <> nil) and FImages.ValidIndex(FImageIndex);
end;

{ The picture and the text, together in the middle of Box. }
procedure TButton.PaintContent(var Canvas: TCanvas; const Box: TRectangle; TextColor: TColor);
var
  Picture: LongInt;
  Spacing: LongInt;
  TextWide: LongInt;
  TextHigh: LongInt;
  Left: LongInt;
  Top: LongInt;
  PictureBox: TRectangle;
  TextBox: TRectangle;
  State: TImageDrawState;
begin
  Picture := Scaled(FPictureSize);
  Spacing := Scaled(FPictureSpacing);
  TextWide := MnemonicTextWidth(ControlFace, Text);
  TextHigh := TextHeight(ControlFace);
  if Text = '' then
    Spacing := 0;
  if FPictureLayout in [PictureBeforeText, PictureAfterText] then
  begin
    Left := Box.Left + (RectangleWidth(Box) - Picture - Spacing - TextWide) div 2;
    Top := Box.Top + (RectangleHeight(Box) - Picture) div 2;
    if FPictureLayout = PictureBeforeText then
    begin
      PictureBox := MakeRectangle(Left, Top, Picture, Picture);
      TextBox := MakeRectangle(Left + Picture + Spacing, Box.Top, TextWide + 1, RectangleHeight(Box));
    end
    else
    begin
      TextBox := MakeRectangle(Left, Box.Top, TextWide + 1, RectangleHeight(Box));
      PictureBox := MakeRectangle(Left + TextWide + Spacing, Top, Picture, Picture);
    end;
  end
  else
  begin
    Top := Box.Top + (RectangleHeight(Box) - Picture - Spacing - TextHigh) div 2;
    Left := Box.Left + (RectangleWidth(Box) - Picture) div 2;
    if FPictureLayout = PictureAboveText then
    begin
      PictureBox := MakeRectangle(Left, Top, Picture, Picture);
      TextBox := MakeRectangle(Box.Left, Top + Picture + Spacing, RectangleWidth(Box), TextHigh);
    end
    else
    begin
      TextBox := MakeRectangle(Box.Left, Top, RectangleWidth(Box), TextHigh);
      PictureBox := MakeRectangle(Left, Top + TextHigh + Spacing, Picture, Picture);
    end;
  end;
  State := ImageDrawNormal;
  if not Enabled then
    State := ImageDrawDisabled;
  FImages.DrawInBox(Canvas, FImageIndex, PictureBox, State);
  if Text = '' then
    Exit;
  if Enabled then
    DrawStyledCaptionInBox(Canvas, ControlFace, OwnFont.Styles, ReadingText(Text), TextBox, AlignTextCenter, TextColor)
  else
    DrawDisabledMnemonicText(Canvas, ControlFace, Text, TextBox.Left + (RectangleWidth(TextBox) - TextWide) div 2,
      TextBox.Top + (RectangleHeight(TextBox) - TextHigh) div 2);
end;

procedure TButton.SetDown(Value: Boolean);
begin
  if FDown = Value then
    Exit;
  FDown := Value;
  Invalidate;
  Changed;
end;

function TButton.CurrentLook: TButtonLook;
begin
  Result := ButtonLookNormal;
  if FDown then
    Result := ButtonLookPressed
  else if FHeld then
  begin
    if FPointerInside then
      Result := ButtonLookPressed;
  end
  else if FHot and Enabled then
    Result := ButtonLookHot;
end;

procedure TButton.Paint(var Canvas: TCanvas);
var
  Box: TRectangle;
  TextBox: TRectangle;
  ArrowBox: TRectangle;
  Look: TButtonLook;
  Shift: LongInt;
  ArrowColor: TColor;
  TextColor: TColor;
begin
  Box := MakeRectangle(0, 0, RectangleWidth(PixelBounds), RectangleHeight(PixelBounds));
  Look := CurrentLook;
  if Theme.OutlinedLook then
    PaintOutlined(Canvas, Box, Look)
  else if FFlat then
    DrawFlatButtonFace(Canvas, Box, Look)
  else
    DrawButtonFaceLook(Canvas, Box, Look, FIsDefault or Focused);
  TextColor := Theme.FaceText;
  if Theme.OutlinedLook and FIsDefault and not FFlat then
    TextColor := Theme.AccentText;
  Shift := 0;
  if Look = ButtonLookPressed then
    Shift := 1;
  TextBox := OffsetRectangle(InflateRectangle(Box, -Scaled(4)), Shift, Shift);
  if FKind <> ButtonPush then
  begin
    { The arrow part: an etched line (split buttons) and a down arrow. }
    ArrowBox := MakeRectangle(ArrowPartLeft, 0, Scaled(ArrowPartWidth), RectangleHeight(Box));
    if FKind = ButtonSplit then
      DrawEtchedVerticalLine(Canvas, ArrowBox.Left, Scaled(4), RectangleHeight(Box) - Scaled(4));
    ArrowColor := TextColor;
    if not Enabled then
      ArrowColor := Theme.DisabledText;
    DrawArrowGlyph(Canvas, OffsetRectangle(ArrowBox, Shift, Shift), ArrowDown, Scaled(4), ArrowColor);
    TextBox.Right := ArrowBox.Left - Scaled(2);
  end;
  if HasPicture then
    PaintContent(Canvas, TextBox, TextColor)
  else if Enabled then
    DrawStyledCaptionInBox(Canvas, ControlFace, OwnFont.Styles, Text, TextBox, AlignTextCenter, TextColor)
  else
    DrawDisabledMnemonicText(Canvas, ControlFace, Text, TextBox.Left + (RectangleWidth(TextBox) -
      MnemonicTextWidth(ControlFace, Text)) div 2, TextBox.Top + (RectangleHeight(TextBox) - TextHeight(ControlFace)) div 2);
  { The outlined look's focus is the ring the parent draws. }
  if Focused and not Theme.OutlinedLook then
    DrawFocusFrame(Canvas, InflateRectangle(Box, -Scaled(4)), Theme.FaceText);
end;

procedure TButton.PaintOutlined(var Canvas: TCanvas; const Box: TRectangle; Look: TButtonLook);
var
  State: TPartState;
begin
  State := OutlinedStates[Look];
  if not Enabled then
    State := PartStateDisabled;
  if FFlat then
    DrawOutlinedFlatPart(Canvas, Box, State, False)
  else if FIsDefault then
    DrawOutlinedButton(Canvas, Box, State, EmphasisPrimary)
  else
    DrawOutlinedButton(Canvas, Box, State, EmphasisPlain);
end;

function TButton.ShowsFocusRing: Boolean;
begin
  Result := True;
end;

const
  { The smallest button (a dialog's OK), and the room around its text. }
  MinimumButtonWidth = 75;
  MinimumButtonHeight = 23;
  ButtonTextRoomAcross = 24;
  ButtonTextRoomDown = 8;

function TButton.PreferredSize: TSize;
var
  Width: LongInt;
  Height: LongInt;
begin
  Width := PixelsToLogicalCeiling(MnemonicTextWidth(ControlFace, Text)) + ButtonTextRoomAcross;
  Height := PixelsToLogicalCeiling(TextHeight(ControlFace)) + ButtonTextRoomDown;
  if HasPicture and (FPictureLayout in [PictureBeforeText, PictureAfterText]) then
  begin
    Width := Width + FPictureSize + FPictureSpacing;
    if FPictureSize + ButtonTextRoomDown > Height then
      Height := FPictureSize + ButtonTextRoomDown;
  end
  else if HasPicture then
  begin
    Height := Height + FPictureSize + FPictureSpacing;
    if FPictureSize + ButtonTextRoomAcross > Width then
      Width := FPictureSize + ButtonTextRoomAcross;
  end;
  if FKind <> ButtonPush then
    Width := Width + ArrowPartWidth;
  if Width < MinimumButtonWidth then
    Width := MinimumButtonWidth;
  if Height < MinimumButtonHeight then
    Height := MinimumButtonHeight;
  Result := MakeSize(Width, Height);
end;

procedure TButton.DropDown;
var
  Window: TControlWindow;
begin
  if (FDropDownMenu = nil) or (Host = nil) or not (Host.OwnerWindow is TControlWindow) then
    Exit;
  Window := TControlWindow(Host.OwnerWindow);
  ShowPopupMenu(Window, FDropDownMenu, Window.ScreenLeft + Unscaled(PixelBounds.Left),
    Window.ScreenTop + Unscaled(PixelBounds.Bottom), FOnDropDownChoose);
end;

procedure TButton.PointerEnter;
begin
  FHot := True;
  Invalidate;
end;

procedure TButton.PointerLeave;
begin
  FHot := False;
  Invalidate;
end;

procedure TButton.EnabledChanged;
begin
  inherited EnabledChanged;
  FHeld := False;
  Invalidate;
end;

procedure TButton.PointerDown(X, Y: LongInt; Button: LongWord);
begin
  if Button <> ButtonLeft then
    Exit;
  if OnArrowPart(X) then
  begin
    { The menu opens at once; the button does not stay held. }
    DropDown;
    Exit;
  end;
  FHeld := True;
  FPointerInside := True;
  Invalidate;
end;

procedure TButton.PointerMove(X, Y: LongInt; Buttons: LongWord);
var
  IsInside: Boolean;
begin
  if not FHeld then
    Exit;
  IsInside := Inside(X, Y);
  if IsInside <> FPointerInside then
  begin
    FPointerInside := IsInside;
    Invalidate;
  end;
end;

procedure TButton.PointerUp(X, Y: LongInt; Button: LongWord);
begin
  if (Button <> ButtonLeft) or not FHeld then
    Exit;
  FHeld := False;
  Invalidate;
  if not Inside(X, Y) then
    Exit;
  if FStaysDown then
    Down := not FDown;
  Click;
end;

function TButton.MatchesMnemonic(Character: LongWord): Boolean;
begin
  Result := TextMatchesMnemonic(Character);
end;

procedure TButton.ActivateMnemonic(Character: LongWord);
begin
  if FKind = ButtonDropDown then
    DropDown
  else
  begin
    if FStaysDown then
      Down := not FDown;
    Click;
  end;
end;

function TButton.KeyDown(Code, Character, Modifiers: LongWord): Boolean;
begin
  if (FKind <> ButtonPush) and (Code = KeyArrowDown) and ((Modifiers and ModifierAlt) <> 0) then
  begin
    DropDown;
    Exit(True);
  end;
  Result := (Code = KeySpace) or IsEnterKey(Code);
  if not Result then
    Exit;
  if FKind = ButtonDropDown then
    DropDown
  else
    Click;
end;

end.
