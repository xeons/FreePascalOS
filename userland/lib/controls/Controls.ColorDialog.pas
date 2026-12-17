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
  The colour dialog: a user picks one of 48 basic colours or one of 16
  custom colours, or mixes a colour of their own.

  The left part has the basic colours, the custom colours and "Define
  Custom Colors >>", which widens the dialog to the right with the
  mixing part (Controls.ColorSpectrum): the spectrum of hues and
  saturations with its cross hair, the luminance bar with its arrow,
  the colour as it is now (Color|Solid), boxes for hue, saturation and
  luminance (0 to 239, 240, 240: Controls.ColorModels) and for red,
  green and blue (0 to 255), all kept in step, and "Add to Custom
  Colors", which puts the colour in the custom colour chosen last (the
  first at the start) and moves on to the next one.

  A click on a swatch takes its colour; the arrow keys move between
  swatches; a double click takes it and ends the dialog as OK does.

  Options: ColorFullOpen shows the mixing part from the start,
  ColorPreventFullOpen disables the button that shows it, ColorShowHelp
  adds a Help button (OnHelp), ColorSolidOnly asks for solid colours
  only (every colour on the screen is solid: it changes nothing).

  The custom colours are the program's (Controls.CustomColors): a
  dialog starts with them, and what the user put there is kept when it
  is freed (whichever button ended it), for the program's next dialog
  and its next run. A program with colours of its own sets CustomColors
  and KeepCustomColors False.

  ChooseColor does it in one call; TColorDialog is there for a program
  that wants more (the options, where the swatches are).
}
unit Controls.ColorDialog;

{$mode objfpc}
{$H+}

interface

uses
  Drawing.Colors,
  Windowing.Windows,
  Controls.Base,
  Controls.EditBox,
  Controls.Buttons,
  Controls.ColorModels,
  Controls.ColorSwatches,
  Controls.ColorSpectrum,
  Controls.CustomColors,
  Controls.CommonDialogs;

const
  BasicColorColumns = 8;
  BasicColorRows = 6;
  BasicColorCount = BasicColorColumns * BasicColorRows;

