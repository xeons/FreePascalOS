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
  The font dialog: a user picks a family (the proportional DejaVu Sans,
  the bitmap Terminus or the monospaced DejaVu Sans Mono), a size, in
  points, and bold or regular, seeing a sample of the text as it will
  look.

  A TrueType family has every size: the usual point sizes are listed
  (6 to 72), and the size the dialog starts with too if it is not one
  of them. A bitmap family has faces of some pixel sizes only, so each
  listed size is the smallest whole point size (or half, if no whole
  one fits) that picks one of its faces at this display's DPI: a size
  between two would only look like the smaller one. The sample is drawn
  with the very face a program asking for that size gets
  (Windowing.Fonts).

  ChooseFont does it in one call; TFontDialog is there for a program
  that wants more (where the sizes are, say).

  The full dialog (CreateControlFontDialog, ChooseControlFont) chooses
  a whole TControlFont: the theme's families and then every installed
  family by name (Windowing.FontFamilies), the size, bold, and the
  styles italic, underline and strike-out, shown in the sample.
}
unit Controls.FontDialog;

{$mode objfpc}
{$H+}

interface

uses
  Drawing.Canvas,
  Windowing.Fonts,
  Controls.ControlLooks,
  Controls.Base,
  Controls.ListBox,
  Controls.ComboBox,
  Controls.Toggles,
  Controls.CommonDialogs;

