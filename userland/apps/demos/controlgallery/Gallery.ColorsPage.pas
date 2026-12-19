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
}

{
  The Colours and fonts page: the common dialogs' parts on their own,
  for programs that put them in windows of their own. The colour
  dialog's spectrum (hue across, saturation up), its luminance bar and
  the box showing the colour, with a grid of swatches; the font
  dialog's family list (the theme's families and the installed ones)
  and its preview; the page setup dialog's picture of the page (turned
  to landscape by the option) and the print dialog's picture of
  collated copies.

  It prints:

    colour RRGGBB         the colour chosen (spectrum, bar or swatch)
    family NAME           a family chosen in the list
}
unit Gallery.ColorsPage;

{$mode objfpc}
{$H+}

interface

uses
  Drawing.Colors,
  Controls.Base,
  Controls.ColorSpectrum,
  Controls.ColorSwatches,
  Controls.FontDialogParts,
  Controls.PagePreview,
  Controls.CollatePicture,
  Gallery.PageBase;

type
  TColorsPage = class(TGalleryPage)
  private
    FSpectrum: TColorSpectrum;
    FLuminance: TLuminanceBar;
    FSolid: TColorSolidBox;
    FSwatches: TSwatchGrid;
    FFamilies: TFontFamilyList;
    FFamilyNames: array of string;
    FPreview: TFontPreview;
    FPage: TPagePreview;
    FCollate: TCollatePicture;
    procedure BuildColors;
    procedure BuildFonts;
    procedure BuildPrinting;
    procedure ShowColor(Color: TColor);
    procedure SpectrumChanged(Sender: TControl);
    procedure LuminanceChanged(Sender: TControl);
    procedure SwatchChosen(Sender: TControl);
    procedure FamilyChanged(Sender: TControl);
    procedure ShowPage(Landscape: Boolean);
    procedure LandscapeChanged(Sender: TControl);
    procedure CollatedChanged(Sender: TControl);
  protected
    procedure Build; override;
  end;

implementation

uses
  SysUtils,
  Windowing.Fonts,
  Windowing.FontFamilies,
  Configuration.PaperSizes,
  Configuration.PageSetup,
  Controls.Toggles,
  Controls.ColorModels;

const
  BasicColors: array[0..15] of TColor = ($FF000000, $FF800000, $FF008000, $FF808000, $FF000080, $FF800080,
    $FF008080, $FFC0C0C0, $FF808080, $FFFF0000, $FF00FF00, $FFFFFF00, $FF0000FF, $FFFF00FF, $FF00FFFF, $FFFFFFFF);
  ColorsTop = 24;

procedure TColorsPage.Build;
begin
  BuildColors;
  BuildFonts;
  BuildPrinting;
end;

procedure TColorsPage.BuildColors;
var
  Index: LongInt;
begin
  AddCaption(Self, 'Colour parts:', PageMargin, PageMargin, 200);
  FSpectrum := TColorSpectrum.Create(Self);
  FSpectrum.SetBounds(PageMargin, ColorsTop, 170, 120);
  FSpectrum.OnChange := @SpectrumChanged;
  FSpectrum.Hint := 'The colour dialog''s spectrum: hue across, saturation up';
  WatchFocus(FSpectrum, 'spectrum');
  FLuminance := TLuminanceBar.Create(Self);
  FLuminance.SetBounds(182, ColorsTop, 24, 120);
  FLuminance.OnChange := @LuminanceChanged;
  FLuminance.Hint := 'Its luminance bar';
  WatchFocus(FLuminance, 'luminance bar');
  FSolid := TColorSolidBox.Create(Self);
  FSolid.SetBounds(214, ColorsTop, 64, 40);
  FSolid.Hint := 'The colour chosen';
  FSwatches := TSwatchGrid.Create(Self, Length(BasicColors), 4, 214, ColorsTop + 48, 14, 14, 17, 18);
  for Index := 0 to High(BasicColors) do
    FSwatches[Index].Color := BasicColors[Index];
  FSwatches.OnChoose := @SwatchChosen;
  FSpectrum.SetHueAndSaturation(160, 120);
  FLuminance.SetColorAt(160, 120, 120);
  FSolid.Color := HslToRgb(160, 120, 120);
end;

procedure TColorsPage.BuildFonts;
var
  Family: TFontFamily;
  Names: TStringArray;
  Index: LongInt;
