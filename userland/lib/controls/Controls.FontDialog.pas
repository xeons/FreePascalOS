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
  The font dialog, laid out as the classic one: the font, its style and
  its size, each a box to type in over a list (typing picks the first
  name that starts so; a size may be any number, halves too), the
  Effects (strike-out, underline, colour), a sample drawn as chosen,
  the script the sample is written in (the ones the family has the
  letters of), and what kind of font it is. OK and Cancel are at the
  top right, with Apply and Help under them when asked for.

  Each family in the list shows its kind: a scalable family (outlines:
  every size exactly) or a bitmap one (faces of some pixel sizes only).
  A scalable family lists the usual point sizes (6 to 72) and the size
  the dialog starts with; a bitmap family lists, for each of its faces,
  the smallest whole (or half) point size that picks it at this
  display's DPI, found without reading any face. The styles are the
  ones the family has: Regular, Bold where it has a bold face, Italic
  and Bold Italic (slanted when it has no italic face of its own,
  unless FontNoSimulations).

  Options (TFontDialogOptions) say what the program wants: the Effects
  group (FontEffects), Apply and Help (FontShowApply, FontShowHelp),
  only fixed-pitch or scalable families (FontFixedPitchOnly,
  FontScalableOnly), nothing chosen at first in the face, style or size
  (FontNoFace, FontNoStyle, FontNoSize: a program showing a selection of
  several fonts), sizes kept between MinimumSize and MaximumSize points
  (FontLimitSize: OK says so in a message box, as for a size that is no
  number), a typed face or style that must be in its list
  (FontForceExists), only Regular and Bold for a program that cannot
  slant its text (FontWeightOnly), the script fixed (FontNoScriptChoice).

  ChooseFont, ChooseFontOfFamily (the theme's three families: the
  interface's text, the bitmap Terminus, DejaVu Sans Mono), ChooseControlFont
  (any installed family, a whole TControlFont) and ChooseFontWith (with
  a colour and options) do it in one call; TFontDialog is there for a
  program that wants more (where the controls are, Apply).
}
unit Controls.FontDialog;

{$mode objfpc}
{$H+}

interface

uses
  Drawing.Colors,
  Drawing.Canvas,
  Drawing.Rectangles,
  Windowing.Windows,
  Windowing.Fonts,
  Controls.ControlLooks,
  Controls.Base,
  Controls.ListBox,
  Controls.EditBox,
  Controls.ComboBox,
  Controls.Toggles,
  Controls.Labels,
  Controls.Panels,
  Controls.CommonDialogs,
  Controls.FontDialogParts;

