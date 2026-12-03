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
  Check boxes and radio buttons: a box or circle and text after it.

  A check box toggles when clicked (or with Space). A radio button is
  one of the radio buttons that share its parent: checking it unchecks
  the others. Both announce a change (OnChange, NotifyChanged). Alt and
  the mnemonic ("&Remember") focuses one and toggles or checks it.
  In the outlined look the box or circle fills with the accent when
  checked, its outline takes the accent's tint under the pointer, and
  the focus ring goes round the box or circle.
}
unit Controls.Toggles;

{$mode objfpc}
{$H+}

interface

uses
  Drawing.Rectangles,
  Drawing.Canvas,
  Controls.CheckMarks,
  Controls.Base;

type
  TToggle = class(TControl)
  private
    FChecked: Boolean;
    FHot: Boolean;
    FMarkOnRight: Boolean;
    procedure SetChecked(Value: Boolean);
    procedure SetMarkOnRight(Value: Boolean);
  protected
    procedure PointerEnter; override;
    procedure PointerLeave; override;
    function ShowsFocusRing: Boolean; override;
    function FocusRingBounds: TRectangle; override;
    { The box or circle. }
    function MarkBounds: TRectangle;
    property Hot: Boolean read FHot;
    procedure PointerUp(X, Y: LongInt; Button: LongWord); override;
    function KeyDown(Code, Character, Modifiers: LongWord): Boolean; override;
    procedure Toggle; virtual; abstract;
    procedure CheckedChanged; virtual;
    { Where the text goes, and the box or circle. }
    function MarkSize: LongInt;
    procedure PaintText(var Canvas: TCanvas);
  public
    constructor Create(AParent: TControl); override;
    function MatchesMnemonic(Character: LongWord): Boolean; override;
    procedure ActivateMnemonic(Character: LongWord); override;
    function PreferredSize: TSize; override;
    property Checked: Boolean read FChecked write SetChecked;
    { The box or circle after the text, at the right (False unless
      set). }
    property MarkOnRight: Boolean read FMarkOnRight write SetMarkOnRight;
  end;

  { A box ticked or not, or with AllowMixed a third, mixed state (some
    of what it stands for): a click goes from unticked to ticked to
    mixed and round again. }
  TCheckBox = class(TToggle)
  private
    FAllowMixed: Boolean;
    FMixed: Boolean;
    function GetState: TCheckState;
    procedure SetState(Value: TCheckState);
  protected
    procedure Paint(var Canvas: TCanvas); override;
    procedure Toggle; override;
    procedure CheckedChanged; override;
  public
    property AllowMixed: Boolean read FAllowMixed write FAllowMixed;
    { CheckMixed only when AllowMixed or set by the program. }
    property State: TCheckState read GetState write SetState;
  end;

  TRadioButton = class(TToggle)
  private
    procedure PaintOutlinedCircle(var Canvas: TCanvas; const Mark: TRectangle);
  protected
    procedure Paint(var Canvas: TCanvas); override;
    function FocusRingRadius: LongInt; override;
    procedure Toggle; override;
    procedure CheckedChanged; override;
  end;

implementation

uses
  Controls.ControlLooks,
  Abi.SystemCalls,
  Drawing.Colors,
  Drawing.Bevels,
  Drawing.Shapes,
  Drawing.SmoothShapes,
  Windowing.Theme,
  Windowing.Connection,
  Controls.Keys,
  Controls.Text,
  Controls.LayoutRules,
  Controls.Painting,
  Controls.OutlinedParts;

constructor TToggle.Create(AParent: TControl);
begin
  inherited Create(AParent);
  CanFocus := True;
end;

procedure TToggle.SetChecked(Value: Boolean);
begin
  if FChecked = Value then
    Exit;
  FChecked := Value;
  CheckedChanged;
  Invalidate;
  Changed;
end;

procedure TToggle.CheckedChanged;
begin
end;

