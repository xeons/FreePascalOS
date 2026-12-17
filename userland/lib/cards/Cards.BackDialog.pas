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
  The card back dialog: every back design as a card in a table, the one
  chosen ringed in the accent and named below. A click chooses one, a
  double click chooses it and closes the dialog; the arrow keys go from
  card to card, Enter is OK and Escape Cancel.
}
unit Cards.BackDialog;

{$mode objfpc}
{$H+}

interface

uses
  Windowing.Windows,
  Cards.Backs;

{ Asks for a card back starting with Back; True and the back if OK was
  pressed. }
function ChooseCardBack(Owner: TWindow; var Back: TCardBack): Boolean;

implementation

uses
  Drawing.Rectangles,
  Drawing.Canvas,
  Drawing.SmoothRoundedRectangles,
  Windowing.Theme,
  Windowing.Connection,
  Controls.Base,
  Controls.Keys,
  Controls.Labels,
  Controls.TablePanel,
  Controls.TableArrangement,
  Controls.Dialogs,
  Controls.CommonDialogs,
  Cards.Geometry,
  Cards.Images;

const
  Columns = 3;
  SwatchWidth = 84;
  SwatchHeight = 112;
  NameHeight = 22;
  DialogWidth = Columns * SwatchWidth + 2 * DialogMargin;
  DialogHeight = 2 * SwatchHeight + NameHeight + DialogButtonHeight + 4 * DialogMargin;

type
  TBackDialog = class;

  TBackSwatch = class(TControl)
  private
    FDialog: TBackDialog;
    FBack: TCardBack;
  protected
    procedure Paint(var Canvas: TCanvas); override;
    procedure PointerDown(X, Y: LongInt; Button: LongWord); override;
    procedure DoubleClick(X, Y: LongInt; Button: LongWord); override;
    function KeyDown(Code, Character, Modifiers: LongWord): Boolean; override;
    procedure FocusChanged; override;
  end;

  TBackDialog = class(TCommonDialog)
  private
    FImages: TCardImages;
    FSwatches: array[TCardBack] of TBackSwatch;
    FNameLabel: TLabel;
    FChosen: TCardBack;
    procedure Choose(Back: TCardBack);
  protected
    procedure Showing; override;
  public
    constructor CreateBackDialog(AOwner: TWindow; Back: TCardBack);
    destructor Destroy; override;
  end;

procedure TBackSwatch.Paint(var Canvas: TCanvas);
var
  Width, Height, CardWidth, Left, Top: LongInt;
  Ring: LongInt;
begin
  Width := RectangleWidth(PixelBounds);
  Height := RectangleHeight(PixelBounds);
  Ring := Scaled(3);
  CardWidth := Width - 4 * Ring;
  if CardHeightFor(CardWidth) > Height - 4 * Ring then
    CardWidth := Trunc((Height - 4 * Ring) / CardAspect);
  FDialog.FImages.SetCardWidth(CardWidth);
  Left := (Width - FDialog.FImages.Width) div 2;
  Top := (Height - FDialog.FImages.Height) div 2;
  FDialog.FImages.DrawBack(Canvas, Left, Top, FBack);
  if FDialog.FChosen = FBack then
    FDialog.FImages.DrawMark(Canvas, Left, Top, Theme.Accent, Ring);
  if Focused and not FocusingByPointer then
    DrawSmoothRoundedRectangleOutline(Canvas, MakeRectangle(1, 1, Width - 2, Height - 2), Scaled(6), 1.5,
      Theme.Focus);
end;

procedure TBackSwatch.PointerDown(X, Y: LongInt; Button: LongWord);
begin
  SetFocus;
  FDialog.Choose(FBack);
end;

procedure TBackSwatch.DoubleClick(X, Y: LongInt; Button: LongWord);
begin
  FDialog.Choose(FBack);
  FDialog.EndModal(ResultOk);
end;

procedure TBackSwatch.FocusChanged;
begin
  Invalidate;
end;

function TBackSwatch.KeyDown(Code, Character, Modifiers: LongWord): Boolean;
var
  Index: LongInt;
begin
  Index := Ord(FBack);
  if Code = KeyArrowLeft then
    Dec(Index)
  else if Code = KeyArrowRight then
    Inc(Index)
  else if Code = KeyArrowUp then
    Dec(Index, Columns)
  else if Code = KeyArrowDown then
    Inc(Index, Columns)
  else if Code = KeySpace then
  begin
    FDialog.Choose(FBack);
    Exit(True);
  end
  else
    Exit(False);
  Result := True;
  if (Index < Ord(Low(TCardBack))) or (Index > Ord(High(TCardBack))) then
    Exit;
  FDialog.Choose(TCardBack(Index));
  FDialog.FSwatches[TCardBack(Index)].SetFocus;
end;

constructor TBackDialog.CreateBackDialog(AOwner: TWindow; Back: TCardBack);
var
  Table: TTableLayoutPanel;
  Each: TCardBack;
  Column: LongInt;
begin
  inherited CreateDialog('Card Back', DialogWidth, DialogHeight, AOwner);
  FImages := TCardImages.Create;
  FChosen := Back;
  Table := TTableLayoutPanel.Create(Root);
  Table.SetBounds(DialogMargin, DialogMargin, Columns * SwatchWidth, 2 * SwatchHeight);
  for Column := 1 to Columns do
    Table.AddColumn(TrackPercent, 1);
  Table.AddRow(TrackPercent, 1);
  Table.AddRow(TrackPercent, 1);
  for Each := Low(TCardBack) to High(TCardBack) do
  begin
    FSwatches[Each] := TBackSwatch.Create(Table);
    FSwatches[Each].FDialog := Self;
    FSwatches[Each].FBack := Each;
    FSwatches[Each].Align := AlignClient;
    FSwatches[Each].CanFocus := True;
    FSwatches[Each].StopsAtTab := Each = Back;
    FSwatches[Each].Hint := CardBackNames[Each];
    FSwatches[Each].ShowHint := True;
    Table.SetCell(FSwatches[Each], Ord(Each) mod Columns, Ord(Each) div Columns);
  end;
  FNameLabel := TLabel.Create(Root);
  FNameLabel.SetBounds(DialogMargin, DialogMargin + 2 * SwatchHeight + DialogMargin div 2,
    Columns * SwatchWidth, NameHeight);
  FNameLabel.Text := CardBackNames[Back];
  AddOkAndCancel(DialogWidth, DialogHeight);
end;

destructor TBackDialog.Destroy;
begin
  inherited Destroy;
  FImages.Free;
end;

procedure TBackDialog.Choose(Back: TCardBack);
var
  Each: TCardBack;
begin
  FChosen := Back;
  FNameLabel.Text := CardBackNames[Back];
  for Each := Low(TCardBack) to High(TCardBack) do
  begin
    FSwatches[Each].StopsAtTab := Each = Back;
    FSwatches[Each].Invalidate;
  end;
end;

procedure TBackDialog.Showing;
begin
  FocusControl(FSwatches[FChosen]);
  inherited Showing;
end;

function ChooseCardBack(Owner: TWindow; var Back: TCardBack): Boolean;
var
  Dialog: TBackDialog;
begin
  Dialog := TBackDialog.CreateBackDialog(Owner, Back);
  try
    Result := Dialog.Execute;
    if Result then
      Back := Dialog.FChosen;
  finally
    Dialog.Free;
  end;
end;

end.