type
  TFontPreview = Controls.FontDialogParts.TFontPreview;
  TFontScript = Controls.FontDialogParts.TFontScript;

  TFontDialogOption = (FontEffects, FontShowApply, FontShowHelp, FontFixedPitchOnly, FontScalableOnly, FontNoFace,
    FontNoStyle, FontNoSize, FontLimitSize, FontForceExists, FontWeightOnly, FontNoScriptChoice, FontNoSimulations);
  TFontDialogOptions = set of TFontDialogOption;

  { A family the dialog lists: one of the theme's (Name '') or an
    installed one by name. }
  TFontDialogEntry = record
    Caption: string;
    Name: string;
    Family: TFontFamily;
    Scalable: Boolean;
  end;

  TFontDialog = class(TCommonDialog)
  private
    FOptions: TFontDialogOptions;
    FAllFamilies: Boolean;
    FInitial: TControlFont;
    FInitialEntry: LongInt;
    FEntries: array of TFontDialogEntry;
    FSizes: array of LongWord;
    FStyleBold: array of Boolean;
    FStyleItalic: array of Boolean;
    FScriptItems: array of TFontScript;
    FColor: TColor;
    FMinimumSize: LongWord;
    FMaximumSize: LongWord;
    FSyncing: Boolean;
    FFaceEdit: TEditBox;
    FFaceList: TFontFamilyList;
    FStyleEdit: TEditBox;
    FStyleList: TListBox;
    FSizeEdit: TEditBox;
    FSizeList: TListBox;
    FEffectsGroup: TGroupBox;
    FStrikeOutBox: TCheckBox;
    FUnderlineBox: TCheckBox;
    FColorBox: TComboBox;
    FSampleGroup: TGroupBox;
    FPreview: TFontPreview;
    FScriptLabel: TLabel;
    FScriptBox: TComboBox;
    FKindLabel: TLabel;
    procedure Build(const InitialFont: TControlFont; InitialColor: TColor;
      AOptions: TFontDialogOptions; AllFamilies: Boolean);
    procedure BuildControls;
    procedure BuildEffects;
    procedure PlaceButtons;
    function AddCaption(const Text: string; Left, Top, Width: LongInt): TLabel;
    procedure ListFamilies;
    function EntryWanted(const Entry: TFontDialogEntry): Boolean;
    function EntryFont(Index: LongInt): TControlFont;
    function CurrentEntry: LongInt;
    procedure ListStyles;
    procedure ListScripts;
    procedure ListSizes;
    procedure ListBitmapSizes(Family: TFontFamily);
    procedure ListScalableSizes;
    procedure InsertSize(Size: LongWord);
    procedure ShowSizes;
    function SizeAllowed(Size: LongWord): Boolean;
    procedure ChooseStyle(WantBold, WantItalic: Boolean);
    procedure ListColors;
    procedure ColorDrawsItem(Sender: TComboBox; var Canvas: TCanvas; Index: LongInt; const Row: TRectangle;
      State: TListItemDrawStates; InField: Boolean);
    procedure FaceListChanged(Sender: TControl);
    procedure FaceEditChanged(Sender: TControl);
    procedure StyleListChanged(Sender: TControl);
    procedure StyleEditChanged(Sender: TControl);
    procedure SizeListChanged(Sender: TControl);
    procedure BoxKeyDown(Sender: TControl; Code, Character, Modifiers: LongWord; var Handled: Boolean);
    procedure SizeEditChanged(Sender: TControl);
    procedure ColorChanged(Sender: TControl);
    procedure ChoiceChanged(Sender: TControl);
    procedure FamilyChanged;
    procedure ShowKind;
    function TypedSize(out PointTenths: LongWord): Boolean;
    function Complain(const Text: string; Field: TEditBox): Boolean;
    function GetFamily: TFontFamily;
    procedure SetFamily(Value: TFontFamily);
    function GetFamilyName: string;
    function GetPointTenths: LongWord;
    procedure SetPointTenths(Value: LongWord);
    function GetBold: Boolean;
    procedure SetBold(Value: Boolean);
    function GetItalic: Boolean;
    procedure SetItalic(Value: Boolean);
    function GetStyles: TControlFontStyles;
    function GetControlFont: TControlFont;
    function GetScript: TFontScript;
    procedure SetScript(Value: TFontScript);
    procedure SetColor(Value: TColor);
    procedure SetMinimumSize(Value: LongWord);
    procedure SetMaximumSize(Value: LongWord);
  protected
    function Accept: Boolean; override;
  public
    { The theme's three families, regular or bold (a program that cannot
      slant its text). }
    constructor CreateFontDialog(const ATitle: string; InitialPointTenths: LongWord; InitialBold: Boolean;
      InitialFamily: TFontFamily = FontFamilyText);
    { Every installed family, the styles and the Effects. }
    constructor CreateControlFontDialog(const ATitle: string; const InitialFont: TControlFont);
    { Every installed family, with a colour (ThemeColor: Automatic) and
      the options given; AOwner: the window it is for. }
    constructor CreateFontDialogWith(const ATitle: string; const InitialFont: TControlFont; InitialColor: TColor;
      AOptions: TFontDialogOptions; AOwner: TWindow = nil);
    { Which theme family (FontFamilyText for one by name): setting it
      chooses it and lists its styles and sizes. }
    property Family: TFontFamily read GetFamily write SetFamily;
    { The family chosen by name ('' for one of the theme's). }
    property FamilyName: string read GetFamilyName;
    { The size in tenths of a point: the one typed or chosen (setting
      one a bitmap family lacks chooses the listed one that looks the
      same). }
    property PointTenths: LongWord read GetPointTenths write SetPointTenths;
    property Bold: Boolean read GetBold write SetBold;
    property Italic: Boolean read GetItalic write SetItalic;
    { Italic, underline and strike-out. }
    property Styles: TControlFontStyles read GetStyles;
    property ControlFont: TControlFont read GetControlFont;
    { The text's colour (ThemeColor: Automatic). }
    property Color: TColor read FColor write SetColor;
    property Script: TFontScript read GetScript write SetScript;
    property Options: TFontDialogOptions read FOptions;
    { Points, with FontLimitSize (0: no limit that way). }
    property MinimumSize: LongWord read FMinimumSize write SetMinimumSize;
    property MaximumSize: LongWord read FMaximumSize write SetMaximumSize;
    property FaceEdit: TEditBox read FFaceEdit;
    property FaceList: TFontFamilyList read FFaceList;
    property StyleEdit: TEditBox read FStyleEdit;
    property StyleList: TListBox read FStyleList;
    property SizeEdit: TEditBox read FSizeEdit;
    property SizeList: TListBox read FSizeList;
    property EffectsGroup: TGroupBox read FEffectsGroup;
    property StrikeOutBox: TCheckBox read FStrikeOutBox;
    property UnderlineBox: TCheckBox read FUnderlineBox;
    property ColorBox: TComboBox read FColorBox;
    property ScriptBox: TComboBox read FScriptBox;
    property Preview: TFontPreview read FPreview;
  end;

{ The text for a size in tenths of a point: "9", "10.5". }
function PointSizeText(PointTenths: LongWord): string;
{ Shows a font dialog starting at PointTenths and Bold; True and the
  choice in them if OK ended it. }
function ChooseFont(var PointTenths: LongWord; var Bold: Boolean): Boolean;
{ The same with a choice of the theme's family too. }
function ChooseFontOfFamily(var Family: TFontFamily; var PointTenths: LongWord; var Bold: Boolean): Boolean;
{ The full dialog: any installed family, the size, the styles. }
function ChooseControlFont(var Font: TControlFont): Boolean;
{ The full dialog with a colour and options, owned by Owner. }
function ChooseFontWith(var Font: TControlFont; var Color: TColor; Options: TFontDialogOptions;
  Owner: TWindow = nil): Boolean;

implementation

uses
  SysUtils,
  Abi.SystemCalls,
  Font.Faces,
  Font.Text,
  Windowing.Theme,
  Windowing.Connection,
  Windowing.FontFamilies,
  Controls.Text,
  Controls.Keys,
  Controls.OutlinedParts,
  Controls.MessageBoxes;

const
  DialogWidth = 440;
  DialogHeight = 338;
  CaptionTop = DialogMargin;
  EditTop = 26;
  ListTop = 48;
  ListHeight = 120;
  FieldHeight = 22;
  FaceLeft = DialogMargin;
  FaceWidth = 152;
  StyleLeft = 168;
  StyleWidth = 112;
  SizeLeft = 288;
  SizeWidth = 56;
  ButtonLeft = DialogWidth - DialogMargin - DialogButtonWidth;
  ButtonStep = 28;
  LowerTop = 176;
  EffectsHeight = 118;
  SampleHeight = 74;
  ScriptTop = LowerTop + SampleHeight + 4;
  KindTop = 302;
  { Sizes are looked for up to this, in tenths of a point. }
  LargestPointTenths = 2000;
  { The sizes listed for a family with every size, in tenths. }
  ScalableSizes: array[0..17] of LongWord = (60, 70, 80, 90, 100, 110, 120, 140, 160, 180, 200, 220, 240, 260,
    280, 360, 480, 720);
  StyleNames: array[Boolean, Boolean] of string = (('Regular', 'Italic'), ('Bold', 'Bold Italic'));
  ThemeFamilyCount = 3;
  AutomaticColorName = 'Automatic';
  CustomColorName = 'Custom';

function PointSizeText(PointTenths: LongWord): string;
begin
  Result := Controls.FontDialogParts.PointSizeText(PointTenths);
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
    if (PixelHeightFor(Size, DisplayDpi) >= Height) and (FamilyFaceSize(Family, Size, False) = Height) then
      Exit(Size);
    Size := Size + Step;
  end;
  Result := 0;
end;

function StartsWithText(const Text, Start: string): Boolean;
begin
  Result := (Start <> '') and SameText(Copy(Text, 1, Length(Start)), Start);
end;

{ --- Building ------------------------------------------------------------------------------- }

constructor TFontDialog.CreateFontDialog(const ATitle: string; InitialPointTenths: LongWord; InitialBold: Boolean;
  InitialFamily: TFontFamily);
begin
  inherited CreateDialog(ATitle, DialogWidth, DialogHeight);
  Build(MakeControlFont(InitialFamily, InitialPointTenths, InitialBold), ThemeColor, [FontWeightOnly],
    False);
end;

constructor TFontDialog.CreateControlFontDialog(const ATitle: string; const InitialFont: TControlFont);
begin
  inherited CreateDialog(ATitle, DialogWidth, DialogHeight);
  Build(InitialFont, ThemeColor, [FontEffects], True);
end;

constructor TFontDialog.CreateFontDialogWith(const ATitle: string; const InitialFont: TControlFont;
  InitialColor: TColor; AOptions: TFontDialogOptions; AOwner: TWindow);
begin
  inherited CreateDialog(ATitle, DialogWidth, DialogHeight, AOwner);
  Build(InitialFont, InitialColor, AOptions, True);
end;

procedure TFontDialog.Build(const InitialFont: TControlFont; InitialColor: TColor;
  AOptions: TFontDialogOptions; AllFamilies: Boolean);
var
  Index: LongInt;
begin
  FOptions := AOptions;
  FAllFamilies := AllFamilies;
  FInitial := InitialFont;
  if FInitial.PointTenths = 0 then
    FInitial.PointTenths := Theme.TextPoints;
  if FontWeightOnly in FOptions then
    Exclude(FInitial.Styles, FontStyleItalic);
  FColor := InitialColor;
  BuildControls;
  ListFamilies;
  { The family it starts with: the theme's by number, one by name. }
  FInitialEntry := -1;
  for Index := 0 to High(FEntries) do
    if ((FInitial.Name = '') and (FEntries[Index].Name = '') and (FEntries[Index].Family = FInitial.Family)) or
       ((FInitial.Name <> '') and SameText(FEntries[Index].Name, FInitial.Name)) then
    begin
      FInitialEntry := Index;
      Break;
    end;
  FSyncing := True;
  try
    if not (FontNoFace in FOptions) and (FInitialEntry >= 0) then
    begin
      FFaceList.ItemIndex := FInitialEntry;
      FFaceEdit.Text := FFaceList.Items[FInitialEntry];
    end;
  finally
    FSyncing := False;
  end;
  ListStyles;
  ListSizes;
  ListScripts;
  if not (FontNoStyle in FOptions) then
    ChooseStyle(FInitial.Bold, FontStyleItalic in FInitial.Styles);
  if not (FontNoSize in FOptions) then
    SetPointTenths(FInitial.PointTenths);
  FUnderlineBox.Checked := FontStyleUnderline in FInitial.Styles;
  FStrikeOutBox.Checked := FontStyleStrikeOut in FInitial.Styles;
  ListColors;
  FFaceList.OnChange := @FaceListChanged;
  FFaceEdit.OnChange := @FaceEditChanged;
  FStyleList.OnChange := @StyleListChanged;
  FStyleEdit.OnChange := @StyleEditChanged;
  FSizeList.OnChange := @SizeListChanged;
  FSizeEdit.OnChange := @SizeEditChanged;
  FFaceEdit.OnKeyDown := @BoxKeyDown;
  FStyleEdit.OnKeyDown := @BoxKeyDown;
  FSizeEdit.OnKeyDown := @BoxKeyDown;
  FStrikeOutBox.OnChange := @ChoiceChanged;
  FUnderlineBox.OnChange := @ChoiceChanged;
  FColorBox.OnChange := @ColorChanged;
  FScriptBox.OnChange := @ChoiceChanged;
  ShowKind;
  ChoiceChanged(nil);
end;

function TFontDialog.AddCaption(const Text: string; Left, Top, Width: LongInt): TLabel;
begin
  Result := TLabel.Create(Root);
  Result.Text := Text;
  Result.SetBounds(Left, Top, Width, 16);
end;

procedure TFontDialog.BuildControls;
begin
  AddCaption('&Font:', FaceLeft, CaptionTop, FaceWidth);
  FFaceEdit := TEditBox.Create(Root);
  FFaceEdit.SetBounds(FaceLeft, EditTop, FaceWidth, FieldHeight);
  FFaceList := TFontFamilyList.Create(Root);
  FFaceList.SetBounds(FaceLeft, ListTop, FaceWidth, ListHeight);
  AddCaption('Font st&yle:', StyleLeft, CaptionTop, StyleWidth);
  FStyleEdit := TEditBox.Create(Root);
  FStyleEdit.SetBounds(StyleLeft, EditTop, StyleWidth, FieldHeight);
  FStyleList := TListBox.Create(Root);
  FStyleList.SetBounds(StyleLeft, ListTop, StyleWidth, ListHeight);
  AddCaption('&Size:', SizeLeft, CaptionTop, SizeWidth);
  FSizeEdit := TEditBox.Create(Root);
  FSizeEdit.MaximumLength := 6;
  FSizeEdit.SetBounds(SizeLeft, EditTop, SizeWidth, FieldHeight);
  FSizeList := TListBox.Create(Root);
  FSizeList.SetBounds(SizeLeft, ListTop, SizeWidth, ListHeight);
  BuildEffects;
  FSampleGroup := TGroupBox.Create(Root);
  FSampleGroup.Text := 'Sample';
  FSampleGroup.SetBounds(StyleLeft, LowerTop, SizeLeft + SizeWidth - StyleLeft, SampleHeight);
  FPreview := TFontPreview.Create(FSampleGroup);
  FPreview.SetBounds(8, 20, SizeLeft + SizeWidth - StyleLeft - 16, SampleHeight - 28);
  FScriptLabel := AddCaption('Sc&ript:', StyleLeft, ScriptTop, 120);
  FScriptBox := TComboBox.Create(Root);
  FScriptBox.SetBounds(StyleLeft, ScriptTop + 18, SizeLeft + SizeWidth - StyleLeft, FieldHeight);
  FScriptBox.Enabled := not (FontNoScriptChoice in FOptions);
  FKindLabel := AddCaption('', DialogMargin, KindTop, DialogWidth - 2 * DialogMargin);
  FKindLabel.ShowsMnemonic := False;
  FKindLabel.WordWrap := True;
  FKindLabel.SetBounds(DialogMargin, KindTop, DialogWidth - 2 * DialogMargin, 32);
  PlaceButtons;
end;

procedure TFontDialog.BuildEffects;
var
  Caption: TLabel;
begin
  FEffectsGroup := TGroupBox.Create(Root);
  FEffectsGroup.Text := 'Effects';
  FEffectsGroup.SetBounds(FaceLeft, LowerTop, FaceWidth, EffectsHeight);
  FStrikeOutBox := TCheckBox.Create(FEffectsGroup);
  FStrikeOutBox.Text := 'Stri&keout';
  FStrikeOutBox.SetBounds(10, 22, FaceWidth - 20, 20);
  FUnderlineBox := TCheckBox.Create(FEffectsGroup);
  FUnderlineBox.Text := '&Underline';
  FUnderlineBox.SetBounds(10, 44, FaceWidth - 20, 20);
  Caption := TLabel.Create(FEffectsGroup);
  Caption.Text := '&Color:';
  Caption.SetBounds(10, 68, FaceWidth - 20, 16);
  FColorBox := TComboBox.Create(FEffectsGroup);
  FColorBox.SetBounds(10, 86, FaceWidth - 20, FieldHeight);
  FColorBox.OnDrawItem := @ColorDrawsItem;
  FEffectsGroup.Visible := FontEffects in FOptions;
end;

{ OK and Cancel at the top right, as the classic dialog has them, with
  Apply and Help under them. }
procedure TFontDialog.PlaceButtons;
var
  Top: LongInt;
begin
  AddOkAndCancel(DialogWidth, DialogHeight);
  OkButton.SetBounds(ButtonLeft, EditTop, DialogButtonWidth, DialogButtonHeight);
  CancelButton.SetBounds(ButtonLeft, EditTop + ButtonStep, DialogButtonWidth, DialogButtonHeight);
  OkButton.Anchors := [akRight, akTop];
  CancelButton.Anchors := [akRight, akTop];
  Top := EditTop + 2 * ButtonStep;
  if FontShowApply in FOptions then
  begin
    AddApplyButton(ButtonLeft, Top);
    Inc(Top, ButtonStep);
  end;
  if FontShowHelp in FOptions then
    AddHelpButton(ButtonLeft, Top);
end;

{ --- Families ------------------------------------------------------------------------------- }

function TFontDialog.EntryWanted(const Entry: TFontDialogEntry): Boolean;
var
  Font: TControlFont;
begin
  if (FontScalableOnly in FOptions) and not Entry.Scalable then
    Exit(False);
  if FontFixedPitchOnly in FOptions then
  begin
    Font := MakeControlFont(Entry.Family, 100, False);
    Font.Name := Entry.Name;
    if not FaceIsFixedPitch(ResolveFace(Font)) then
      Exit(False);
  end;
  Result := True;
end;

procedure TFontDialog.ListFamilies;
var
  Names: TStringArray;
  Index: LongInt;
  Entry: TFontDialogEntry;
  ThemeFamily: TFontFamily;
begin
  FEntries := nil;
  FFaceList.ClearFamilies;
  for Index := 0 to ThemeFamilyCount - 1 do
  begin
    ThemeFamily := TFontFamily(Index);
    Entry.Caption := Windowing.Fonts.FamilyName(ThemeFamily);
    Entry.Name := '';
    Entry.Family := ThemeFamily;
    Entry.Scalable := FamilyIsScalable(ThemeFamily);
    if not EntryWanted(Entry) then
      Continue;
    SetLength(FEntries, Length(FEntries) + 1);
    FEntries[High(FEntries)] := Entry;
  end;
  if FAllFamilies then
  begin
    Names := InstalledFamilyNames;
    for Index := 0 to High(Names) do
    begin
      Entry.Caption := Names[Index];
      Entry.Name := Names[Index];
      Entry.Family := FontFamilyText;
      Entry.Scalable := NamedFamilyIsScalable(Names[Index]);
      if not EntryWanted(Entry) then
        Continue;
      SetLength(FEntries, Length(FEntries) + 1);
      FEntries[High(FEntries)] := Entry;
    end;
  end;
  for Index := 0 to High(FEntries) do
    FFaceList.AddFamily(FEntries[Index].Caption, FEntries[Index].Scalable);
end;

function TFontDialog.CurrentEntry: LongInt;
begin
  Result := FFaceList.ItemIndex;
  if (Result < 0) and (FFaceEdit.Text = '') then
    Result := FInitialEntry;
end;

function TFontDialog.EntryFont(Index: LongInt): TControlFont;
begin
  if (Index < 0) or (Index > High(FEntries)) then
  begin
    Result := FInitial;
    Result.Styles := [];
    Result.Bold := False;
    Exit;
  end;
  Result := MakeControlFont(FEntries[Index].Family, FInitial.PointTenths, False);
  Result.Name := FEntries[Index].Name;
end;

procedure TFontDialog.ShowKind;
var
  Index: LongInt;
begin
  Index := CurrentEntry;
  if (Index < 0) or (Index > High(FEntries)) then
    FKindLabel.Text := ''
  else if FEntries[Index].Scalable then
    FKindLabel.Text := 'A scalable font: the same smooth outlines at every size, on the screen and on paper.'
  else
    FKindLabel.Text := 'A bitmap font: it comes in the sizes listed; other sizes use the nearest of them.';
end;

{ --- Styles --------------------------------------------------------------------------------- }

procedure TFontDialog.ListStyles;
var
  Font: TControlFont;
  Face: PFontFace;
  HasBold: Boolean;
  HasItalic: Boolean;
  HasBoldItalic: Boolean;
  WasBold: Boolean;
  WasItalic: Boolean;
  HadChoice: Boolean;

  procedure AddStyle(IsBold, IsItalic: Boolean);
  begin
    SetLength(FStyleBold, Length(FStyleBold) + 1);
    SetLength(FStyleItalic, Length(FStyleItalic) + 1);
    FStyleBold[High(FStyleBold)] := IsBold;
    FStyleItalic[High(FStyleItalic)] := IsItalic;
    FStyleList.Items.Add(StyleNames[IsBold, IsItalic]);
  end;

begin
  HadChoice := FStyleList.ItemIndex >= 0;
  WasBold := GetBold;
  WasItalic := GetItalic;
  Font := EntryFont(CurrentEntry);
  { A bold face of its own (bold is never made up); an italic one of
    its own, or the upright one slanted. }
  Face := ResolveFace(Font, True);
  HasBold := (Face <> nil) and Face^.Bold;
  Include(Font.Styles, FontStyleItalic);
  Face := ResolveFace(Font);
  HasItalic := (Face <> nil) and Face^.Italic;
  Face := ResolveFace(Font, True);
  HasBoldItalic := HasBold and (Face <> nil) and Face^.Italic and Face^.Bold;
  if not (FontNoSimulations in FOptions) then
  begin
    HasItalic := True;
    HasBoldItalic := HasBold;
  end;
  if FontWeightOnly in FOptions then
  begin
    HasItalic := False;
    HasBoldItalic := False;
  end;
  FSyncing := True;
  try
    FStyleBold := nil;
    FStyleItalic := nil;
    FStyleList.Items.Clear;
    AddStyle(False, False);
    if HasItalic then
      AddStyle(False, True);
    if HasBold then
      AddStyle(True, False);
    if HasBoldItalic then
      AddStyle(True, True);
  finally
    FSyncing := False;
  end;
  if HadChoice then
    ChooseStyle(WasBold, WasItalic);
end;

{ The style nearest WantBold and WantItalic the family has. }
procedure TFontDialog.ChooseStyle(WantBold, WantItalic: Boolean);
var
  Index: LongInt;
  Best: LongInt;
  Score: LongInt;
  BestScore: LongInt;
begin
  Best := 0;
  BestScore := -1;
  for Index := 0 to High(FStyleBold) do
  begin
    Score := 0;
    if FStyleBold[Index] = WantBold then
      Inc(Score, 2);
    if FStyleItalic[Index] = WantItalic then
      Inc(Score);
    if Score > BestScore then
    begin
      Best := Index;
      BestScore := Score;
    end;
  end;
  if Best >= FStyleList.Items.Count then
    Exit;
  FSyncing := True;
  try
    FStyleList.ItemIndex := Best;
    FStyleEdit.Text := FStyleList.Items[Best];
  finally
    FSyncing := False;
  end;
  ChoiceChanged(nil);
end;

{ --- Sizes ---------------------------------------------------------------------------------- }

function TFontDialog.SizeAllowed(Size: LongWord): Boolean;
begin
  Result := (Size > 0) and (Size <= LargestPointTenths);
  if Result and (FontLimitSize in FOptions) then
    Result := ((FMinimumSize = 0) or (Size >= FMinimumSize * 10)) and
      ((FMaximumSize = 0) or (Size <= FMaximumSize * 10));
end;

{ Size in its place among FSizes (smallest first), unless it is there. }
procedure TFontDialog.InsertSize(Size: LongWord);
var
  Known: LongInt;
begin
  if not SizeAllowed(Size) then
    Exit;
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

procedure TFontDialog.ShowSizes;
var
  Index: LongInt;
begin
  FSyncing := True;
  try
    FSizeList.Items.Clear;
    for Index := 0 to High(FSizes) do
      FSizeList.Items.Add(PointSizeText(FSizes[Index]));
  finally
    FSyncing := False;
  end;
end;

procedure TFontDialog.ListSizes;
var
  Index: LongInt;
  Typed: LongWord;
  HadSize: Boolean;
begin
  HadSize := TypedSize(Typed);
  FSizes := nil;
  Index := CurrentEntry;
  if (Index >= 0) and (Index <= High(FEntries)) and not FEntries[Index].Scalable and (FEntries[Index].Name = '') then
    ListBitmapSizes(FEntries[Index].Family)
  else
    ListScalableSizes;
  ShowSizes;
  if HadSize then
    SetPointTenths(Typed);
end;

procedure TFontDialog.ListScalableSizes;
var
  Index: LongInt;
begin
  for Index := 0 to High(ScalableSizes) do
    InsertSize(ScalableSizes[Index]);
end;

procedure TFontDialog.ListBitmapSizes(Family: TFontFamily);
var
  Index: LongInt;
  Height: LongInt;
  Size: LongWord;
begin
  { Each regular face's height once, smallest first (the faces may come
    in any order, bold and regular mixed). }
  for Index := 0 to FamilyFaceCount(Family) - 1 do
  begin
    if FamilyFace(Family, Index)^.Bold or FamilyFace(Family, Index)^.Italic then
      Continue;
    Height := FamilyFace(Family, Index)^.Size;
    Size := SmallestSizeFor(Family, Height, 10);
    if Size = 0 then
      Size := SmallestSizeFor(Family, Height, 5);
    if Size <> 0 then
      InsertSize(Size);
  end;
end;

function TFontDialog.TypedSize(out PointTenths: LongWord): Boolean;
begin
  Result := ParsePointSize(FSizeEdit.Text, PointTenths);
end;

function TFontDialog.GetPointTenths: LongWord;
begin
  if not TypedSize(Result) or (Result > LargestPointTenths) then
    Result := FInitial.PointTenths;
end;

procedure TFontDialog.SetPointTenths(Value: LongWord);
var
  Index: LongInt;
  Entry: LongInt;
  Wanted: LongInt;
  Chosen: LongInt;
begin
  Chosen := -1;
  for Index := 0 to High(FSizes) do
    if FSizes[Index] = Value then
      Chosen := Index;
  { A bitmap family: the listed size that looks the same, if Value is
    not listed. }
  Entry := CurrentEntry;
  if (Chosen < 0) and (Entry >= 0) and (Entry <= High(FEntries)) and not FEntries[Entry].Scalable and
     (FEntries[Entry].Name = '') then
  begin
    Wanted := FamilyFaceSize(FEntries[Entry].Family, Value, False);
    for Index := 0 to High(FSizes) do
      if (Chosen < 0) and (FamilyFaceSize(FEntries[Entry].Family, FSizes[Index], False) = Wanted) then
        Chosen := Index;
    if Chosen >= 0 then
      Value := FSizes[Chosen];
  end
  else if Chosen < 0 then
  begin
    { Every size is there in a scalable family: listed if it was not. }
    InsertSize(Value);
    ShowSizes;
    for Index := 0 to High(FSizes) do
      if FSizes[Index] = Value then
        Chosen := Index;
  end;
  FSyncing := True;
  try
    FSizeList.ItemIndex := Chosen;
    FSizeEdit.Text := PointSizeText(Value);
  finally
    FSyncing := False;
  end;
  ChoiceChanged(nil);
end;

procedure TFontDialog.SetMinimumSize(Value: LongWord);
begin
  FMinimumSize := Value;
  Include(FOptions, FontLimitSize);
  ListSizes;
end;

procedure TFontDialog.SetMaximumSize(Value: LongWord);
begin
  FMaximumSize := Value;
  Include(FOptions, FontLimitSize);
  ListSizes;
end;

{ --- Scripts and colours -------------------------------------------------------------------- }

procedure TFontDialog.ListScripts;
var
  Scripts: TFontScripts;
  Candidate: TFontScript;
  Was: TFontScript;
  Index: LongInt;
begin
  Was := GetScript;
  Scripts := FaceScripts(ResolveFace(EntryFont(CurrentEntry)));
  FSyncing := True;
  try
    FScriptItems := nil;
    FScriptBox.Items.Clear;
    for Candidate := Low(TFontScript) to High(TFontScript) do
      if Candidate in Scripts then
      begin
        SetLength(FScriptItems, Length(FScriptItems) + 1);
        FScriptItems[High(FScriptItems)] := Candidate;
        FScriptBox.Items.Add(ScriptName(Candidate));
      end;
    FScriptBox.ItemIndex := 0;
    for Index := 0 to High(FScriptItems) do
      if FScriptItems[Index] = Was then
        FScriptBox.ItemIndex := Index;
  finally
    FSyncing := False;
  end;
end;

function TFontDialog.GetScript: TFontScript;
begin
  if (FScriptBox = nil) or (FScriptBox.ItemIndex < 0) or (FScriptBox.ItemIndex > High(FScriptItems)) then
    Result := ScriptWestern
  else
    Result := FScriptItems[FScriptBox.ItemIndex];
end;

procedure TFontDialog.SetScript(Value: TFontScript);
var
  Index: LongInt;
begin
  for Index := 0 to High(FScriptItems) do
    if FScriptItems[Index] = Value then
      FScriptBox.ItemIndex := Index;
end;

{ The sixteen colours, and Automatic or Custom first when the colour is
  one of those. }
procedure TFontDialog.ListColors;
var
  Index: LongInt;
begin
  FSyncing := True;
  try
    FColorBox.Items.Clear;
    if FColor = ThemeColor then
      FColorBox.Items.Add(AutomaticColorName)
    else if FontColorIndex(FColor) < 0 then
      FColorBox.Items.Add(CustomColorName);
    for Index := 0 to FontColorCount - 1 do
      FColorBox.Items.Add(FontColorName(Index));
    if FColorBox.Items.Count > FontColorCount then
      FColorBox.ItemIndex := 0
    else
      FColorBox.ItemIndex := FontColorIndex(FColor);
  finally
    FSyncing := False;
  end;
end;

procedure TFontDialog.SetColor(Value: TColor);
begin
  if Value <> ThemeColor then
    Value := WithAlpha(Value, 255);
  FColor := Value;
  ListColors;
  ChoiceChanged(nil);
end;

procedure TFontDialog.ColorDrawsItem(Sender: TComboBox; var Canvas: TCanvas; Index: LongInt; const Row: TRectangle;
  State: TListItemDrawStates; InField: Boolean);
var
  Swatch: TRectangle;
  TextBox: TRectangle;
  Shown: TColor;
  TextColor: TColor;
  Extra: LongInt;
  Side: LongInt;
begin
  if (Index < 0) or (Index >= Sender.Items.Count) then
    Exit;
  TextColor := Sender.FieldTextColor;
  if ItemDrawSelected in State then
  begin
    DrawItemSelection(Canvas, Row);
    TextColor := SelectedItemTextColor;
  end;
  if not Sender.Enabled then
    TextColor := Theme.DisabledText;
  Extra := Sender.Items.Count - FontColorCount;
  if Index >= Extra then
    Shown := FontColor(Index - Extra)
  else if FColor = ThemeColor then
    Shown := Theme.FieldText
  else
    Shown := FColor;
  Side := RectangleHeight(Row) - Scaled(6);
  Swatch := MakeRectangle(Row.Left + Scaled(4), Row.Top + (RectangleHeight(Row) - Side) div 2, Scaled(22), Side);
  FillRectangle(Canvas, Swatch, Shown);
  DrawRectangleOutline(Canvas, Swatch, Theme.Outline);
  TextBox := Row;
  TextBox.Left := Swatch.Right + Scaled(6);
  DrawTextInBox(Canvas, Sender.ControlFace, Sender.Items[Index], TextBox, AlignTextLeft, TextColor);
  if (ItemDrawFocused in State) and not InField then
    DrawItemFocus(Canvas, Row, TextColor);
end;

{ --- Changes -------------------------------------------------------------------------------- }

procedure TFontDialog.FamilyChanged;
begin
  ListStyles;
  ListSizes;
  ListScripts;
  ShowKind;
  ChoiceChanged(nil);
end;

procedure TFontDialog.FaceListChanged(Sender: TControl);
begin
  if FSyncing then
    Exit;
  FSyncing := True;
  try
    if FFaceList.ItemIndex >= 0 then
      FFaceEdit.Text := FFaceList.Items[FFaceList.ItemIndex];
  finally
    FSyncing := False;
  end;
  FamilyChanged;
end;

{ Typing picks the first family whose name starts with what is typed. }
procedure TFontDialog.FaceEditChanged(Sender: TControl);
var
  Index: LongInt;
  Found: LongInt;
begin
  if FSyncing then
    Exit;
  Found := -1;
  for Index := 0 to FFaceList.Items.Count - 1 do
    if SameText(FFaceList.Items[Index], FFaceEdit.Text) then
    begin
      Found := Index;
      Break;
    end;
  if Found < 0 then
    for Index := 0 to FFaceList.Items.Count - 1 do
      if StartsWithText(FFaceList.Items[Index], FFaceEdit.Text) then
      begin
        Found := Index;
        Break;
      end;
  if Found = FFaceList.ItemIndex then
    Exit;
  FSyncing := True;
  try
    FFaceList.ItemIndex := Found;
  finally
    FSyncing := False;
  end;
  FamilyChanged;
end;

procedure TFontDialog.StyleListChanged(Sender: TControl);
begin
  if FSyncing then
    Exit;
  FSyncing := True;
  try
    if FStyleList.ItemIndex >= 0 then
      FStyleEdit.Text := FStyleList.Items[FStyleList.ItemIndex];
  finally
    FSyncing := False;
  end;
  ChoiceChanged(nil);
end;

procedure TFontDialog.StyleEditChanged(Sender: TControl);
var
  Index: LongInt;
  Found: LongInt;
begin
  if FSyncing then
    Exit;
  Found := -1;
  for Index := 0 to FStyleList.Items.Count - 1 do
    if SameText(FStyleList.Items[Index], FStyleEdit.Text) then
      Found := Index;
  if Found < 0 then
    for Index := FStyleList.Items.Count - 1 downto 0 do
      if StartsWithText(FStyleList.Items[Index], FStyleEdit.Text) then
        Found := Index;
  FSyncing := True;
  try
    FStyleList.ItemIndex := Found;
  finally
    FSyncing := False;
  end;
  ChoiceChanged(nil);
end;

{ Up, Down, Page Up and Page Down in the face, style or size box move
  the choice in the list under it, as in a combo box. }
procedure TFontDialog.BoxKeyDown(Sender: TControl; Code, Character, Modifiers: LongWord; var Handled: Boolean);
const
  PageRows = 8;
var
  List: TListBox;
  Index: LongInt;
begin
  if Sender = FFaceEdit then
    List := FFaceList
  else if Sender = FStyleEdit then
    List := FStyleList
  else
    List := FSizeList;
  if (Modifiers and (ModifierControl or ModifierAlt)) <> 0 then
    Exit;
  Index := List.ItemIndex;
  case Code of
    KeyArrowUp: Dec(Index);
    KeyArrowDown: Inc(Index);
    KeyPageUp: Dec(Index, PageRows);
    KeyPageDown: Inc(Index, PageRows);
  else
    Exit;
  end;
  Handled := True;
  if List.Items.Count = 0 then
    Exit;
  if Index < 0 then
    Index := 0;
  if Index > List.Items.Count - 1 then
    Index := List.Items.Count - 1;
  List.ItemIndex := Index;
  if Sender is TEditBox then
    TEditBox(Sender).SelectAll;
end;

procedure TFontDialog.SizeListChanged(Sender: TControl);
begin
  if FSyncing then
    Exit;
  FSyncing := True;
  try
    if FSizeList.ItemIndex >= 0 then
      FSizeEdit.Text := FSizeList.Items[FSizeList.ItemIndex];
  finally
    FSyncing := False;
  end;
  ChoiceChanged(nil);
end;

procedure TFontDialog.SizeEditChanged(Sender: TControl);
var
  Typed: LongWord;
  Index: LongInt;
  Found: LongInt;
begin
  if FSyncing then
    Exit;
  Found := -1;
  if TypedSize(Typed) then
    for Index := 0 to High(FSizes) do
      if FSizes[Index] = Typed then
        Found := Index;
  FSyncing := True;
  try
    FSizeList.ItemIndex := Found;
  finally
    FSyncing := False;
  end;
  ChoiceChanged(nil);
end;

procedure TFontDialog.ColorChanged(Sender: TControl);
var
  Extra: LongInt;
begin
  if FSyncing or (FColorBox.ItemIndex < 0) then
    Exit;
  Extra := FColorBox.Items.Count - FontColorCount;
  if FColorBox.ItemIndex >= Extra then
    FColor := FontColor(FColorBox.ItemIndex - Extra);
  ChoiceChanged(nil);
end;

procedure TFontDialog.ChoiceChanged(Sender: TControl);
begin
  if FSyncing or (FPreview = nil) then
    Exit;
  FPreview.ShowStyledFont(GetFamilyName, GetFamily, GetPointTenths, GetBold, GetStyles);
  if FontEffects in FOptions then
    FPreview.Color := FColor
  else
    FPreview.Color := ThemeColor;
  FPreview.Sample := ScriptSample(GetScript);
end;

{ --- What was chosen ------------------------------------------------------------------------ }

function TFontDialog.GetFamily: TFontFamily;
var
  Index: LongInt;
begin
  Index := CurrentEntry;
  if (Index >= 0) and (Index <= High(FEntries)) then
    Result := FEntries[Index].Family
  else if Index < 0 then
    Result := FInitial.Family
  else
    Result := FontFamilyText;
end;

procedure TFontDialog.SetFamily(Value: TFontFamily);
var
  Index: LongInt;
begin
  for Index := 0 to High(FEntries) do
    if (FEntries[Index].Name = '') and (FEntries[Index].Family = Value) then
    begin
      FFaceList.ItemIndex := Index;
      Exit;
    end;
end;

function TFontDialog.GetFamilyName: string;
var
  Index: LongInt;
begin
  Index := FFaceList.ItemIndex;
  if (Index >= 0) and (Index <= High(FEntries)) then
    Result := FEntries[Index].Name
  else if Trim(FFaceEdit.Text) <> '' then
    { A name typed that no family has (FontForceExists refuses it). }
    Result := Trim(FFaceEdit.Text)
  else
    Result := FInitial.Name;
end;

function TFontDialog.GetBold: Boolean;
begin
  if (FStyleList.ItemIndex >= 0) and (FStyleList.ItemIndex <= High(FStyleBold)) then
    Result := FStyleBold[FStyleList.ItemIndex]
  else
    Result := FInitial.Bold;
end;

procedure TFontDialog.SetBold(Value: Boolean);
begin
  ChooseStyle(Value, GetItalic);
end;

function TFontDialog.GetItalic: Boolean;
begin
  if (FStyleList.ItemIndex >= 0) and (FStyleList.ItemIndex <= High(FStyleItalic)) then
    Result := FStyleItalic[FStyleList.ItemIndex]
  else
    Result := FontStyleItalic in FInitial.Styles;
end;

procedure TFontDialog.SetItalic(Value: Boolean);
begin
  ChooseStyle(GetBold, Value);
end;

function TFontDialog.GetStyles: TControlFontStyles;
begin
  Result := [];
  if GetItalic then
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

{ --- OK ------------------------------------------------------------------------------------- }

function TFontDialog.Complain(const Text: string; Field: TEditBox): Boolean;
begin
  ShowMessageBox(Title, Text, MessageOk, SignWarning, Self);
  FocusControl(Field);
  Field.SelectAll;
  Result := False;
end;

function TFontDialog.Accept: Boolean;
var
  Typed: LongWord;
  Lowest: LongWord;
  Highest: LongWord;
begin
  if (FontForceExists in FOptions) and (FFaceList.ItemIndex < 0) and
     not ((FontNoFace in FOptions) and (FFaceEdit.Text = '')) then
    Exit(Complain('There is no font with that name.'#10'Choose a font from the list of fonts.', FFaceEdit));
  if (FontForceExists in FOptions) and (FStyleList.ItemIndex < 0) and
     not ((FontNoStyle in FOptions) and (FStyleEdit.Text = '')) then
    Exit(Complain('This font is not available in that style.'#10'Choose a style from the list of styles.',
      FStyleEdit));
  if (FontNoSize in FOptions) and (Trim(FSizeEdit.Text) = '') then
    Exit(True);
  if not TypedSize(Typed) then
    Exit(Complain('Size must be a number.', FSizeEdit));
  if not SizeAllowed(Typed) then
  begin
    Lowest := 1;
    Highest := LargestPointTenths div 10;
    if (FontLimitSize in FOptions) and (FMinimumSize > 0) then
      Lowest := FMinimumSize;
    if (FontLimitSize in FOptions) and (FMaximumSize > 0) then
      Highest := FMaximumSize;
    Exit(Complain('Size must be between ' + IntToStr(Lowest) + ' and ' + IntToStr(Highest) + ' points.', FSizeEdit));
  end;
  Result := True;
end;

{ --- In one call ---------------------------------------------------------------------------- }

function ChooseFontWith(var Font: TControlFont; var Color: TColor; Options: TFontDialogOptions;
  Owner: TWindow): Boolean;
var
  Dialog: TFontDialog;
begin
  Dialog := TFontDialog.CreateFontDialogWith('Font', Font, Color, Options, Owner);
  try
    Result := Dialog.Execute;
    if Result then
    begin
      Font := Dialog.ControlFont;
      Color := Dialog.Color;
    end;
  finally
    Dialog.Free;
  end;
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
