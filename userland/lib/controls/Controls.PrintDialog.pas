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
  The print dialog, as XP's: a General page (more pages a program adds,
  AddPage) with

  - Select Printer: the printers as icons, the chosen one's status,
    kind, place and comment; Print to file; Preferences (the printer's
    layout and paper, Controls.PrinterPreferences); Find Printer... (a
    search of the printers by name and place, when asked for);
  - Page Range: All, Selection and Current Page (when the program has
    them), or Pages: numbers and ranges, "1-3,5" (Configuration.
    PageRanges), checked on Print against the document's pages;
  - Number of copies and Collate, with a picture of the copies as they
    come out;

  and Print, Cancel and Apply (which keeps the choices without printing:
  Applied, and the job as it was applied). Options hide or grey parts
  as a program needs.
}
unit Controls.PrintDialog;

{$mode objfpc}
{$H+}

interface

uses
  Windowing.Windows,
  Configuration.PageRanges,
  Configuration.Printers,
  Controls.Base,
  Controls.Buttons,
  Controls.EditBox,
  Controls.Toggles,
  Controls.ListView,
  Controls.ImageList,
  Controls.TabControl,
  Controls.NumericUpDown,
  Controls.CommonDialogs,
  Controls.PrinterDetails,
  Controls.CollatePicture;