type
  { The sample text, in a given size and weight, on a field. }
  TFontPreview = class(TControl)
  private
    FFamily: TFontFamily;
    FPointTenths: LongWord;
    FBold: Boolean;
    FName: string;
    FStyles: TControlFontStyles;
  protected
    procedure Paint(var Canvas: TCanvas); override;
    function MakeNamedFont: TControlFont;
  public
    procedure ShowFont(Family: TFontFamily; PointTenths: LongWord; Bold: Boolean);
    { The same for a family by name ('': Family) with styles. }
    procedure ShowStyledFont(const Name: string; Family: TFontFamily; PointTenths: LongWord; Bold: Boolean;
      Styles: TControlFontStyles);
  end;

  TFontDialog = class(TCommonDialog)
  private
    FSizes: array of LongWord;
    FFamilyBox: TComboBox;
    FSizeList: TListBox;
    FBoldBox: TCheckBox;
    FPreview: TFontPreview;
    FFull: Boolean;
    FItalicBox: TCheckBox;
    FUnderlineBox: TCheckBox;
    FStrikeOutBox: TCheckBox;
    function GetFamilyName: string;
    function GetStyles: TControlFontStyles;
    function GetControlFont: TControlFont;
    procedure BuildStyleControls;
    procedure BuildControls;
    procedure ListSizes;
    procedure ListBitmapSizes;
    procedure ListScalableSizes;
    procedure InsertSize(Size: LongWord);
    procedure ChoiceChanged(Sender: TControl);
    procedure FamilyChanged(Sender: TControl);
    function GetFamily: TFontFamily;
    procedure SetFamily(Value: TFontFamily);
    function GetPointTenths: LongWord;
    procedure SetPointTenths(Value: LongWord);
    function GetBold: Boolean;
    procedure SetBold(Value: Boolean);
  public
    constructor CreateFontDialog(const ATitle: string; InitialPointTenths: LongWord; InitialBold: Boolean;
      InitialFamily: TFontFamily = FontFamilyText);
    { Which family: changing it lists that family's sizes (keeping the
      size chosen as near as they allow). }
    property Family: TFontFamily read GetFamily write SetFamily;
    { The size chosen, in tenths of a point: one of the sizes listed
      (setting another chooses the listed one that looks the same). }
    property PointTenths: LongWord read GetPointTenths write SetPointTenths;
    property Bold: Boolean read GetBold write SetBold;
    property FamilyBox: TComboBox read FFamilyBox;
    property SizeList: TListBox read FSizeList;
    property BoldBox: TCheckBox read FBoldBox;
    property Preview: TFontPreview read FPreview;
    { The full dialog: every installed family, and the styles. }
    constructor CreateControlFontDialog(const ATitle: string; const InitialFont: TControlFont);
    { The family chosen by name ('' for one of the theme's), the styles,
      and all of it as a control's font. }
    property FamilyName: string read GetFamilyName;
    property Styles: TControlFontStyles read GetStyles;
    property ControlFont: TControlFont read GetControlFont;
  end;

{ The text for a size in tenths of a point: "9", "10.5". }
function PointSizeText(PointTenths: LongWord): string;
{ Shows a font dialog starting at PointTenths and Bold; True and the
  choice in them if OK ended it. }
function ChooseFont(var PointTenths: LongWord; var Bold: Boolean): Boolean;
{ The same with a choice of family too. }
function ChooseFontOfFamily(var Family: TFontFamily; var PointTenths: LongWord; var Bold: Boolean): Boolean;
{ The full dialog: any installed family, the size, bold and the styles. }
function ChooseControlFont(var Font: TControlFont): Boolean;

implementation

uses
  SysUtils,
  Drawing.Rectangles,
  Drawing.Bevels,
  Font.Faces,
  Font.Text,
  Windowing.Theme,
  Windowing.Connection,
  Controls.Labels,
  Windowing.FontFamilies,
  Controls.Painting;

const
  { The full dialog: its height, and where the styles go. }
  FullDialogHeight = 278;
  StylesTop = 96;
  ThemeFamilyCount = 3;

const
  SampleText = 'AaBbYyZz 0123';
  DialogWidth = 360;
  DialogHeight = 278;
  FamilyTop = 26;
  FamilyWidth = 200;
  SizeCaptionTop = 56;
  ListTop = 74;
  ListWidth = 100;
  ListHeight = 160;
  RightLeft = 120;
  RightWidth = 232;
  PreviewTop = 118;
  PreviewHeight = 116;
  { A row of style check boxes. }
  StyleRowHeight = 22;
  { Sizes are looked for up to this, in tenths of a point. }
  LargestPointTenths = 2000;
  { The sizes listed for a family with every size, in tenths. }
  ScalableSizes: array[0..17] of LongWord = (60, 70, 80, 90, 100, 110, 120, 140, 160, 180, 200, 220, 240, 260,
    280, 360, 480, 720);

function PointSizeText(PointTenths: LongWord): string;
begin
  Result := IntToStr(PointTenths div 10);
  if PointTenths mod 10 <> 0 then
    Result := Result + '.' + IntToStr(PointTenths mod 10);
end;

{ The pixel size of the face a program gets for PointTenths (known
  without reading the face). }
function FaceSizeFor(Family: TFontFamily; PointTenths: LongWord): LongInt;
begin
  Result := FamilyFaceSize(Family, PointTenths, False);
end;

{ The smallest size in steps of Step tenths that picks the face Height
  pixels high; 0 if none does. (Sizes too small for any face pick the
  smallest one too; they are not that face's size.) }
function SmallestSizeFor(Family: TFontFamily; Height: LongInt; Step: LongWord): LongWord;
var
  Size: LongWord;
begin
  Size := Step;
  while Size <= LargestPointTenths do
  begin
    if (PixelHeightFor(Size, DisplayDpi) >= Height) and (FaceSizeFor(Family, Size) = Height) then
      Exit(Size);
    Size := Size + Step;
  end;
  Result := 0;
end;

{ --- TFontPreview ---------------------------------------------------------- }

procedure TFontPreview.ShowStyledFont(const Name: string; Family: TFontFamily; PointTenths: LongWord; Bold: Boolean;
  Styles: TControlFontStyles);
begin
  FName := Name;
  FStyles := Styles;
  FFamily := Family;
  FPointTenths := PointTenths;
  FBold := Bold;
  Invalidate;
end;

procedure TFontPreview.ShowFont(Family: TFontFamily; PointTenths: LongWord; Bold: Boolean);
begin
  FName := '';
  FStyles := [];
  FFamily := Family;
  FPointTenths := PointTenths;
  FBold := Bold;
  Invalidate;
end;

function TFontPreview.MakeNamedFont: TControlFont;
begin
  Result := MakeControlFont(FFamily, FPointTenths, False, FStyles);
  Result.Name := FName;
end;

procedure TFontPreview.Paint(var Canvas: TCanvas);
var
  Box: TRectangle;
  Inner: TCanvas;
  Face: PFontFace;
  Left: LongInt;
  Top: LongInt;
begin
  Box := MakeRectangle(0, 0, RectangleWidth(PixelBounds), RectangleHeight(PixelBounds));
  FillRectangle(Canvas, Box, Theme.Field);
  DrawSunkenBevel(Canvas, Box);
  if (FName <> '') or (FStyles <> []) then
    Face := ResolveFace(MakeNamedFont, FBold)
  else
    Face := FamilyFontFace(FFamily, FPointTenths, FBold);
  if Face = nil then
    Exit;
  Inner := Canvas;
  NarrowCanvasClip(Inner, InflateRectangle(Box, -2));
  { Centred; a sample wider than the box starts at its left edge, so
    its beginning shows. }
  Left := (RectangleWidth(Box) - MeasureText(Face^, SampleText)) div 2;
  if Left < Scaled(4) then
    Left := Scaled(4);
  Top := (RectangleHeight(Box) - Face^.Height) div 2;
  DrawStyledText(Inner, Face, FStyles, Left, Top, SampleText, Theme.FieldText);
end;

{ --- TFontDialog ----------------------------------------------------------- }

constructor TFontDialog.CreateFontDialog(const ATitle: string; InitialPointTenths: LongWord; InitialBold: Boolean;
  InitialFamily: TFontFamily);
begin
  inherited CreateDialog(ATitle, DialogWidth, DialogHeight);
  BuildControls;
  FFamilyBox.ItemIndex := Ord(InitialFamily);
  ListSizes;
  SetPointTenths(InitialPointTenths);
  SetBold(InitialBold);
  FSizeList.OnChange := @ChoiceChanged;
  FBoldBox.OnChange := @ChoiceChanged;
  FFamilyBox.OnChange := @FamilyChanged;
  ChoiceChanged(nil);
end;

procedure TFontDialog.BuildControls;
var
  Caption: TLabel;
  Shift: LongInt;
begin
  Caption := TLabel.Create(Root);
  Caption.Text := '&Font:';
  Caption.SetBounds(DialogMargin, DialogMargin, FamilyWidth, 16);
  FFamilyBox := TComboBox.Create(Root);
  FFamilyBox.SetBounds(DialogMargin, FamilyTop, FamilyWidth, 22);
  FFamilyBox.Items.Add(Windowing.Fonts.FamilyName(FontFamilyText));
  FFamilyBox.Items.Add(Windowing.Fonts.FamilyName(FontFamilyFixed));
  FFamilyBox.Items.Add(Windowing.Fonts.FamilyName(FontFamilyMono));
  Caption := TLabel.Create(Root);
  Caption.Text := '&Size (points):';
  Caption.SetBounds(DialogMargin, SizeCaptionTop, ListWidth + 8, 16);
  FSizeList := TListBox.Create(Root);
  FSizeList.SetBounds(DialogMargin, ListTop, ListWidth, ListHeight);
  FBoldBox := TCheckBox.Create(Root);
  FBoldBox.Text := '&Bold';
  FBoldBox.SetBounds(RightLeft, ListTop, RightWidth, 20);
  { The full dialog's style boxes take a row more above the sample. }
  if FFull then
    Shift := StyleRowHeight
  else
    Shift := 0;
  Caption := TLabel.Create(Root);
  Caption.Text := 'Sample:';
  Caption.SetBounds(RightLeft, PreviewTop - 18 + Shift, RightWidth, 16);
  FPreview := TFontPreview.Create(Root);
  FPreview.SetBounds(RightLeft, PreviewTop + Shift, RightWidth, PreviewHeight - Shift);
  AddOkAndCancel(DialogWidth, DialogHeight);
end;

{ Size in its place among FSizes (smallest first), unless it is there. }
procedure TFontDialog.InsertSize(Size: LongWord);
var
  Known: LongInt;
begin
  for Known := 0 to High(FSizes) do
    if FSizes[Known] = Size then
      Exit;
  SetLength(FSizes, Length(FSizes) + 1);
  Known := High(FSizes);
  while (Known > 0) and (FSizes[Known - 1] > Size) do
  begin
    FSizes[Known] := FSizes[Known - 1];
    Dec(Known);
  end;
  FSizes[Known] := Size;
end;

procedure TFontDialog.ListSizes;
var
  Index: LongInt;
begin
  FSizes := nil;
  if GetFamilyName <> '' then
    ListScalableSizes
  else if FamilyIsScalable(GetFamily) then
    ListScalableSizes
  else
    ListBitmapSizes;
  FSizeList.Items.Clear;
  for Index := 0 to High(FSizes) do
    FSizeList.Items.Add(PointSizeText(FSizes[Index]));
end;

procedure TFontDialog.ListScalableSizes;
var
  Index: LongInt;
begin
  for Index := 0 to High(ScalableSizes) do
    InsertSize(ScalableSizes[Index]);
end;

procedure TFontDialog.ListBitmapSizes;
var
  Index: LongInt;
  Height: LongInt;
  Size: LongWord;
begin
  { Each regular face's height once, smallest first (the faces may come
    in any order, bold and regular mixed). }
  for Index := 0 to FamilyFaceCount(GetFamily) - 1 do
  begin
    if FamilyFace(GetFamily, Index)^.Bold or FamilyFace(GetFamily, Index)^.Italic then
      Continue;
    Height := FamilyFace(GetFamily, Index)^.Size;
    Size := SmallestSizeFor(GetFamily, Height, 10);
    if Size = 0 then
      Size := SmallestSizeFor(GetFamily, Height, 5);
    if Size <> 0 then
      InsertSize(Size);
  end;
end;

function TFontDialog.GetPointTenths: LongWord;
begin
  if FSizeList.ItemIndex >= 0 then
    Result := FSizes[FSizeList.ItemIndex]
  else
    Result := Theme.TextPoints;
end;

procedure TFontDialog.SetPointTenths(Value: LongWord);
var
  Index: LongInt;
  Wanted: LongInt;
  Nearest: LongInt;
begin
  { Every size is there in a family with every size: listed if it was
    not. }
  if ((GetFamilyName <> '') or FamilyIsScalable(GetFamily)) and (Value > 0) and (Value <= LargestPointTenths) then
  begin
    InsertSize(Value);
    if FSizeList.Items.Count <> Length(FSizes) then
    begin
      FSizeList.Items.Clear;
      for Index := 0 to High(FSizes) do
        FSizeList.Items.Add(PointSizeText(FSizes[Index]));
    end;
    for Index := 0 to High(FSizes) do
      if FSizes[Index] = Value then
        FSizeList.ItemIndex := Index;
    Exit;
  end;
  Wanted := FaceSizeFor(GetFamily, Value);
  for Index := 0 to High(FSizes) do
    if FaceSizeFor(GetFamily, FSizes[Index]) = Wanted then
    begin
      FSizeList.ItemIndex := Index;
      Exit;
    end;
  { No listed size looks the same (another family's size): the nearest. }
  Nearest := -1;
  for Index := 0 to High(FSizes) do
    if (Nearest < 0) or (Abs(LongInt(FSizes[Index]) - LongInt(Value)) <
       Abs(LongInt(FSizes[Nearest]) - LongInt(Value))) then
      Nearest := Index;
  if Nearest >= 0 then
    FSizeList.ItemIndex := Nearest;
end;

function TFontDialog.GetFamilyName: string;
begin
  Result := '';
  if FFull and (FFamilyBox.ItemIndex >= ThemeFamilyCount) then
    Result := FFamilyBox.Items[FFamilyBox.ItemIndex];
end;

function TFontDialog.GetStyles: TControlFontStyles;
begin
  Result := [];
  if not FFull then
    Exit;
  if FItalicBox.Checked then
    Include(Result, FontStyleItalic);
  if FUnderlineBox.Checked then
    Include(Result, FontStyleUnderline);
  if FStrikeOutBox.Checked then
    Include(Result, FontStyleStrikeOut);
end;

function TFontDialog.GetControlFont: TControlFont;
begin
  Result := MakeControlFont(GetFamily, GetPointTenths, GetBold, GetStyles);
  Result.Name := GetFamilyName;
end;

procedure TFontDialog.BuildStyleControls;
begin
  FItalicBox := TCheckBox.Create(Root);
  FItalicBox.Text := '&Italic';
  FItalicBox.SetBounds(RightLeft, ListTop + 22, RightWidth, 20);
  FUnderlineBox := TCheckBox.Create(Root);
  FUnderlineBox.Text := '&Underline';
  FUnderlineBox.SetBounds(RightLeft + RightWidth div 2, ListTop, RightWidth div 2, 20);
  FStrikeOutBox := TCheckBox.Create(Root);
  FStrikeOutBox.Text := 'Stri&ke-out';
  FStrikeOutBox.SetBounds(RightLeft + RightWidth div 2, ListTop + 22, RightWidth div 2, 20);
  FItalicBox.OnChange := @ChoiceChanged;
  FUnderlineBox.OnChange := @ChoiceChanged;
  FStrikeOutBox.OnChange := @ChoiceChanged;
end;

constructor TFontDialog.CreateControlFontDialog(const ATitle: string; const InitialFont: TControlFont);
var
  Names: TStringArray;
  Index: LongInt;
  Tenths: LongWord;
begin
  inherited CreateDialog(ATitle, DialogWidth, FullDialogHeight);
  FFull := True;
  BuildControls;
  BuildStyleControls;
  Names := InstalledFamilyNames;
  for Index := 0 to High(Names) do
    FFamilyBox.Items.Add(Names[Index]);
  FFamilyBox.ItemIndex := Ord(InitialFont.Family);
  if InitialFont.Name <> '' then
    for Index := ThemeFamilyCount to FFamilyBox.Items.Count - 1 do
      if SameText(FFamilyBox.Items[Index], InitialFont.Name) then
        FFamilyBox.ItemIndex := Index;
  ListSizes;
  Tenths := InitialFont.PointTenths;
  if Tenths = 0 then
    Tenths := Theme.TextPoints;
  SetPointTenths(Tenths);
  SetBold(InitialFont.Bold);
  FItalicBox.Checked := FontStyleItalic in InitialFont.Styles;
  FUnderlineBox.Checked := FontStyleUnderline in InitialFont.Styles;
  FStrikeOutBox.Checked := FontStyleStrikeOut in InitialFont.Styles;
  FSizeList.OnChange := @ChoiceChanged;
  FBoldBox.OnChange := @ChoiceChanged;
  FFamilyBox.OnChange := @FamilyChanged;
  ChoiceChanged(nil);
end;

function TFontDialog.GetFamily: TFontFamily;
begin
  if FFamilyBox.ItemIndex = Ord(FontFamilyFixed) then
    Result := FontFamilyFixed
  else if FFamilyBox.ItemIndex = Ord(FontFamilyMono) then
    Result := FontFamilyMono
  else
    Result := FontFamilyText;
end;

procedure TFontDialog.SetFamily(Value: TFontFamily);
begin
  FFamilyBox.ItemIndex := Ord(Value);
end;

procedure TFontDialog.FamilyChanged(Sender: TControl);
var
  Chosen: LongWord;
begin
  Chosen := GetPointTenths;
  ListSizes;
  SetPointTenths(Chosen);
  ChoiceChanged(nil);
end;

function TFontDialog.GetBold: Boolean;
begin
  Result := FBoldBox.Checked;
end;

procedure TFontDialog.SetBold(Value: Boolean);
begin
  FBoldBox.Checked := Value;
end;

procedure TFontDialog.ChoiceChanged(Sender: TControl);
begin
  if FFull then
    FPreview.ShowStyledFont(GetFamilyName, GetFamily, GetPointTenths, GetBold, GetStyles)
  else
    FPreview.ShowFont(GetFamily, GetPointTenths, GetBold);
end;

function ChooseControlFont(var Font: TControlFont): Boolean;
var
  Dialog: TFontDialog;
begin
  Dialog := TFontDialog.CreateControlFontDialog('Font', Font);
  try
    Result := Dialog.Execute;
    if Result then
      Font := Dialog.ControlFont;
  finally
    Dialog.Free;
  end;
end;

function ChooseFontOfFamily(var Family: TFontFamily; var PointTenths: LongWord; var Bold: Boolean): Boolean;
var
  Dialog: TFontDialog;
begin
  Dialog := TFontDialog.CreateFontDialog('Font', PointTenths, Bold, Family);
  try
    Result := Dialog.Execute;
    if Result then
    begin
      Family := Dialog.Family;
      PointTenths := Dialog.PointTenths;
      Bold := Dialog.Bold;
    end;
  finally
    Dialog.Free;
  end;
end;

function ChooseFont(var PointTenths: LongWord; var Bold: Boolean): Boolean;
var
  Family: TFontFamily;
begin
  Family := FontFamilyText;
  Result := ChooseFontOfFamily(Family, PointTenths, Bold);
end;

end.
