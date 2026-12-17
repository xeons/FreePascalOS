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
  The places bar down a file dialog's left side: a column of large
  buttons, each a place's icon with its name under it (Recent,
  Desktop, Documents, Computer, Network: Controls.FileDialogPlaces).
  A click goes there (OnPlaceChosen); the button of the place shown
  stays down (ShowPlace). The bar is a sunken field, the buttons flat
  tool buttons on it, so it reads as one strip of shortcuts.
}
unit Controls.PlacesBar;

{$mode objfpc}
{$H+}

interface

uses
  Drawing.Canvas,
  Controls.Base,
  Controls.ImageList,
  Controls.ToolBar,
  Controls.FileDialogPlaces;

const
  { Logical units. }
  PlacesBarWidth = 84;
  PlacesButtonHeight = 62;
  PlacesIconSize = 32;

type
  TPlaceChosenEvent = procedure(Sender: TControl; const Place: TDialogPlace) of object;

  TPlacesBar = class(TControl)
  private
    FEntries: TPlacesBarEntries;
    FButtons: array of TToolButton;
    FImages: TImageList;
    FOnPlaceChosen: TPlaceChosenEvent;
    procedure ButtonClicked(Sender: TControl);
  protected
    procedure Paint(var Canvas: TCanvas); override;
    procedure Layout; override;
  public
    constructor Create(AParent: TControl); override;
    destructor Destroy; override;
    { The button of Place down, the others up. }
    procedure ShowPlace(const Place: TDialogPlace);
    function ButtonCount: LongInt;
    function Button(Index: LongInt): TToolButton;
    function Entry(Index: LongInt): TPlacesBarEntry;
    property OnPlaceChosen: TPlaceChosenEvent read FOnPlaceChosen write FOnPlaceChosen;
  end;

implementation

uses
  Drawing.Rectangles,
  Windowing.Theme,
  Windowing.Connection,
  Controls.Painting,
  Controls.OutlinedParts,
  Controls.IconTheme;

constructor TPlacesBar.Create(AParent: TControl);
var
  Index: LongInt;
begin
  inherited Create(AParent);
  CanFocus := False;
  FImages := TImageList.Create(PlacesIconSize, PlacesIconSize);
  FEntries := PlacesBarEntries;
  SetLength(FButtons, Length(FEntries));
  for Index := 0 to High(FEntries) do
  begin
    FButtons[Index] := TToolButton.Create(Self);
    FButtons[Index].Images := FImages;
    FButtons[Index].IconSize := PlacesIconSize;
    FButtons[Index].ImageIndex := AddThemeIcon(FImages, FEntries[Index].IconName);
    FButtons[Index].CaptionBelow := True;
    FButtons[Index].Text := FEntries[Index].Caption;
    FButtons[Index].Hint := FEntries[Index].Caption;
    FButtons[Index].Tag := Index;
    FButtons[Index].OnClick := @ButtonClicked;
  end;
end;

destructor TPlacesBar.Destroy;
begin
  inherited Destroy;
  FImages.Free;
end;

procedure TPlacesBar.Layout;
var
  Index: LongInt;
  Width: LongInt;
begin
  inherited Layout;
  Width := Unscaled(RectangleWidth(PixelBounds));
  for Index := 0 to High(FButtons) do
    FButtons[Index].SetBounds(2, 2 + Index * PlacesButtonHeight, Width - 4, PlacesButtonHeight);
end;

procedure TPlacesBar.Paint(var Canvas: TCanvas);
var
  Box: TRectangle;
begin
  Box := MakeRectangle(0, 0, RectangleWidth(PixelBounds), RectangleHeight(PixelBounds));
  if Theme.OutlinedLook then
    DrawFieldBox(Canvas, Box, FaceColor, False, Enabled)
  else
  begin
    FillRectangle(Canvas, Box, FaceColor);
    DrawSunkenBevel(Canvas, Box);
  end;
end;

procedure TPlacesBar.ButtonClicked(Sender: TControl);
begin
  if Assigned(FOnPlaceChosen) then
    FOnPlaceChosen(Self, FEntries[Sender.Tag].Place);
end;

procedure TPlacesBar.ShowPlace(const Place: TDialogPlace);
var
  Index: LongInt;
begin
  for Index := 0 to High(FButtons) do
  begin
    FButtons[Index].IsToggle := True;
    FButtons[Index].Down := SamePlace(FEntries[Index].Place, Place);
  end;
end;

function TPlacesBar.ButtonCount: LongInt;
begin
  Result := Length(FButtons);
end;

function TPlacesBar.Button(Index: LongInt): TToolButton;
begin
  Result := FButtons[Index];
end;

function TPlacesBar.Entry(Index: LongInt): TPlacesBarEntry;
begin
  Result := FEntries[Index];
end;

end.