procedure TToggle.PointerEnter;
begin
  FHot := True;
  if Theme.OutlinedLook then
    Invalidate;
end;

procedure TToggle.PointerLeave;
begin
  FHot := False;
  if Theme.OutlinedLook then
    Invalidate;
end;

function TToggle.ShowsFocusRing: Boolean;
begin
  Result := True;
end;

function TToggle.MarkBounds: TRectangle;
var
  Left: LongInt;
begin
  Left := 0;
  if FMarkOnRight xor RightToLeft then
    Left := RectangleWidth(PixelBounds) - MarkSize;
  Result := MakeRectangle(Left, (RectangleHeight(PixelBounds) - MarkSize) div 2, MarkSize, MarkSize);
end;

procedure TToggle.SetMarkOnRight(Value: Boolean);
begin
  FMarkOnRight := Value;
  Invalidate;
end;

function TToggle.FocusRingBounds: TRectangle;
begin
  Result := MarkBounds;
end;

procedure TToggle.PointerUp(X, Y: LongInt; Button: LongWord);
begin
  if (Button = ButtonLeft) and (X >= 0) and (Y >= 0) and (X < RectangleWidth(PixelBounds)) and
     (Y < RectangleHeight(PixelBounds)) then
  begin
    Toggle;
    Click;
  end;
end;

function TToggle.KeyDown(Code, Character, Modifiers: LongWord): Boolean;
begin
  Result := Code = KeySpace;
  if Result then
  begin
    Toggle;
    Click;
  end;
end;

function TToggle.MatchesMnemonic(Character: LongWord): Boolean;
begin
  Result := TextMatchesMnemonic(Character);
end;

procedure TToggle.ActivateMnemonic(Character: LongWord);
begin
  SetFocus;
  Toggle;
  Click;
end;

function TToggle.MarkSize: LongInt;
begin
  Result := CheckMarkSize;
end;

const
  { Logical units: the box or circle, the gap before the text, the room
    after it (for the focus frame) and above and below. }
  MarkLogicalSize = 13;
  MarkTextGap = 5;
  TextRoomAfter = 4;
  ToggleRoomDown = 4;

function TToggle.PreferredSize: TSize;
var
  Height: LongInt;
begin
  Height := PixelsToLogicalCeiling(TextHeight(ControlFace));
  if Height < MarkLogicalSize then
    Height := MarkLogicalSize;
  Result := MakeSize(MarkLogicalSize + MarkTextGap + PixelsToLogicalCeiling(MnemonicTextWidth(ControlFace, Text)) +
    TextRoomAfter, Height + ToggleRoomDown);
end;

procedure TToggle.PaintText(var Canvas: TCanvas);
var
  Box: TRectangle;
  TextLeft: LongInt;
begin
  TextLeft := MarkSize + Scaled(5);
  Box := MakeRectangle(TextLeft, 0, RectangleWidth(PixelBounds) - TextLeft, RectangleHeight(PixelBounds));
  if FMarkOnRight xor RightToLeft then
  begin
    TextLeft := Scaled(2);
    Box := MakeRectangle(TextLeft, 0, RectangleWidth(PixelBounds) - MarkSize - Scaled(5) - TextLeft,
      RectangleHeight(PixelBounds));
  end;
  if Enabled then
    DrawStyledCaptionInBox(Canvas, ControlFace, OwnFont.Styles, ReadingText(Text), Box, MirroredAlignment(AlignTextLeft), FaceTextColor)
  else
    DrawDisabledMnemonicText(Canvas, ControlFace, Text, Box.Left, (RectangleHeight(Box) - TextHeight(ControlFace)) div 2);
  if Focused and not Theme.OutlinedLook then
    DrawFocusFrame(Canvas, MakeRectangle(TextLeft - Scaled(2), (RectangleHeight(Box) - TextHeight(ControlFace)) div 2 - 1,
      MnemonicTextWidth(ControlFace, Text) + Scaled(4), TextHeight(ControlFace) + 2), FaceTextColor);
end;