type
  TColorSwatch = Controls.ColorSwatches.TColorSwatch;
  TCustomColors = Controls.CustomColors.TCustomColors;

  TColorDialogOption = (ColorFullOpen, ColorPreventFullOpen, ColorShowHelp, ColorSolidOnly);
  TColorDialogOptions = set of TColorDialogOption;

  { The number boxes of the mixing part. }
  TColorField = (ColorFieldHue, ColorFieldSaturation, ColorFieldLuminance, ColorFieldRed, ColorFieldGreen, ColorFieldBlue);

  TColorDialog = class(TCommonDialog)
  private
    FColor: TColor;
    FHsl: THslColor;
    FUpdating: Boolean;
    FOptions: TColorDialogOptions;
    FExpanded: Boolean;
    FKeepCustomColors: Boolean;
    FStartCustomColors: TCustomColors;
    FBasicGrid: TSwatchGrid;
    FCustomGrid: TSwatchGrid;
    FDefineButton: TButton;
    FMixingControls: array of TControl;
    FSpectrum: TColorSpectrum;
    FLuminanceBar: TLuminanceBar;
    FPreview: TColorSolidBox;
    FFields: array[TColorField] of TEditBox;
    FAddButton: TButton;
    procedure BuildControls;
    procedure BuildSwatches;
    procedure BuildMixingPart;
    procedure AddMixingControl(Control: TControl);
    procedure BuildField(Field: TColorField; const Caption: string; Left, Top: LongInt);
    procedure ShowColor;
    procedure SetColor(Value: TColor);
    procedure SetHsl(const Value: THslColor);
    function FieldValue(Field: TColorField): LongInt;
    procedure BasicSwatchChosen(Sender: TControl);
    procedure CustomSwatchChosen(Sender: TControl);
    procedure SwatchDoubleClicked(Sender: TControl; X, Y: LongInt; Button: LongWord);
    procedure DefineClicked(Sender: TControl);
    procedure AddClicked(Sender: TControl);
    procedure SpectrumChanged(Sender: TControl);
    procedure LuminanceChanged(Sender: TControl);
    procedure FieldChanged(Sender: TControl);
    function GetBasicSwatch(Index: LongInt): TColorSwatch;
    function GetCustomSwatch(Index: LongInt): TColorSwatch;
    function GetCustomColors: TCustomColors;
    procedure SetCustomColors(const Value: TCustomColors);
    procedure SetOptions(Value: TColorDialogOptions);
    function GetField(Field: TColorField): TEditBox;
  protected
    procedure Showing; override;
  public
    constructor CreateColorDialog(const ATitle: string; InitialColor: TColor; AOptions: TColorDialogOptions = [];
      AOwner: TWindow = nil);
    destructor Destroy; override;
    { Widens the dialog to show the mixing part (as Define Custom Colors
      does). }
    procedure Expand;
    { The colour chosen (opaque). }
    property Color: TColor read FColor write SetColor;
    { The same as hue, saturation and luminance. }
    property Hsl: THslColor read FHsl write SetHsl;
    property Options: TColorDialogOptions read FOptions write SetOptions;
    property Expanded: Boolean read FExpanded;
    property CustomColors: TCustomColors read GetCustomColors write SetCustomColors;
    { The custom colours are kept as the program's when the dialog is
      freed (True unless the program says otherwise). }
    property KeepCustomColors: Boolean read FKeepCustomColors write FKeepCustomColors;
    property BasicSwatches[Index: LongInt]: TColorSwatch read GetBasicSwatch;
    property CustomSwatches[Index: LongInt]: TColorSwatch read GetCustomSwatch;
    property DefineButton: TButton read FDefineButton;
    property AddButton: TButton read FAddButton;
    property Spectrum: TColorSpectrum read FSpectrum;
    property LuminanceBar: TLuminanceBar read FLuminanceBar;
    property Preview: TColorSolidBox read FPreview;
    property Fields[Field: TColorField]: TEditBox read GetField;
  end;

{ The basic colour at Index (0 to BasicColorCount - 1). }
function BasicColor(Index: LongInt): TColor;
{ Shows a colour dialog starting at Color; True and the colour chosen
  in Color if OK ended it. }