type
  TPrintDialogOption = (
    { The Selection and Current Page choices can be taken. }
    PrintEnableSelection, PrintEnableCurrentPage,
    { Pages cannot be chosen (a document without page numbers). }
    PrintDisablePageNumbers,
    PrintDisablePrintToFile, PrintHidePrintToFile,
    PrintShowHelp,
    { A Find Printer... button. }
    PrintShowFindPrinter,
    { No Apply button. }
    PrintHideApply);
  TPrintDialogOptions = set of TPrintDialogOption;

  TPrintDialog = class(TCommonDialog)
  private
    FOptions: TPrintDialogOptions;
    FPrinters: TPrinterInfos;
    FJob: TPrintJobSettings;
    FAppliedJob: TPrintJobSettings;
    FApplied: Boolean;
    FMinimumPage, FMaximumPage: LongInt;
    FImages: TImageList;
    FTabs: TTabControl;
    FPrinterList: TListView;
    FDetails: TPrinterDetails;
    FPrintToFileBox: TCheckBox;
    FPreferencesButton: TButton;
    FFindPrinterButton: TButton;
    FAllButton, FSelectionButton, FCurrentPageButton, FPagesButton: TRadioButton;
    FPagesEdit: TEditBox;
    FCopiesBox: TNumericUpDown;
    FCollateBox: TCheckBox;
    FCollatePicture: TCollatePicture;
    procedure BuildGeneralPage(Page: TControl);
    procedure BuildPrinterGroup(Page: TControl);
    procedure BuildRangeGroup(Page: TControl);
    procedure BuildCopiesGroup(Page: TControl);
    procedure ShowJob;
    procedure PrinterChosen(Sender: TControl);
    procedure PreferencesClicked(Sender: TControl);
    procedure PrinterActivated(Sender: TControl);
    procedure FindPrinterClicked(Sender: TControl);
    procedure PagesTyped(Sender: TControl);
    procedure CopiesChanged(Sender: TControl);
    function ChosenPrinter: TPrinterInfo;
    function GetJob: TPrintJobSettings;
    procedure ChoosePrinterNamed(const Name: string);
  protected
    function Accept: Boolean; override;
    procedure Apply; override;
  public
    constructor CreatePrintDialog(const ATitle: string; constref Job: TPrintJobSettings; Options: TPrintDialogOptions;
      AOwner: TWindow);
    destructor Destroy; override;
    { The document's first and last page (0, 0: not known); Pages
      outside them are refused. }
    procedure SetPageLimits(Minimum, Maximum: LongInt);
    { A page of the program's own after General. }
    function AddPage(const Caption: string): TControl;
    { The choices as they are now. }
    property Job: TPrintJobSettings read GetJob;
    { Apply was pressed: AppliedJob is what it kept (a dialog cancelled
      after it still applies that). }
    property Applied: Boolean read FApplied;
    property AppliedJob: TPrintJobSettings read FAppliedJob;
    property Options: TPrintDialogOptions read FOptions;
    property Tabs: TTabControl read FTabs;
    property PrinterList: TListView read FPrinterList;
    property Details: TPrinterDetails read FDetails;
    property PrintToFileBox: TCheckBox read FPrintToFileBox;
    property PreferencesButton: TButton read FPreferencesButton;
    property FindPrinterButton: TButton read FFindPrinterButton;
    property AllButton: TRadioButton read FAllButton;
    property SelectionButton: TRadioButton read FSelectionButton;
    property CurrentPageButton: TRadioButton read FCurrentPageButton;
    property PagesButton: TRadioButton read FPagesButton;
    property PagesEdit: TEditBox read FPagesEdit;
    property CopiesBox: TNumericUpDown read FCopiesBox;
    property CollateBox: TCheckBox read FCollateBox;
    property CollatePicture: TCollatePicture read FCollatePicture;
  end;

{ The print dialog for Job; True (Job changed) on Print. A dialog
  cancelled after Apply changes Job too, and still says False. }
function ChoosePrintJob(var Job: TPrintJobSettings; Options: TPrintDialogOptions; AOwner: TWindow;
  MinimumPage: LongInt = 0; MaximumPage: LongInt = 0): Boolean;

implementation

uses
  SysUtils,
  Controls.Dialogs,
  Controls.Labels,
  Controls.Panels,
  Controls.MessageBoxes,
  Controls.IconTheme,
  Controls.PrinterPreferences,
  Controls.FindPrinterDialog;

const
  DialogWidth = 470;
  TabsHeight = 372;
  GroupWidth = 438;
  PrinterGroupHeight = 184;
  LowerGroupsTop = 200;
  LowerGroupsHeight = 132;
  RangeGroupWidth = 220;
  RowHeight = 20;

function AddRadio(Parent: TControl; const Text: string; Left, Top, Width: LongInt): TRadioButton;
begin
  Result := TRadioButton.Create(Parent);
  Result.Text := Text;
  Result.SetBounds(Left, Top, Width, RowHeight);
end;

constructor TPrintDialog.CreatePrintDialog(const ATitle: string; constref Job: TPrintJobSettings;
  Options: TPrintDialogOptions; AOwner: TWindow);
var
  Height: LongInt;
begin
  Height := DialogMargin + TabsHeight + 8 + DialogButtonHeight + DialogMargin;
  inherited CreateDialog(ATitle, DialogWidth, Height, AOwner);
  FOptions := Options;
  FJob := Job;
  if FJob.Copies < 1 then
    FJob.Copies := 1;
  FPrinters := SystemPrinters;
  FImages := TImageList.Create(32, 32);
  AddThemeIcon(FImages, 'device-printer');
  FTabs := TTabControl.Create(Root);
  FTabs.SetBounds(DialogMargin, DialogMargin, DialogWidth - 2 * DialogMargin, TabsHeight);
  BuildGeneralPage(FTabs.AddPage('General'));
  { Print, Cancel and Apply along the bottom right; Help at the left. }
  if PrintHideApply in FOptions then
    AddOkAndCancel(DialogWidth, Height)
  else
  begin
    AddOkAndCancel(DialogWidth - DialogButtonWidth - DialogButtonGap, Height);
    AddApplyButton(DialogWidth - DialogMargin - DialogButtonWidth, Height - DialogMargin - DialogButtonHeight);
  end;
  OkButton.Text := '&Print';
  if PrintShowHelp in FOptions then
    AddHelpButton(DialogMargin, Height - DialogMargin - DialogButtonHeight);
  ShowJob;
end;

destructor TPrintDialog.Destroy;
begin
  inherited Destroy;
  FImages.Free;
end;

procedure TPrintDialog.BuildGeneralPage(Page: TControl);
begin
  BuildPrinterGroup(Page);
  BuildRangeGroup(Page);
  BuildCopiesGroup(Page);
end;

procedure TPrintDialog.BuildPrinterGroup(Page: TControl);
var
  Group: TGroupBox;
  Index: LongInt;
  Row: LongInt;
begin
  Group := TGroupBox.Create(Page);
  Group.Text := 'Select Printer';
  Group.SetBounds(8, 8, GroupWidth, PrinterGroupHeight);
  FPrinterList := TListView.Create(Group);
  FPrinterList.SetBounds(12, 22, GroupWidth - 24, 76);
  FPrinterList.AddColumn('Name', 200);
  FPrinterList.Images := FImages;
  FPrinterList.ViewMode := ViewLargeIcons;
  for Index := 0 to High(FPrinters) do
  begin
    Row := FPrinterList.AddRow([FPrinters[Index].Name]);
    FPrinterList.Items[Row].ImageIndex := 0;
  end;
  FPrinterList.OnChange := @PrinterChosen;
  FPrinterList.OnActivate := @PrinterActivated;
  FDetails := TPrinterDetails.Create(Group);
  FDetails.SetBounds(12, 106, 270, PrinterDetailsHeight);
  FPrintToFileBox := TCheckBox.Create(Group);
  FPrintToFileBox.Text := 'Print to &file';
  FPrintToFileBox.SetBounds(292, 106, 134, RowHeight);
  FPrintToFileBox.Visible := not (PrintHidePrintToFile in FOptions);
  FPrintToFileBox.Enabled := not (PrintDisablePrintToFile in FOptions);
  FPreferencesButton := TButton.Create(Group);
  FPreferencesButton.Text := 'P&references';
  FPreferencesButton.SetBounds(GroupWidth - 12 - 90, 130, 90, DialogButtonHeight);
  FPreferencesButton.OnClick := @PreferencesClicked;
  if PrintShowFindPrinter in FOptions then
  begin
    FFindPrinterButton := TButton.Create(Group);
    FFindPrinterButton.Text := 'Fin&d Printer...';
    FFindPrinterButton.SetBounds(GroupWidth - 12 - 90, 156, 90, DialogButtonHeight);
    FFindPrinterButton.OnClick := @FindPrinterClicked;
  end;
end;

procedure TPrintDialog.BuildRangeGroup(Page: TControl);
var
  Group: TGroupBox;
  Help: TLabel;
begin
  Group := TGroupBox.Create(Page);
  Group.Text := 'Page Range';
  Group.SetBounds(8, LowerGroupsTop, RangeGroupWidth, LowerGroupsHeight);
  FAllButton := AddRadio(Group, 'A&ll', 12, 20, 90);
  FSelectionButton := AddRadio(Group, 'Selec&tion', 12, 44, 96);
  FCurrentPageButton := AddRadio(Group, 'C&urrent Page', 108, 44, 106);
  FPagesButton := AddRadio(Group, 'Pa&ges:', 12, 68, 64);
  FPagesEdit := TEditBox.Create(Group);
  FPagesEdit.SetBounds(80, 67, RangeGroupWidth - 92, 22);
  FPagesEdit.OnChange := @PagesTyped;
  Help := TLabel.Create(Group);
  Help.ShowsMnemonic := False;
  Help.WordWrap := True;
  Help.Text := 'Enter page numbers and/or ranges, for example 1,3,5-12';
  Help.SetBounds(12, 94, RangeGroupWidth - 24, 32);
  FSelectionButton.Enabled := PrintEnableSelection in FOptions;
  FCurrentPageButton.Enabled := PrintEnableCurrentPage in FOptions;
  FPagesButton.Enabled := not (PrintDisablePageNumbers in FOptions);
  FPagesEdit.Enabled := not (PrintDisablePageNumbers in FOptions);
end;

procedure TPrintDialog.BuildCopiesGroup(Page: TControl);
var
  Group: TGroupBox;
  Caption: TLabel;
begin
  Group := TGroupBox.Create(Page);
  Group.Text := 'Copies';
  Group.SetBounds(8 + RangeGroupWidth + 8, LowerGroupsTop, GroupWidth - RangeGroupWidth - 8, LowerGroupsHeight);
  Caption := TLabel.Create(Group);
  Caption.Text := 'Number of &copies:';
  Caption.SetBounds(12, 23, 116, 18);
  FCopiesBox := TNumericUpDown.Create(Group);
  FCopiesBox.SetRange(1, 999);
  FCopiesBox.SetBounds(130, 20, 64, 22);
  FCopiesBox.OnValueChanged := @CopiesChanged;
  FCollatePicture := TCollatePicture.Create(Group);
  FCollatePicture.SetBounds(12, 50, 100, 56);
  FCollateBox := TCheckBox.Create(Group);
  FCollateBox.Text := 'C&ollate';
  FCollateBox.SetBounds(124, 68, 80, RowHeight);
  FCollateBox.OnChange := @CopiesChanged;
end;

function TPrintDialog.AddPage(const Caption: string): TControl;
begin
  Result := FTabs.AddPage(Caption);
end;

procedure TPrintDialog.SetPageLimits(Minimum, Maximum: LongInt);
begin
  FMinimumPage := Minimum;
  FMaximumPage := Maximum;
end;

procedure TPrintDialog.ShowJob;
var
  Index: LongInt;
begin
  FPrinterList.ItemIndex := 0;
  for Index := 0 to High(FPrinters) do
    if SameText(FPrinters[Index].Name, FJob.PrinterName) then
      FPrinterList.ItemIndex := Index;
  FDetails.ShowPrinter(ChosenPrinter);
  FPrintToFileBox.Checked := FJob.PrintToFile;
  case FJob.Range of
    RangeSelection: FSelectionButton.Checked := FSelectionButton.Enabled;
    RangeCurrentPage: FCurrentPageButton.Checked := FCurrentPageButton.Enabled;
    RangePages: FPagesButton.Checked := FPagesButton.Enabled;
  end;
  if not (FSelectionButton.Checked or FCurrentPageButton.Checked or FPagesButton.Checked) then
    FAllButton.Checked := True;
  if FJob.PagesText <> '' then
    FPagesEdit.Text := FJob.PagesText
  else
    FPagesEdit.Text := PageRangesText(FJob.Pages);
  FCopiesBox.Value := FJob.Copies;
  FCollateBox.Checked := FJob.Collate;
  CopiesChanged(nil);
end;

function TPrintDialog.ChosenPrinter: TPrinterInfo;
begin
  if (FPrinterList.ItemIndex >= 0) and (FPrinterList.ItemIndex <= High(FPrinters)) then
    Result := FPrinters[FPrinterList.ItemIndex]
  else
    Result := FPrinters[0];
end;

procedure TPrintDialog.ChoosePrinterNamed(const Name: string);
var
  Index: LongInt;
begin
  for Index := 0 to High(FPrinters) do
    if SameText(FPrinters[Index].Name, Name) then
      FPrinterList.ItemIndex := Index;
end;

procedure TPrintDialog.PrinterChosen(Sender: TControl);
begin
  FDetails.ShowPrinter(ChosenPrinter);
  FJob.PrinterName := ChosenPrinter.Name;
  FCopiesBox.Maximum := ChosenPrinter.MaximumCopies;
end;

{ Enter or a double click on a printer prints with it, as Print does. }
procedure TPrintDialog.PrinterActivated(Sender: TControl);
begin
  if Accept then
    EndModal(ResultOk);
end;

procedure TPrintDialog.PreferencesClicked(Sender: TControl);
var
  Current: TPrintJobSettings;
begin
  Current := GetJob;
  if EditPrinterPreferences(ChosenPrinter, Current, Self) then
  begin
    FJob.Page := Current.Page;
    FJob.Order := Current.Order;
  end;
end;

procedure TPrintDialog.FindPrinterClicked(Sender: TControl);
var
  Name: string;
begin
  if FindPrinterByDialog(Self, Name) then
  begin
    ChoosePrinterNamed(Name);
    PrinterChosen(nil);
  end;
end;

procedure TPrintDialog.PagesTyped(Sender: TControl);
begin
  if FPagesButton.Enabled and (FPagesEdit.Text <> '') then
    FPagesButton.Checked := True;
end;

procedure TPrintDialog.CopiesChanged(Sender: TControl);
begin
  { Collating means nothing for one copy (XP greys it then too). }
  FCollateBox.Enabled := FCopiesBox.IntegerValue > 1;
  FCollatePicture.Collated := FCollateBox.Checked;
end;

function TPrintDialog.GetJob: TPrintJobSettings;
var
  Ranges: TPageRanges;
begin
  Result := FJob;
  Result.PrinterName := ChosenPrinter.Name;
  Result.PrintToFile := FPrintToFileBox.Visible and FPrintToFileBox.Checked;
  if FSelectionButton.Checked then
    Result.Range := RangeSelection
  else if FCurrentPageButton.Checked then
    Result.Range := RangeCurrentPage
  else if FPagesButton.Checked then
    Result.Range := RangePages
  else
    Result.Range := RangeAll;
  Result.PagesText := Trim(FPagesEdit.Text);
  if ParsePageRanges(Result.PagesText, Ranges) then
    Result.Pages := Ranges
  else
    Result.Pages := nil;
  Result.Copies := FCopiesBox.IntegerValue;
  if Result.Copies < 1 then
    Result.Copies := 1;
  Result.Collate := FCollateBox.Checked;
end;

function TPrintDialog.Accept: Boolean;
var
  Ranges: TPageRanges;
  Index, Lowest: LongInt;
  Bad: Boolean;
begin
  Result := True;
  if not FPagesButton.Checked then
    Exit;
  if not ParsePageRanges(FPagesEdit.Text, Ranges) then
  begin
    ShowMessageBox(Title, PageRangesHelp + '.', MessageOk, SignWarning, Self);
    FocusControl(FPagesEdit);
    FPagesEdit.SelectAll;
    Exit(False);
  end;
  if FMaximumPage <= 0 then
    Exit;
  Lowest := FMinimumPage;
  if Lowest < 1 then
    Lowest := 1;
  Bad := False;
  for Index := 0 to High(Ranges) do
    Bad := Bad or (Ranges[Index].First < Lowest) or (Ranges[Index].First > FMaximumPage) or
      (Ranges[Index].Last > FMaximumPage);
  if Bad then
  begin
    ShowMessageBox(Title, Format('This value is not within the page range. Enter a number between %d and %d.',
      [Lowest, FMaximumPage]), MessageOk, SignWarning, Self);
    FocusControl(FPagesEdit);
    FPagesEdit.SelectAll;
    Result := False;
  end;
end;

procedure TPrintDialog.Apply;
begin
  FAppliedJob := GetJob;
  FApplied := True;
  inherited Apply;
end;

function ChoosePrintJob(var Job: TPrintJobSettings; Options: TPrintDialogOptions; AOwner: TWindow;
  MinimumPage: LongInt; MaximumPage: LongInt): Boolean;
var
  Dialog: TPrintDialog;
begin
  Dialog := TPrintDialog.CreatePrintDialog('Print', Job, Options, AOwner);
  try
    Dialog.SetPageLimits(MinimumPage, MaximumPage);
    Result := Dialog.Execute;
    if Result then
      Job := Dialog.Job
    else if Dialog.Applied then
      Job := Dialog.AppliedJob;
  finally
    Dialog.Free;
  end;
end;

end.
