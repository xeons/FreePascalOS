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
  The Page Setup dialog: a picture of the page at the top that follows
  every choice (Controls.PagePreview), the paper (its size and source,
  as the printer offers them), portrait or landscape, the four margins
  in the user's units (millimetres or inches, Configuration.PageSetup),
  the header and footer, and OK, Cancel and Printer... (the printer the
  page is set up for, and its properties, Controls.PrinterChoice).

  The header and footer come in two styles: text with codes, as in
  Notepad ("&f", "Page &p"; Configuration.PageHeaders), or a choice of
  what goes left, in the centre and on the right of each, from a list
  the program gives (as a web browser's). A program can ask for room
  of its own under them (ExtraBox: a group box "Options" it fills).

  OK checks the margins: numbers, no smaller than MinimumMargins, and
  leaving room on the paper; otherwise it says so and the margin is
  selected to be typed again.
}
unit Controls.PageSetupDialog;

{$mode objfpc}
{$H+}

interface

uses
  Windowing.Windows,
  Configuration.PaperSizes,
  Configuration.PageSetup,
  Configuration.PageHeaders,
  Configuration.Printers,
  Controls.Base,
  Controls.Buttons,
  Controls.EditBox,
  Controls.Toggles,
  Controls.ComboBox,
  Controls.Panels,
  Controls.CommonDialogs,
  Controls.PagePreview;

