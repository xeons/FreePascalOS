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
  A printer's preferences (the print dialog's Preferences and Page
  Setup's printer Properties): a Layout page (portrait or landscape, a
  picture of the sheet that turns with it, and the order the pages come
  out in) and a Paper page (the paper's size and where it comes from,
  as far as the printer offers them).
}
unit Controls.PrinterPreferences;

{$mode objfpc}
{$H+}

interface

uses
  Windowing.Windows,
  Configuration.PaperSizes,
  Configuration.PageSetup,
  Configuration.Printers,
  Controls.Base,
  Controls.Toggles,
  Controls.ComboBox,
  Controls.TabControl,
  Controls.CommonDialogs,
  Controls.PagePreview;

type
  TPrinterPreferencesDialog = class(TCommonDialog)
  private
    FPrinter: TPrinterInfo;
    FPapers: array of TPaperKind;
    FSources: array of TPaperSource;
    FTabs: TTabControl;
    FPortrait: TRadioButton;
    FLandscape: TRadioButton;
    FFrontToBack: TRadioButton;
    FBackToFront: TRadioButton;
    FPaperBox: TComboBox;
    FSourceBox: TComboBox;
    FPicture: TPagePreview;
    FUnits: TMeasurementUnits;
    procedure BuildLayoutPage(Page: TControl);
    procedure BuildPaperPage(Page: TControl);
    procedure ChoiceChanged(Sender: TControl);
  public
    constructor CreatePreferencesDialog(constref Printer: TPrinterInfo; constref Job: TPrintJobSettings;
      AOwner: TWindow);
    { The choices made written into Job (its page's paper, source and
      orientation, and the order). }
    procedure TakeChoices(var Job: TPrintJobSettings);
    property Tabs: TTabControl read FTabs;
    property PortraitButton: TRadioButton read FPortrait;
    property LandscapeButton: TRadioButton read FLandscape;
    property PaperBox: TComboBox read FPaperBox;
  end;

{ Shows the preferences of Printer for Job; True (Job changed) on OK. }
function EditPrinterPreferences(constref Printer: TPrinterInfo; var Job: TPrintJobSettings; AOwner: TWindow): Boolean;

implementation

uses
  Controls.Labels,
  Controls.Panels;

const
  DialogWidth = 360;
  DialogHeight = 300;
  TabsHeight = 250;

function AddRadio(Parent: TControl; const Text: string; Left, Top, Width: LongInt): TRadioButton;
begin
  Result := TRadioButton.Create(Parent);
  Result.Text := Text;
  Result.SetBounds(Left, Top, Width, 20);
end;

constructor TPrinterPreferencesDialog.CreatePreferencesDialog(constref Printer: TPrinterInfo;
  constref Job: TPrintJobSettings; AOwner: TWindow);
var
  Paper: TPaperKind;
  Source: TPaperSource;
begin
  inherited CreateDialog(Printer.Name + ' Printing Preferences', DialogWidth, DialogHeight, AOwner);
  FPrinter := Printer;
  FUnits := UserMeasurementUnits;
  FTabs := TTabControl.Create(Root);
  FTabs.SetBounds(DialogMargin, DialogMargin, DialogWidth - 2 * DialogMargin, TabsHeight);
  BuildLayoutPage(FTabs.AddPage('Layout'));
  BuildPaperPage(FTabs.AddPage('Paper'));
  for Paper := Low(TPaperKind) to High(TPaperKind) do
    if Paper in Printer.Papers then
    begin
      SetLength(FPapers, Length(FPapers) + 1);
      FPapers[High(FPapers)] := Paper;
      FPaperBox.Items.Add(PaperDescription(Paper, FUnits = UnitsInches));
      if Paper = Job.Page.Paper then
        FPaperBox.ItemIndex := High(FPapers);
    end;
  for Source := Low(TPaperSource) to High(TPaperSource) do
    if Source in Printer.Sources then
    begin
      SetLength(FSources, Length(FSources) + 1);
      FSources[High(FSources)] := Source;
      FSourceBox.Items.Add(PaperSourceNames[Source]);
      if Source = Job.Page.Source then
        FSourceBox.ItemIndex := High(FSources);
    end;
  if (FPaperBox.ItemIndex < 0) and (FPaperBox.Items.Count > 0) then
    FPaperBox.ItemIndex := 0;
  if (FSourceBox.ItemIndex < 0) and (FSourceBox.Items.Count > 0) then
    FSourceBox.ItemIndex := 0;
  FPortrait.Checked := not Job.Page.Landscape;
  FLandscape.Checked := Job.Page.Landscape;
  FFrontToBack.Checked := Job.Order = OrderFrontToBack;
  FBackToFront.Checked := Job.Order = OrderBackToFront;
  FPortrait.OnChange := @ChoiceChanged;
  FLandscape.OnChange := @ChoiceChanged;
  FPaperBox.OnChange := @ChoiceChanged;
  AddOkAndCancel(DialogWidth, DialogHeight);
  ChoiceChanged(nil);