begin
  AddCaption(Self, 'Font parts:', PageMargin, 152, 200);
  FFamilies := TFontFamilyList.Create(Self);
  FFamilies.SetBounds(PageMargin, 170, 130, 110);
  for Family := Low(TFontFamily) to High(TFontFamily) do
  begin
    FFamilies.AddFamily(FamilyName(Family), FamilyIsScalable(Family));
    SetLength(FFamilyNames, Length(FFamilyNames) + 1);
    FFamilyNames[High(FFamilyNames)] := '';
  end;
  Names := InstalledFamilyNames;
  for Index := 0 to High(Names) do
  begin
    FFamilies.AddFamily(Names[Index], NamedFamilyIsScalable(Names[Index]));
    SetLength(FFamilyNames, Length(FFamilyNames) + 1);
    FFamilyNames[High(FFamilyNames)] := Names[Index];
  end;
  FFamilies.OnChange := @FamilyChanged;
  FFamilies.Hint := 'The font dialog''s family list';
  WatchFocus(FFamilies, 'family list');
  FPreview := TFontPreview.Create(Self);
  FPreview.SetBounds(144, 170, 134, 110);
  FPreview.Hint := 'The font dialog''s preview';
  FFamilies.ItemIndex := 0;
end;

procedure TColorsPage.BuildPrinting;
begin
  AddCaption(Self, 'Page parts:', 296, PageMargin, 200);
  FPage := TPagePreview.Create(Self);
  FPage.SetBounds(296, ColorsTop, 140, 150);
  FPage.ShowsMargins := True;
  FPage.Hint := 'The page setup dialog''s page, its margins dotted';
  ShowPage(False);
  AddOption(Self, '&Landscape', 444, ColorsTop, False, @LandscapeChanged);
  FCollate := TCollatePicture.Create(Self);
  FCollate.SetBounds(296, 182, 140, 64);
  FCollate.Hint := 'The print dialog''s copies, collated or not';
  AddOption(Self, '&Collated', 444, 182, False, @CollatedChanged);
end;

procedure TColorsPage.ShowColor(Color: TColor);
begin
  FSolid.Color := Color;
  FSwatches.MarkColor(Color);
  Log(Format('colour %.6x', [Color and $FFFFFF]));
end;

procedure TColorsPage.SpectrumChanged(Sender: TControl);
begin
  FLuminance.SetColorAt(FSpectrum.Hue, FSpectrum.Saturation, FLuminance.Luminance);
  ShowColor(HslToRgb(FSpectrum.Hue, FSpectrum.Saturation, FLuminance.Luminance));
end;

procedure TColorsPage.LuminanceChanged(Sender: TControl);
begin
  ShowColor(HslToRgb(FSpectrum.Hue, FSpectrum.Saturation, FLuminance.Luminance));
end;

procedure TColorsPage.SwatchChosen(Sender: TControl);
var
  Hsl: THslColor;
  Color: TColor;
begin
  Color := FSwatches[Sender.Tag].Color;
  Hsl := RgbToHsl(Color);
  FSpectrum.SetHueAndSaturation(Hsl.Hue, Hsl.Saturation);
  FLuminance.SetColorAt(Hsl.Hue, Hsl.Saturation, Hsl.Luminance);
  ShowColor(Color);
end;

procedure TColorsPage.FamilyChanged(Sender: TControl);
var
  Index: LongInt;
begin
  Index := FFamilies.ItemIndex;
  if Index < 0 then
    Exit;
  if Index <= Ord(High(TFontFamily)) then
    FPreview.ShowFont(TFontFamily(Index), 120, False)
  else
    FPreview.ShowStyledFont(FFamilyNames[Index], FontFamilyText, 120, False, []);
  Log('family ' + FFamilies.Items[Index]);
end;

procedure TColorsPage.ShowPage(Landscape: Boolean);
var
  Setup: TPageSetup;
begin
  Setup := DefaultPageSetup(UnitsMillimetres);
  Setup.Landscape := Landscape;
  FPage.ShowPage(PageGeometry(Setup), True, True);
end;

procedure TColorsPage.LandscapeChanged(Sender: TControl);
begin
  ShowPage(TCheckBox(Sender).Checked);
end;

procedure TColorsPage.CollatedChanged(Sender: TControl);
begin
  FCollate.Collated := TCheckBox(Sender).Checked;
end;

end.