type
  TPageSetupOption = (
    { The paper, orientation or margins are shown but cannot be changed. }
    PageSetupDisablePaper, PageSetupDisableOrientation, PageSetupDisableMargins,
    { No Printer... button. }
    PageSetupDisablePrinter,
    { No picture of the page. }
    PageSetupNoPreview,
    PageSetupShowHelp,
    { The header and footer as text with codes. }
    PageSetupHeaderFooter,
    { The header and footer as a choice for each place (SetPlaceChoices). }
    PageSetupHeaderFooterPlaces);
  TPageSetupOptions = set of TPageSetupOption;

  TMarginSide = (MarginLeft, MarginRight, MarginTop, MarginBottom);

  TPageSetupDialog = class(TCommonDialog)
  private
    FOptions: TPageSetupOptions;
    FUnits: TMeasurementUnits;
    FJob: TPrintJobSettings;
    FPrinter: TPrinterInfo;
    FPapers: array of TPaperKind;
    FSources: array of TPaperSource;
    FMinimumMargins: TPageMargins;
    FPreview: TPagePreview;
    FPaperBox: TComboBox;
    FSourceBox: TComboBox;
    FPortrait: TRadioButton;
    FLandscape: TRadioButton;
    FMarginEdits: array[TMarginSide] of TEditBox;
    FHeaderEdit: TEditBox;
    FFooterEdit: TEditBox;
    FHeaderPlaces: array[THeaderPlace] of TComboBox;
    FFooterPlaces: array[THeaderPlace] of TComboBox;
    FExtraBox: TGroupBox;
    FPrinterButton: TButton;
    FUpdating: Boolean;
    procedure BuildControls(ExtraHeight: LongInt);
    function BuildPaperGroup(Top: LongInt): LongInt;
    function BuildOrientationAndMargins(Top: LongInt): LongInt;
    function BuildHeaderFooter(Top: LongInt): LongInt;
    function BuildHeaderFooterPlaces(Top: LongInt): LongInt;
    procedure ListPapers;
    procedure ShowSetup(constref Setup: TPageSetup);
    procedure ChoiceChanged(Sender: TControl);
    procedure PrinterClicked(Sender: TControl);
    function MarginsTyped(out Margins: TPageMargins; out BadSide: TMarginSide): Boolean;
    function GetSetup: TPageSetup;
    function GetMarginEdit(Side: TMarginSide): TEditBox;
    function GetHeaderPlace(Place: THeaderPlace): LongInt;
    procedure SetHeaderPlace(Place: THeaderPlace; Value: LongInt);
    function GetFooterPlace(Place: THeaderPlace): LongInt;
    procedure SetFooterPlace(Place: THeaderPlace; Value: LongInt);
    function GetPrinterName: string;
  protected
    function Accept: Boolean; override;
  public
    { Setup: what it starts with. ExtraHeight: room (logical units) for
      the program's own options in ExtraBox (0: none). }
    constructor CreatePageSetupDialog(const ATitle: string; constref Setup: TPageSetup; Options: TPageSetupOptions;
      AOwner: TWindow; ExtraHeight: LongInt = 0);
    { The places' choices (PageSetupHeaderFooterPlaces): the same list in
      all six boxes. }
    procedure SetPlaceChoices(const Choices: array of string);
    { The setup chosen (margins as typed, when they are numbers). }
    property Setup: TPageSetup read GetSetup;
    property Options: TPageSetupOptions read FOptions;
    property Units: TMeasurementUnits read FUnits;
    { Margins below these are refused (points; none unless set). }
    property MinimumMargins: TPageMargins read FMinimumMargins write FMinimumMargins;
    { The printer the page is set up for (the default printer unless set). }
    property PrinterName: string read GetPrinterName;
    procedure SetPrinterName(const Name: string);
    property HeaderPlace[Place: THeaderPlace]: LongInt read GetHeaderPlace write SetHeaderPlace;
    property FooterPlace[Place: THeaderPlace]: LongInt read GetFooterPlace write SetFooterPlace;
    property Preview: TPagePreview read FPreview;
    property PaperBox: TComboBox read FPaperBox;
    property SourceBox: TComboBox read FSourceBox;
    property PortraitButton: TRadioButton read FPortrait;
    property LandscapeButton: TRadioButton read FLandscape;
    property MarginEdit[Side: TMarginSide]: TEditBox read GetMarginEdit;
    property HeaderEdit: TEditBox read FHeaderEdit;
    property FooterEdit: TEditBox read FFooterEdit;
    property PrinterButton: TButton read FPrinterButton;
    { nil unless asked for. }
    property ExtraBox: TGroupBox read FExtraBox;
  end;

{ The Page Setup dialog with text headers and footers; True (Setup
  changed) on OK. }
function EditPageSetup(var Setup: TPageSetup; AOwner: TWindow;
  Options: TPageSetupOptions = [PageSetupHeaderFooter]): Boolean;

implementation

uses
  SysUtils,
  Controls.Labels,
  Controls.MessageBoxes,
  Controls.PrinterChoice;

const
  DialogWidth = 440;
  PreviewHeight = 140;
  FieldHeight = 22;
  RowStep = 28;
  OrientationWidth = 140;
  PlaceCaptions: array[THeaderPlace] of string = ('Left', 'Centre', 'Right');
  SideCaptions: array[TMarginSide] of string = ('&Left:', '&Right:', '&Top:', '&Bottom:');

function AddLabel(Parent: TControl; const Text: string; Left, Top, Width: LongInt): TLabel;
begin
  Result := TLabel.Create(Parent);
  Result.Text := Text;
  Result.SetBounds(Left, Top + 3, Width, 18);
end;

constructor TPageSetupDialog.CreatePageSetupDialog(const ATitle: string; constref Setup: TPageSetup;
  Options: TPageSetupOptions; AOwner: TWindow; ExtraHeight: LongInt);
var
  Height: LongInt;
begin
  { The height follows what is shown: worked out by building on a
    dialog of the full height first would need moving everything, so
    the parts' heights are added up here as BuildControls lays them. }
  Height := DialogMargin;
  if not (PageSetupNoPreview in Options) then
    Inc(Height, PreviewHeight + 8);
  Inc(Height, 76 + 8 + 80 + 8);
  if PageSetupHeaderFooterPlaces in Options then
    Inc(Height, 104 + 8)
  else if PageSetupHeaderFooter in Options then
    Inc(Height, 2 * RowStep + 4);
  if ExtraHeight > 0 then
    Inc(Height, ExtraHeight + 8);
  Inc(Height, DialogButtonHeight + DialogMargin);
  inherited CreateDialog(ATitle, DialogWidth, Height, AOwner);
  FOptions := Options;
  FUnits := UserMeasurementUnits;
  FJob := DefaultPrintJobSettings(Setup);
  FindPrinter(FJob.PrinterName, FPrinter);
  FMinimumMargins := MakeMargins(0, 0, 0, 0);
  BuildControls(ExtraHeight);
  ShowSetup(Setup);
end;

procedure TPageSetupDialog.BuildControls(ExtraHeight: LongInt);
var
  Top: LongInt;
  ButtonTop: LongInt;
  RightButtons: LongInt;
begin
  Top := DialogMargin;
  if not (PageSetupNoPreview in FOptions) then
  begin
    FPreview := TPagePreview.Create(Root);
    FPreview.SetBounds(DialogMargin, Top, DialogWidth - 2 * DialogMargin, PreviewHeight);
    Inc(Top, PreviewHeight + 8);
  end;
  Top := BuildPaperGroup(Top);
  Top := BuildOrientationAndMargins(Top);
  if PageSetupHeaderFooterPlaces in FOptions then
    Top := BuildHeaderFooterPlaces(Top)
  else if PageSetupHeaderFooter in FOptions then
    Top := BuildHeaderFooter(Top);
  if ExtraHeight > 0 then
  begin
    FExtraBox := TGroupBox.Create(Root);
    FExtraBox.Text := 'Options';
    FExtraBox.SetBounds(DialogMargin, Top, DialogWidth - 2 * DialogMargin, ExtraHeight);
    Inc(Top, ExtraHeight + 8);
  end;
  { OK, Cancel and Printer... at the bottom right; Help at the left. }
  ButtonTop := Top;
  RightButtons := DialogWidth;
  if not (PageSetupDisablePrinter in FOptions) then
  begin
    FPrinterButton := TButton.Create(Root);
    FPrinterButton.Text := '&Printer...';
    FPrinterButton.SetBounds(DialogWidth - DialogMargin - DialogButtonWidth, ButtonTop, DialogButtonWidth,
      DialogButtonHeight);
    FPrinterButton.OnClick := @PrinterClicked;
    RightButtons := DialogWidth - DialogButtonWidth - DialogButtonGap;
  end;
  AddOkAndCancel(RightButtons, ButtonTop + DialogButtonHeight + DialogMargin);
  if PageSetupShowHelp in FOptions then
    AddHelpButton(DialogMargin, ButtonTop);
end;

function TPageSetupDialog.BuildPaperGroup(Top: LongInt): LongInt;
var
  Group: TGroupBox;
begin
  Group := TGroupBox.Create(Root);
  Group.Text := 'Paper';
  Group.SetBounds(DialogMargin, Top, DialogWidth - 2 * DialogMargin, 80);
  AddLabel(Group, 'Si&ze:', 12, 20, 70);
  FPaperBox := TComboBox.Create(Group);
  FPaperBox.SetBounds(84, 20, 320, FieldHeight);
  AddLabel(Group, '&Source:', 12, 48, 70);
  FSourceBox := TComboBox.Create(Group);
  FSourceBox.SetBounds(84, 48, 320, FieldHeight);
  FPaperBox.Enabled := not (PageSetupDisablePaper in FOptions);
  FSourceBox.Enabled := not (PageSetupDisablePaper in FOptions);
  FPaperBox.OnChange := @ChoiceChanged;
  FSourceBox.OnChange := @ChoiceChanged;
  Result := Top + 80 + 8;
end;

function TPageSetupDialog.BuildOrientationAndMargins(Top: LongInt): LongInt;
var
  Group: TGroupBox;
  Side: TMarginSide;
  Left, Row: LongInt;
begin
  Group := TGroupBox.Create(Root);
  Group.Text := 'Orientation';
  Group.SetBounds(DialogMargin, Top, OrientationWidth, 76);
  FPortrait := TRadioButton.Create(Group);
  FPortrait.Text := 'P&ortrait';
  FPortrait.SetBounds(12, 22, 110, 20);
  FLandscape := TRadioButton.Create(Group);
  FLandscape.Text := 'L&andscape';
  FLandscape.SetBounds(12, 46, 110, 20);
  FPortrait.Enabled := not (PageSetupDisableOrientation in FOptions);
  FLandscape.Enabled := not (PageSetupDisableOrientation in FOptions);
  FPortrait.OnChange := @ChoiceChanged;
  FLandscape.OnChange := @ChoiceChanged;
  Group := TGroupBox.Create(Root);
  Group.Text := 'Margins (' + MeasurementUnitNames[FUnits] + ')';
  Left := DialogMargin + OrientationWidth + 8;
  Group.SetBounds(Left, Top, DialogWidth - DialogMargin - Left, 76);
  for Side := Low(TMarginSide) to High(TMarginSide) do
  begin
    Row := Ord(Side) div 2;
    Left := 12 + (Ord(Side) mod 2) * 136;
    AddLabel(Group, SideCaptions[Side], Left, 20 + Row * RowStep, 56);
    FMarginEdits[Side] := TEditBox.Create(Group);
    FMarginEdits[Side].SetBounds(Left + 58, 20 + Row * RowStep, 64, FieldHeight);
    FMarginEdits[Side].Enabled := not (PageSetupDisableMargins in FOptions);
    FMarginEdits[Side].OnChange := @ChoiceChanged;
  end;
  Result := Top + 76 + 8;
end;

function TPageSetupDialog.BuildHeaderFooter(Top: LongInt): LongInt;
begin
  AddLabel(Root, '&Header:', DialogMargin + 4, Top, 70);
  FHeaderEdit := TEditBox.Create(Root);
  FHeaderEdit.SetBounds(DialogMargin + 76, Top, DialogWidth - 2 * DialogMargin - 76, FieldHeight);
  FHeaderEdit.Hint := PageHeaderCodesHelp;
  FHeaderEdit.ShowHint := True;
  AddLabel(Root, '&Footer:', DialogMargin + 4, Top + RowStep, 70);
  FFooterEdit := TEditBox.Create(Root);
  FFooterEdit.SetBounds(DialogMargin + 76, Top + RowStep, DialogWidth - 2 * DialogMargin - 76, FieldHeight);
  FFooterEdit.Hint := PageHeaderCodesHelp;
  FFooterEdit.ShowHint := True;
  FHeaderEdit.OnChange := @ChoiceChanged;
  FFooterEdit.OnChange := @ChoiceChanged;
  Result := Top + 2 * RowStep + 4;
end;

function TPageSetupDialog.BuildHeaderFooterPlaces(Top: LongInt): LongInt;
var
  Group: TGroupBox;
  Place: THeaderPlace;
  Left: LongInt;
begin
  Group := TGroupBox.Create(Root);
  Group.Text := 'Headers and footers';
  Group.SetBounds(DialogMargin, Top, DialogWidth - 2 * DialogMargin, 104);
  AddLabel(Group, '&Header:', 12, 40, 66);
  AddLabel(Group, '&Footer:', 12, 70, 66);
  for Place := Low(THeaderPlace) to High(THeaderPlace) do
  begin
    Left := 80 + Ord(Place) * 112;
    AddLabel(Group, PlaceCaptions[Place], Left, 16, 104);
    FHeaderPlaces[Place] := TComboBox.Create(Group);
    FHeaderPlaces[Place].SetBounds(Left, 40, 106, FieldHeight);
    FFooterPlaces[Place] := TComboBox.Create(Group);
    FFooterPlaces[Place].SetBounds(Left, 70, 106, FieldHeight);
    FHeaderPlaces[Place].OnChange := @ChoiceChanged;
    FFooterPlaces[Place].OnChange := @ChoiceChanged;
  end;
  Result := Top + 104 + 8;
end;

procedure TPageSetupDialog.SetPlaceChoices(const Choices: array of string);
var
  Place: THeaderPlace;
  Index: LongInt;
begin
  if not (PageSetupHeaderFooterPlaces in FOptions) then
    Exit;
  for Place := Low(THeaderPlace) to High(THeaderPlace) do
  begin
    FHeaderPlaces[Place].Items.Clear;
    FFooterPlaces[Place].Items.Clear;
    for Index := 0 to High(Choices) do
    begin
      FHeaderPlaces[Place].Items.Add(Choices[Index]);
      FFooterPlaces[Place].Items.Add(Choices[Index]);
    end;
    FHeaderPlaces[Place].ItemIndex := 0;
    FFooterPlaces[Place].ItemIndex := 0;
  end;
  ChoiceChanged(nil);
end;

function TPageSetupDialog.GetHeaderPlace(Place: THeaderPlace): LongInt;
begin
  Result := -1;
  if FHeaderPlaces[Place] <> nil then
    Result := FHeaderPlaces[Place].ItemIndex;
end;

procedure TPageSetupDialog.SetHeaderPlace(Place: THeaderPlace; Value: LongInt);
begin
  if FHeaderPlaces[Place] <> nil then
    FHeaderPlaces[Place].ItemIndex := Value;
  ChoiceChanged(nil);
end;

function TPageSetupDialog.GetFooterPlace(Place: THeaderPlace): LongInt;
begin
  Result := -1;
  if FFooterPlaces[Place] <> nil then
    Result := FFooterPlaces[Place].ItemIndex;
end;

procedure TPageSetupDialog.SetFooterPlace(Place: THeaderPlace; Value: LongInt);
begin
  if FFooterPlaces[Place] <> nil then
    FFooterPlaces[Place].ItemIndex := Value;
  ChoiceChanged(nil);
end;

procedure TPageSetupDialog.ListPapers;
var
  Paper: TPaperKind;
  Source: TPaperSource;
begin
  FPapers := nil;
  FSources := nil;
  FPaperBox.Items.Clear;
  FSourceBox.Items.Clear;
  for Paper := Low(TPaperKind) to High(TPaperKind) do
    if Paper in FPrinter.Papers then
    begin
      SetLength(FPapers, Length(FPapers) + 1);
      FPapers[High(FPapers)] := Paper;
      FPaperBox.Items.Add(PaperName(Paper));
    end;
  for Source := Low(TPaperSource) to High(TPaperSource) do
    if Source in FPrinter.Sources then
    begin
      SetLength(FSources, Length(FSources) + 1);
      FSources[High(FSources)] := Source;
      FSourceBox.Items.Add(PaperSourceNames[Source]);
    end;
end;

procedure TPageSetupDialog.ShowSetup(constref Setup: TPageSetup);
var
  Index: LongInt;
begin
  FUpdating := True;
  try
    ListPapers;
    for Index := 0 to High(FPapers) do
      if FPapers[Index] = Setup.Paper then
        FPaperBox.ItemIndex := Index;
    if (FPaperBox.ItemIndex < 0) and (FPaperBox.Items.Count > 0) then
      FPaperBox.ItemIndex := 0;
    for Index := 0 to High(FSources) do
      if FSources[Index] = Setup.Source then
        FSourceBox.ItemIndex := Index;
    if (FSourceBox.ItemIndex < 0) and (FSourceBox.Items.Count > 0) then
      FSourceBox.ItemIndex := 0;
    FPortrait.Checked := not Setup.Landscape;
    FLandscape.Checked := Setup.Landscape;
    FMarginEdits[MarginLeft].Text := UnitsText(Setup.Margins.Left, FUnits);
    FMarginEdits[MarginRight].Text := UnitsText(Setup.Margins.Right, FUnits);
    FMarginEdits[MarginTop].Text := UnitsText(Setup.Margins.Top, FUnits);
    FMarginEdits[MarginBottom].Text := UnitsText(Setup.Margins.Bottom, FUnits);
    if FHeaderEdit <> nil then
    begin
      FHeaderEdit.Text := Setup.Header;
      FFooterEdit.Text := Setup.Footer;
    end;
  finally
    FUpdating := False;
  end;
  ChoiceChanged(nil);
end;

function TPageSetupDialog.MarginsTyped(out Margins: TPageMargins; out BadSide: TMarginSide): Boolean;
var
  Side: TMarginSide;
  Values: array[TMarginSide] of Double;
begin
  Result := True;
  BadSide := MarginLeft;
  for Side := Low(TMarginSide) to High(TMarginSide) do
    if not ParseUnitsText(FMarginEdits[Side].Text, FUnits, Values[Side]) then
    begin
      BadSide := Side;
      Values[Side] := 0;
      Result := False;
    end;
  Margins := MakeMargins(Values[MarginTop], Values[MarginRight], Values[MarginBottom], Values[MarginLeft]);
end;

function TPageSetupDialog.GetSetup: TPageSetup;
var
  Margins: TPageMargins;
  BadSide: TMarginSide;
begin
  Result := FJob.Page;
  if FPaperBox.ItemIndex >= 0 then
    Result.Paper := FPapers[FPaperBox.ItemIndex];
  if FSourceBox.ItemIndex >= 0 then
    Result.Source := FSources[FSourceBox.ItemIndex];
  Result.Landscape := FLandscape.Checked;
  if MarginsTyped(Margins, BadSide) then
    Result.Margins := Margins;
  if FHeaderEdit <> nil then
  begin
    Result.Header := FHeaderEdit.Text;
    Result.Footer := FFooterEdit.Text;
  end;
end;

function TPageSetupDialog.GetMarginEdit(Side: TMarginSide): TEditBox;
begin
  Result := FMarginEdits[Side];
end;

function TPageSetupDialog.GetPrinterName: string;
begin
  Result := FPrinter.Name;
end;

procedure TPageSetupDialog.SetPrinterName(const Name: string);
var
  Printer: TPrinterInfo;
  Current: TPageSetup;
begin
  if not FindPrinter(Name, Printer) then
    Exit;
  Current := GetSetup;
  FPrinter := Printer;
  FJob.PrinterName := Printer.Name;
  ShowSetup(Current);
end;

function PlaceShowsSomething(Box: TComboBox): Boolean;
begin
  Result := (Box <> nil) and (Box.ItemIndex > 0);
end;

procedure TPageSetupDialog.ChoiceChanged(Sender: TControl);
var
  Current: TPageSetup;
  HasHeader, HasFooter: Boolean;
  Place: THeaderPlace;
begin
  if FUpdating or (FPreview = nil) then
    Exit;
  Current := GetSetup;
  FJob.Page := Current;
  HasHeader := Trim(Current.Header) <> '';
  HasFooter := Trim(Current.Footer) <> '';
  if PageSetupHeaderFooterPlaces in FOptions then
  begin
    HasHeader := False;
    HasFooter := False;
    for Place := Low(THeaderPlace) to High(THeaderPlace) do
    begin
      HasHeader := HasHeader or PlaceShowsSomething(FHeaderPlaces[Place]);
      HasFooter := HasFooter or PlaceShowsSomething(FFooterPlaces[Place]);
    end;
  end
  else if not (PageSetupHeaderFooter in FOptions) then
  begin
    HasHeader := False;
    HasFooter := False;
  end;
  FPreview.ShowPage(PageGeometry(Current), HasHeader, HasFooter);
end;

procedure TPageSetupDialog.PrinterClicked(Sender: TControl);
var
  Job: TPrintJobSettings;
begin
  Job := FJob;
  Job.Page := GetSetup;
  if not ChoosePrinter(Job, Self) then
    Exit;
  FJob := Job;
  FindPrinter(Job.PrinterName, FPrinter);
  ShowSetup(Job.Page);
end;

function TPageSetupDialog.Accept: Boolean;
var
  Margins: TPageMargins;
  BadSide: TMarginSide;
  Current: TPageSetup;
begin
  Result := False;
  if not MarginsTyped(Margins, BadSide) then
  begin
    ShowMessageBox(Title, 'The margin must be a number of ' + MeasurementUnitNames[FUnits] + '.', MessageOk,
      SignWarning, Self);
    FocusControl(FMarginEdits[BadSide]);
    FMarginEdits[BadSide].SelectAll;
    Exit;
  end;
  if (Margins.Left < FMinimumMargins.Left - 0.01) or (Margins.Right < FMinimumMargins.Right - 0.01) or
     (Margins.Top < FMinimumMargins.Top - 0.01) or (Margins.Bottom < FMinimumMargins.Bottom - 0.01) then
  begin
    ShowMessageBox(Title, Format('The margins cannot be smaller than %s, %s, %s and %s %s (left, right, top, ' +
      'bottom). They have been set to those.', [UnitsText(FMinimumMargins.Left, FUnits),
      UnitsText(FMinimumMargins.Right, FUnits), UnitsText(FMinimumMargins.Top, FUnits),
      UnitsText(FMinimumMargins.Bottom, FUnits), MeasurementUnitShortNames[FUnits]]), MessageOk, SignWarning, Self);
    Current := GetSetup;
    if Margins.Left < FMinimumMargins.Left then Current.Margins.Left := FMinimumMargins.Left;
    if Margins.Right < FMinimumMargins.Right then Current.Margins.Right := FMinimumMargins.Right;
    if Margins.Top < FMinimumMargins.Top then Current.Margins.Top := FMinimumMargins.Top;
    if Margins.Bottom < FMinimumMargins.Bottom then Current.Margins.Bottom := FMinimumMargins.Bottom;
    ShowSetup(Current);
    Exit;
  end;
  if not MarginsFit(GetSetup) then
  begin
    ShowMessageBox(Title, 'The margins overlap or leave no room on the paper. Enter smaller margins.', MessageOk,
      SignWarning, Self);
    FocusControl(FMarginEdits[MarginLeft]);
    FMarginEdits[MarginLeft].SelectAll;
    Exit;
  end;
  Result := True;
end;

function EditPageSetup(var Setup: TPageSetup; AOwner: TWindow; Options: TPageSetupOptions): Boolean;
var
  Dialog: TPageSetupDialog;
begin
  Dialog := TPageSetupDialog.CreatePageSetupDialog('Page Setup', Setup, Options, AOwner);
  try
    Result := Dialog.Execute;
    if Result then
      Setup := Dialog.Setup;
  finally
    Dialog.Free;
  end;
end;

end.