function ChooseColor(var Color: TColor): Boolean;
{ The same with options and an owner (the mixing part open from the
  start for a program's "edit colours", say). }
function ChooseColorWith(var Color: TColor; Options: TColorDialogOptions; Owner: TWindow): Boolean;

implementation

uses
  SysUtils,
  Windowing.Displays,
  Controls.Dialogs,
  Controls.Labels;

const
  { Row by row, as the classic dialog has them: pastels, strong colours,
    then deeper and darker ones, the last row ending in grey, silver
    and white. Green (00FF00) is index 18. }
  BasicColors: array[0..BasicColorCount - 1] of TColor = (
    $FFFF8080, $FFFFFF80, $FF80FF80, $FF00FF80, $FF80FFFF, $FF0080FF, $FFFF80C0, $FFFF80FF,
    $FFFF0000, $FFFFFF00, $FF80FF00, $FF00FF40, $FF00FFFF, $FF0080C0, $FF8080C0, $FFFF00FF,
    $FF804040, $FFFF8040, $FF00FF00, $FF008080, $FF004080, $FF8080FF, $FF800040, $FFFF0080,
    $FF800000, $FFFF8000, $FF008000, $FF008040, $FF0000FF, $FF0000A0, $FF800080, $FF8000FF,
    $FF400000, $FF804000, $FF004000, $FF004040, $FF000080, $FF000040, $FF400040, $FF400080,
    $FF000000, $FF808000, $FF808040, $FF808080, $FF408080, $FFC0C0C0, $FF404040, $FFFFFFFF);
  FieldHighest: array[TColorField] of LongInt = (HueSteps - 1, HighestSaturation, HighestLuminance,
    HighestChannel, HighestChannel, HighestChannel);

  { Logical units. The left part: }
  SwatchWidth = 24;
  SwatchHeight = 18;
  SwatchStep = 28;
  SwatchStepDown = 22;
  BasicTop = 26;
  CustomCaptionTop = 162;
  CustomTop = 180;
  DefineTop = 228;
  ButtonsTop = 260;
  PartButtonWidth = 70;
  PartButtonGap = 4;
  LeftPartWidth = 236;
  DialogHeight = 291;
  { The mixing part: }
  RightLeft = 244;
  SpectrumWidth = 180;
  SpectrumHeight = 166;
  LuminanceLeft = 430;
  LuminanceWidth = 24;
  PreviewTop = 182;
  PreviewWidth = 64;
  PreviewHeight = 44;
  FieldRowStep = 24;
  FieldLabelWidth = 34;
  FieldEditWidth = 34;
  FieldHeight = 21;
  FullWidth = 464;

function BasicColor(Index: LongInt): TColor;
begin
  Result := BasicColors[Index];
end;

{ --- Building ---------------------------------------------------------------- }

constructor TColorDialog.CreateColorDialog(const ATitle: string; InitialColor: TColor;
  AOptions: TColorDialogOptions; AOwner: TWindow);
begin
  inherited CreateDialog(ATitle, LeftPartWidth, DialogHeight, AOwner);
  FKeepCustomColors := True;
  FStartCustomColors := ProgramCustomColors;
  BuildControls;
  SetCustomColors(FStartCustomColors);
  FCustomGrid.ChosenIndex := 0;
  FHsl := MakeHslColor(0, 0, 0);
  { Different from any colour, so the first SetColor updates everything. }
  FColor := 0;
  SetColor(InitialColor);
  SetOptions(AOptions);
end;

destructor TColorDialog.Destroy;
begin
  if FKeepCustomColors and (FCustomGrid <> nil) then
    KeepProgramCustomColors(GetCustomColors);
  FBasicGrid.Free;
  FCustomGrid.Free;
  inherited Destroy;
end;

procedure TColorDialog.BuildControls;
var
  Left: LongInt;
begin
  BuildSwatches;
  FDefineButton := TButton.Create(Root);
  FDefineButton.Text := '&Define Custom Colors >>';
  FDefineButton.SetBounds(DialogMargin, DefineTop, LeftPartWidth - 2 * DialogMargin, DialogButtonHeight);
  FDefineButton.OnClick := @DefineClicked;
  AddOkAndCancel(LeftPartWidth, DialogHeight);
  { OK, Cancel and Help along the left part's foot: they stay there when
    the dialog widens. }
  Left := DialogMargin;
  OkButton.SetBounds(Left, ButtonsTop, PartButtonWidth, DialogButtonHeight);
  OkButton.Anchors := [akLeft, akTop];
  Inc(Left, PartButtonWidth + PartButtonGap);
  CancelButton.SetBounds(Left, ButtonsTop, PartButtonWidth, DialogButtonHeight);
  CancelButton.Anchors := [akLeft, akTop];
  Inc(Left, PartButtonWidth + PartButtonGap);
  AddHelpButton(Left, ButtonsTop);
  HelpButton.SetBounds(Left, ButtonsTop, PartButtonWidth, DialogButtonHeight);
  HelpButton.Visible := False;
  BuildMixingPart;
end;

procedure TColorDialog.BuildSwatches;
var
  Caption: TLabel;
  Index: LongInt;
begin
  Caption := TLabel.Create(Root);
  Caption.Text := '&Basic colors:';
  Caption.SetBounds(DialogMargin, DialogMargin, 200, 16);
  FBasicGrid := TSwatchGrid.Create(Root, BasicColorCount, BasicColorColumns, DialogMargin, BasicTop, SwatchWidth,
    SwatchHeight, SwatchStep, SwatchStepDown);
  for Index := 0 to BasicColorCount - 1 do
    FBasicGrid[Index].Color := BasicColors[Index];
  FBasicGrid.OnChoose := @BasicSwatchChosen;
  FBasicGrid.OnDoubleClick := @SwatchDoubleClicked;
  Caption := TLabel.Create(Root);
  Caption.Text := '&Custom colors:';
  Caption.SetBounds(DialogMargin, CustomCaptionTop, 200, 16);
  FCustomGrid := TSwatchGrid.Create(Root, CustomColorCount, BasicColorColumns, DialogMargin, CustomTop, SwatchWidth,
    SwatchHeight, SwatchStep, SwatchStepDown);
  FCustomGrid.OnChoose := @CustomSwatchChosen;
  FCustomGrid.OnDoubleClick := @SwatchDoubleClicked;
end;

procedure TColorDialog.AddMixingControl(Control: TControl);
begin
  Control.Visible := False;
  SetLength(FMixingControls, Length(FMixingControls) + 1);
  FMixingControls[High(FMixingControls)] := Control;
end;

procedure TColorDialog.BuildField(Field: TColorField; const Caption: string; Left, Top: LongInt);
var
  Text: TLabel;
begin
  Text := TLabel.Create(Root);
  Text.Text := Caption;
  Text.SetBounds(Left, Top + 3, FieldLabelWidth, 16);
  AddMixingControl(Text);
  FFields[Field] := TEditBox.Create(Root);
  FFields[Field].Tag := Ord(Field);
  FFields[Field].NumbersOnly := True;
  FFields[Field].MaximumLength := 3;
  FFields[Field].SetBounds(Left + FieldLabelWidth, Top, FieldEditWidth, FieldHeight);
  FFields[Field].OnChange := @FieldChanged;
  AddMixingControl(FFields[Field]);
end;

procedure TColorDialog.BuildMixingPart;
const
  Captions: array[TColorField] of string = ('Hu&e:', '&Sat:', '&Lum:', '&Red:', '&Green:', 'Bl&ue:');
var
  Caption: TLabel;
  Field: TColorField;
  Row: LongInt;
  Left: LongInt;
begin
  FSpectrum := TColorSpectrum.Create(Root);
  FSpectrum.SetBounds(RightLeft, DialogMargin, SpectrumWidth, SpectrumHeight);
  FSpectrum.OnChange := @SpectrumChanged;
  AddMixingControl(FSpectrum);
  FLuminanceBar := TLuminanceBar.Create(Root);
  FLuminanceBar.SetBounds(LuminanceLeft, DialogMargin, LuminanceWidth, SpectrumHeight);
  FLuminanceBar.OnChange := @LuminanceChanged;
  AddMixingControl(FLuminanceBar);
  FPreview := TColorSolidBox.Create(Root);
  FPreview.SetBounds(RightLeft, PreviewTop, PreviewWidth, PreviewHeight);
  AddMixingControl(FPreview);
  Caption := TLabel.Create(Root);
  Caption.Text := 'Color|S&olid';
  Caption.SetBounds(RightLeft, PreviewTop + PreviewHeight + 4, PreviewWidth + 8, 16);
  AddMixingControl(Caption);
  for Field := Low(TColorField) to High(TColorField) do
  begin
    Row := Ord(Field) mod 3;
    if Field < ColorFieldRed then
      Left := RightLeft + PreviewWidth + 6
    else
      Left := RightLeft + PreviewWidth + 6 + FieldLabelWidth + FieldEditWidth + 6;
    BuildField(Field, Captions[Field], Left, PreviewTop + Row * FieldRowStep);
  end;
  FAddButton := TButton.Create(Root);
  FAddButton.Text := '&Add to Custom Colors';
  FAddButton.SetBounds(RightLeft, ButtonsTop, FullWidth - RightLeft - DialogMargin, DialogButtonHeight);
  FAddButton.OnClick := @AddClicked;
  AddMixingControl(FAddButton);
end;

{ --- Options and the mixing part --------------------------------------------- }

procedure TColorDialog.SetOptions(Value: TColorDialogOptions);
begin
  FOptions := Value;
  HelpButton.Visible := ColorShowHelp in FOptions;
  FDefineButton.Enabled := not (ColorPreventFullOpen in FOptions) and not FExpanded;
  if (ColorFullOpen in FOptions) and not FExpanded then
    Expand;
end;

procedure TColorDialog.Expand;
var
  Index: LongInt;
  Left, Top: LongInt;
begin
  if FExpanded then
    Exit;
  FExpanded := True;
  SetClientSize(FullWidth, DialogHeight);
  for Index := 0 to High(FMixingControls) do
    FMixingControls[Index].Visible := True;
  FDefineButton.Enabled := False;
  { All of it on the display, the wider dialog too. }
  Left := ScreenLeft;
  Top := ScreenTop;
  KeepOnDisplay(Left, Top, FullWidth, DialogHeight);
  if (Left <> ScreenLeft) or (Top <> ScreenTop) then
    MoveTo(Left, Top);
  if Visible then
    FocusControl(FSpectrum);
end;

procedure TColorDialog.DefineClicked(Sender: TControl);
begin
  Expand;
end;

procedure TColorDialog.Showing;
begin
  if (ColorFullOpen in FOptions) and not FExpanded then
    Expand;
  { The keyboard starts on the colour chosen, if it is a basic one. }
  if FBasicGrid.ChosenIndex >= 0 then
    FocusControl(FBasicGrid[FBasicGrid.ChosenIndex])
  else if FExpanded then
    FocusControl(FSpectrum)
  else
    FocusControl(FBasicGrid[0]);
  inherited Showing;
end;

{ --- The colour -------------------------------------------------------------- }

function TColorDialog.FieldValue(Field: TColorField): LongInt;
begin
  case Field of
    ColorFieldHue: Result := FHsl.Hue;
    ColorFieldSaturation: Result := FHsl.Saturation;
    ColorFieldLuminance: Result := FHsl.Luminance;
    ColorFieldRed: Result := RedOf(FColor);
    ColorFieldGreen: Result := GreenOf(FColor);
  else
    Result := BlueOf(FColor);
  end;
end;

{ Every control from FColor and FHsl; their own change events must not
  set the colour back meanwhile (a half-typed number would). }
procedure TColorDialog.ShowColor;
var
  Field: TColorField;
  NumberText: string;
begin
  FUpdating := True;
  try
    FBasicGrid.MarkColor(FColor);
    FSpectrum.SetHueAndSaturation(FHsl.Hue, FHsl.Saturation);
    FLuminanceBar.SetColorAt(FHsl.Hue, FHsl.Saturation, FHsl.Luminance);
    FPreview.Color := FColor;
    for Field := Low(TColorField) to High(TColorField) do
    begin
      NumberText := IntToStr(FieldValue(Field));
      if FFields[Field].Text <> NumberText then
        FFields[Field].Text := NumberText;
    end;
  finally
    FUpdating := False;
  end;
end;

procedure TColorDialog.SetColor(Value: TColor);
begin
  Value := WithAlpha(Value, 255);
  if Value = FColor then
    Exit;
  FColor := Value;
  FHsl := RgbToHsl(FColor, FHsl.Hue);
  ShowColor;
end;

procedure TColorDialog.SetHsl(const Value: THslColor);
begin
  FHsl := Value;
  FColor := HslColorToRgb(FHsl);
  ShowColor;
end;

procedure TColorDialog.BasicSwatchChosen(Sender: TControl);
begin
  SetColor(FBasicGrid[Sender.Tag].Color);
end;

procedure TColorDialog.CustomSwatchChosen(Sender: TControl);
begin
  SetColor(FCustomGrid[Sender.Tag].Color);
end;

procedure TColorDialog.SwatchDoubleClicked(Sender: TControl; X, Y: LongInt; Button: LongWord);
begin
  if Accept then
    EndModal(ResultOk);
end;

procedure TColorDialog.AddClicked(Sender: TControl);
var
  Slot: LongInt;
begin
  Slot := FCustomGrid.ChosenIndex;
  if Slot < 0 then
    Slot := 0;
  FCustomGrid[Slot].Color := FColor;
  FCustomGrid.ChosenIndex := (Slot + 1) mod CustomColorCount;
end;

procedure TColorDialog.SpectrumChanged(Sender: TControl);
begin
  if not FUpdating then
    SetHsl(MakeHslColor(FSpectrum.Hue, FSpectrum.Saturation, FHsl.Luminance));
end;

procedure TColorDialog.LuminanceChanged(Sender: TControl);
begin
  if not FUpdating then
    SetHsl(MakeHslColor(FHsl.Hue, FHsl.Saturation, FLuminanceBar.Luminance));
end;

procedure TColorDialog.FieldChanged(Sender: TControl);
var
  Field: TColorField;
  Value: LongInt;
begin
  if FUpdating then
    Exit;
  { An empty box or one being typed in stays as it is until it holds a
    number; numbers above the highest count as the highest. }
  if not TryStrToInt(Trim(Sender.Text), Value) or (Value < 0) then
    Exit;
  Field := TColorField(Sender.Tag);
  if Value > FieldHighest[Field] then
    Value := FieldHighest[Field];
  case Field of
    ColorFieldHue: SetHsl(MakeHslColor(Value, FHsl.Saturation, FHsl.Luminance));
    ColorFieldSaturation: SetHsl(MakeHslColor(FHsl.Hue, Value, FHsl.Luminance));
    ColorFieldLuminance: SetHsl(MakeHslColor(FHsl.Hue, FHsl.Saturation, Value));
    ColorFieldRed: SetColor(RgbColor(Value, GreenOf(FColor), BlueOf(FColor)));
    ColorFieldGreen: SetColor(RgbColor(RedOf(FColor), Value, BlueOf(FColor)));
    ColorFieldBlue: SetColor(RgbColor(RedOf(FColor), GreenOf(FColor), Value));
  end;
end;

{ --- Access ------------------------------------------------------------------ }

function TColorDialog.GetBasicSwatch(Index: LongInt): TColorSwatch;
begin
  Result := FBasicGrid[Index];
end;

function TColorDialog.GetCustomSwatch(Index: LongInt): TColorSwatch;
begin
  Result := FCustomGrid[Index];
end;

function TColorDialog.GetField(Field: TColorField): TEditBox;
begin
  Result := FFields[Field];
end;

function TColorDialog.GetCustomColors: TCustomColors;
var
  Index: LongInt;
begin
  for Index := 0 to CustomColorCount - 1 do
    Result[Index] := FCustomGrid[Index].Color;
end;

procedure TColorDialog.SetCustomColors(const Value: TCustomColors);
var
  Index: LongInt;
begin
  for Index := 0 to CustomColorCount - 1 do
    FCustomGrid[Index].Color := WithAlpha(Value[Index], 255);
end;

{ --- In one call --------------------------------------------------------------- }

function ChooseColorWith(var Color: TColor; Options: TColorDialogOptions; Owner: TWindow): Boolean;
var
  Dialog: TColorDialog;
begin
  Dialog := TColorDialog.CreateColorDialog('Colour', Color, Options, Owner);
  try
    Result := Dialog.Execute;
    if Result then
      Color := Dialog.Color;
  finally
    Dialog.Free;
  end;
end;

function ChooseColor(var Color: TColor): Boolean;
begin
  Result := ChooseColorWith(Color, [], nil);
end;

end.