procedure TCheckBox.Toggle;
begin
  { Unticked, ticked, mixed (if allowed), unticked again. }
  if FMixed then
    State := CheckUnchecked
  else if Checked and FAllowMixed then
    State := CheckMixed
  else
    Checked := not Checked;
end;

procedure TCheckBox.CheckedChanged;
begin
  FMixed := False;
end;

function TCheckBox.GetState: TCheckState;
begin
  if FMixed then
    Result := CheckMixed
  else if Checked then
    Result := CheckChecked
  else
    Result := CheckUnchecked;
end;

procedure TCheckBox.SetState(Value: TCheckState);
begin
  if Value = GetState then
    Exit;
  if Value = CheckMixed then
  begin
    { Mixed counts as not ticked for Checked. }
    if Checked then
      Checked := False;
    FMixed := True;
    Invalidate;
    Changed;
  end
  else
    Checked := Value = CheckChecked;
end;

procedure TCheckBox.Paint(var Canvas: TCanvas);
begin
  DrawCheckMarkHot(Canvas, MarkBounds, State, Enabled, Hot);
  PaintText(Canvas);
end;

procedure TRadioButton.Toggle;
begin
  Checked := True;
end;

procedure TRadioButton.CheckedChanged;
var
  Index: LongInt;
  Sibling: TControl;
begin
  if not Checked or (Parent = nil) then
    Exit;
  for Index := 0 to Parent.ChildCount - 1 do
  begin
    Sibling := Parent.Children[Index];
    if (Sibling <> Self) and (Sibling is TRadioButton) then
      TRadioButton(Sibling).Checked := False;
  end;
end;

{ The outlined look's circle: an outlined white ring, or the accent
  filled with a dot of its text colour when checked. }
procedure TRadioButton.PaintOutlinedCircle(var Canvas: TCanvas; const Mark: TRectangle);
var
  Edge: TColor;
  Fill: TColor;
  Dot: TColor;
  Size: LongInt;
begin
  Size := RectangleWidth(Mark);
  if not Enabled then
  begin
    Edge := Theme.OutlineDisabled;
    Fill := Theme.DisabledFace;
    Dot := Theme.DisabledText;
  end
  else if Checked then
  begin
    Edge := Theme.AccentPressed;
    if Hot then
      Fill := Theme.AccentHot
    else
      Fill := Theme.Accent;
    Dot := Theme.AccentText;
  end
  else
  begin
    if Hot then
      Edge := Theme.OutlineHot
    else
      Edge := Theme.Outline;
    Fill := Theme.Field;
    Dot := Fill;
  end;
  FillSmoothEllipse(Canvas, Mark, Edge);
  FillSmoothEllipse(Canvas, InflateRectangle(Mark, -OutlineWidth), Fill);
  if Checked then
    FillSmoothEllipse(Canvas, InflateRectangle(Mark, -((Size * 3 + 5) div 10)), Dot);
end;

function TRadioButton.FocusRingRadius: LongInt;
begin
  Result := MarkSize div 2;
end;

procedure TRadioButton.Paint(var Canvas: TCanvas);
var
  Mark: TRectangle;
  Size: LongInt;
begin
  Size := MarkSize;
  Mark := MarkBounds;
  if Theme.OutlinedLook then
  begin
    PaintOutlinedCircle(Canvas, Mark);
    PaintText(Canvas);
    Exit;
  end;
  { Anti-aliased, each ring blended over the one outside it, so the
    circle is round at any size. }
  FillSmoothEllipse(Canvas, Mark, Theme.Shadow);
  FillSmoothEllipse(Canvas, InflateRectangle(Mark, -BevelLine), Theme.DarkShadow);
  FillSmoothEllipse(Canvas, InflateRectangle(Mark, -BevelWidth), Theme.Field);
  if Checked then
    FillSmoothEllipse(Canvas, InflateRectangle(Mark, -(Size div 3)), Theme.FieldText);
  PaintText(Canvas);
end;

end.