end;

procedure TPrinterPreferencesDialog.BuildLayoutPage(Page: TControl);
var
  Group: TGroupBox;
begin
  Group := TGroupBox.Create(Page);
  Group.Text := 'Orientation';
  Group.SetBounds(8, 8, 180, 76);
  FPortrait := AddRadio(Group, 'P&ortrait', 12, 22, 150);
  FLandscape := AddRadio(Group, '&Landscape', 12, 46, 150);
  Group := TGroupBox.Create(Page);
  Group.Text := 'Page Order';
  Group.SetBounds(8, 92, 180, 76);
  FFrontToBack := AddRadio(Group, '&Front to Back', 12, 22, 150);
  FBackToFront := AddRadio(Group, 'Bac&k to Front', 12, 46, 150);
  FPicture := TPagePreview.Create(Page);
  FPicture.ShowsMargins := False;
  FPicture.SetBounds(200, 8, 124, 160);
end;

procedure TPrinterPreferencesDialog.BuildPaperPage(Page: TControl);
var
  Caption: TLabel;
begin
  Caption := TLabel.Create(Page);
  Caption.Text := 'Paper &Size:';
  Caption.SetBounds(8, 14, 90, 18);
  FPaperBox := TComboBox.Create(Page);
  FPaperBox.SetBounds(100, 10, 220, 22);
  Caption := TLabel.Create(Page);
  Caption.Text := 'Paper S&ource:';
  Caption.SetBounds(8, 46, 90, 18);
  FSourceBox := TComboBox.Create(Page);
  FSourceBox.SetBounds(100, 42, 220, 22);
end;

procedure TPrinterPreferencesDialog.ChoiceChanged(Sender: TControl);
var
  Setup: TPageSetup;
begin
  Setup := DefaultPageSetup(FUnits, '', '');
  if FPaperBox.ItemIndex >= 0 then
    Setup.Paper := FPapers[FPaperBox.ItemIndex];
  Setup.Landscape := FLandscape.Checked;
  Setup.Margins := MakeMargins(0, 0, 0, 0);
  FPicture.ShowPage(PageGeometry(Setup), False, False);
end;

procedure TPrinterPreferencesDialog.TakeChoices(var Job: TPrintJobSettings);
begin
  if FPaperBox.ItemIndex >= 0 then
    Job.Page.Paper := FPapers[FPaperBox.ItemIndex];
  if FSourceBox.ItemIndex >= 0 then
    Job.Page.Source := FSources[FSourceBox.ItemIndex];
  Job.Page.Landscape := FLandscape.Checked;
  if FBackToFront.Checked then
    Job.Order := OrderBackToFront
  else
    Job.Order := OrderFrontToBack;
end;

function EditPrinterPreferences(constref Printer: TPrinterInfo; var Job: TPrintJobSettings; AOwner: TWindow): Boolean;
var
  Dialog: TPrinterPreferencesDialog;
begin
  Dialog := TPrinterPreferencesDialog.CreatePreferencesDialog(Printer, Job, AOwner);
  try
    Result := Dialog.Execute;
    if Result then
      Dialog.TakeChoices(Job);
  finally
    Dialog.Free;
  end;
end;

end.
