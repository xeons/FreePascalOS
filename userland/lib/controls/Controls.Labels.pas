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
  Labels: a line of text, aligned within the label, on the face colour.

  A label's mnemonic ("&Name:") focuses the control made after it that
  takes the focus: the edit box it names. A label of other text (a
  message) is shown as it is, ampersands and all: ShowsMnemonic False.

  With WordWrap the text breaks into rows at spaces where it would pass
  the label's width (Controls.TextLayout), from the top, rather than
  being cut off; WrappedHeight says how tall that is at a width, for a
  layout that gives the label the room (shown as it is, without a
  mnemonic's line): a parent with ReflowsWrappedChildren gives it that
  height and moves what is below it down.
}
unit Controls.Labels;

{$mode objfpc}
{$H+}

interface

uses
  Drawing.Canvas,
  Controls.Base,
  Controls.Text;

type
  TLabel = class(TControl)
  private
    FAlignment: THorizontalAlignment;
    FShowsMnemonic: Boolean;
    FWordWrap: Boolean;
    procedure SetWordWrap(Value: Boolean);
    procedure PaintWrapped(var Canvas: TCanvas);
    procedure SetAlignment(Value: THorizontalAlignment);
    procedure SetShowsMnemonic(Value: Boolean);
  protected
    procedure Paint(var Canvas: TCanvas); override;
    procedure TextChanged; override;
  public
    constructor Create(AParent: TControl); override;
    function MatchesMnemonic(Character: LongWord): Boolean; override;
    { With WordWrap: WrappedHeight (a parent that reflows its wrapped
      children gives it that). }
    function HeightForWidth(Width: LongInt): LongInt; override;
    procedure ActivateMnemonic(Character: LongWord); override;
    function PreferredSize: TSize; override;
    property Alignment: THorizontalAlignment read FAlignment write SetAlignment;
    { True (the default): an ampersand in the text marks the mnemonic. }
    property ShowsMnemonic: Boolean read FShowsMnemonic write SetShowsMnemonic;
    { Breaks the text into rows that fit the width (False: one line). }
    property WordWrap: Boolean read FWordWrap write SetWordWrap;
    { Logical units: how tall the text is wrapped at Width (logical
      units), a row's height at least. }
    function WrappedHeight(Width: LongInt): LongInt;
  end;

implementation

uses
  Controls.ControlLooks,
  Drawing.Rectangles,
  Windowing.Theme,
  Windowing.Connection,
  Drawing.Colors,
  Controls.LayoutRules,
  Controls.TextLayout;

constructor TLabel.Create(AParent: TControl);
begin
  inherited Create(AParent);
  FShowsMnemonic := True;
end;

procedure TLabel.SetShowsMnemonic(Value: Boolean);
begin
  FShowsMnemonic := Value;
  Invalidate;
end;

procedure TLabel.SetWordWrap(Value: Boolean);
begin
  FWordWrap := Value;
  Invalidate;
  if Parent <> nil then
    Parent.RequestLayout;
end;

function TLabel.HeightForWidth(Width: LongInt): LongInt;
begin
  Result := 0;
  { One row fits the height it was made with. }
  if FWordWrap and (RowCountOfLayout(LayOutLine(ControlFace, ReadingText(Text), Scaled(Width))) > 1) then
    Result := WrappedHeight(Width);
end;

{ Wrapped text of another length may take other rows: its parent places
  it (and what is below it) again. }
procedure TLabel.TextChanged;
begin
  inherited TextChanged;
  if FWordWrap and (Parent <> nil) and Parent.ReflowsWrappedChildren then
    Parent.RequestLayout;
end;

function TLabel.WrappedHeight(Width: LongInt): LongInt;
var
  Rows: LongInt;
begin
  Rows := RowCountOfLayout(LayOutLine(ControlFace, ReadingText(Text), Scaled(Width)));
  if Rows < 1 then
    Rows := 1;
  Result := PixelsToLogicalCeiling(Rows * TextHeight(ControlFace)) + 2;
end;

procedure TLabel.PaintWrapped(var Canvas: TCanvas);
var
  Shown: string;
  Lines: TLineLayout;
  Row: LongInt;
  Color: TColor;
  RowWidth: LongInt;
  Left: LongInt;
  Width: LongInt;
begin
  Shown := ReadingText(Text);
  Width := RectangleWidth(PixelBounds);
  Lines := LayOutLine(ControlFace, Shown, Width);
  if Enabled then
    Color := FaceTextColor
  else
    Color := Theme.DisabledText;
  for Row := 0 to RowCountOfLayout(Lines) - 1 do
  begin
    RowWidth := XInRow(Lines, Row, RowEnd(Lines, Row));
    case MirroredAlignment(FAlignment) of
      AlignTextCenter: Left := (Width - RowWidth) div 2;
      AlignTextRight: Left := Width - RowWidth;
    else
      Left := 0;
    end;
    DrawLayoutRange(Canvas, ControlFace, Shown, Lines, Row, Lines.Rows[Row], RowEnd(Lines, Row), Left,
      Row * TextHeight(ControlFace), Color);
  end;
end;

procedure TLabel.SetAlignment(Value: THorizontalAlignment);
begin
  FAlignment := Value;
  Invalidate;
end;

function TLabel.MatchesMnemonic(Character: LongWord): Boolean;
begin
  Result := FShowsMnemonic and TextMatchesMnemonic(Character);
end;

procedure TLabel.ActivateMnemonic(Character: LongWord);
begin
  if Host <> nil then
    Host.FocusControlAfter(Self);
end;

{ The text, and a little room above and below it. }
function TLabel.PreferredSize: TSize;
var
  Width: LongInt;
begin
  if FShowsMnemonic then
    Width := MnemonicTextWidth(ControlFace, Text)
  else
    Width := TextWidth(ControlFace, Text);
  Result := MakeSize(PixelsToLogicalCeiling(Width), PixelsToLogicalCeiling(TextHeight(ControlFace)) + 2);
end;

procedure TLabel.Paint(var Canvas: TCanvas);
var
  Box: TRectangle;
begin
  Box := MakeRectangle(0, 0, RectangleWidth(PixelBounds), RectangleHeight(PixelBounds));
  if FWordWrap then
    PaintWrapped(Canvas)
  else if not FShowsMnemonic and Enabled then
    DrawStyledTextInBox(Canvas, ControlFace, OwnFont.Styles, ReadingText(Text), Box, MirroredAlignment(FAlignment), FaceTextColor)
  else if not FShowsMnemonic then
    DrawDisabledText(Canvas, ControlFace, Text, 0, (RectangleHeight(Box) - TextHeight(ControlFace)) div 2)
  else if Enabled then
    DrawStyledCaptionInBox(Canvas, ControlFace, OwnFont.Styles, ReadingText(Text), Box, MirroredAlignment(FAlignment), FaceTextColor)
  else
    DrawDisabledMnemonicText(Canvas, ControlFace, Text, 0, (RectangleHeight(Box) - TextHeight(ControlFace)) div 2);
end;

end.
