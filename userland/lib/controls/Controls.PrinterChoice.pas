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
  The printer a page is set up for (Page Setup's Printer... button):
  the printers in a list with the chosen one's status, kind, place and
  comment, and its Properties (Controls.PrinterPreferences), which can
  change the paper and the orientation the page setup shows.
}
unit Controls.PrinterChoice;

{$mode objfpc}
{$H+}

interface

uses
  Windowing.Windows,
  Configuration.Printers,
  Controls.Base,
  Controls.Buttons,
  Controls.ComboBox,
  Controls.CommonDialogs,
  Controls.PrinterDetails;

type
  TPrinterChoiceDialog = class(TCommonDialog)
  private
    FPrinters: TPrinterInfos;
    FJob: TPrintJobSettings;
    FNameBox: TComboBox;
    FPropertiesButton: TButton;
    FDetails: TPrinterDetails;
    procedure PrinterChanged(Sender: TControl);
    procedure PropertiesClicked(Sender: TControl);
    function ChosenPrinter: TPrinterInfo;
  public
    constructor CreatePrinterChoice(constref Job: TPrintJobSettings; AOwner: TWindow);
    { The printer chosen and its preferences (paper, source, orientation). }
    property Job: TPrintJobSettings read FJob;
    property NameBox: TComboBox read FNameBox;
    property PropertiesButton: TButton read FPropertiesButton;
    property Details: TPrinterDetails read FDetails;
  end;

{ True (Job's printer and page changed) on OK. }
function ChoosePrinter(var Job: TPrintJobSettings; AOwner: TWindow): Boolean;

implementation

uses
  SysUtils,
  Controls.Labels,
  Controls.Panels,
  Controls.PrinterPreferences;

const
  DialogWidth = 400;
  DialogHeight = 178;

constructor TPrinterChoiceDialog.CreatePrinterChoice(constref Job: TPrintJobSettings; AOwner: TWindow);
var
  Group: TGroupBox;
  Caption: TLabel;
  Index: LongInt;
begin
  inherited CreateDialog('Page Setup', DialogWidth, DialogHeight, AOwner);
  FJob := Job;
  FPrinters := SystemPrinters;
  Group := TGroupBox.Create(Root);
  Group.Text := 'Printer';
  Group.SetBounds(DialogMargin, DialogMargin, DialogWidth - 2 * DialogMargin, 128);
  Caption := TLabel.Create(Group);
  Caption.Text := '&Name:';
  Caption.SetBounds(12, 24, 64, 18);
  FNameBox := TComboBox.Create(Group);
  FNameBox.SetBounds(76, 20, 210, 22);
  for Index := 0 to High(FPrinters) do
  begin
    FNameBox.Items.Add(FPrinters[Index].Name);
    if SameText(FPrinters[Index].Name, Job.PrinterName) then
      FNameBox.ItemIndex := Index;
  end;
  if FNameBox.ItemIndex < 0 then
    FNameBox.ItemIndex := 0;
  FPropertiesButton := TButton.Create(Group);
  FPropertiesButton.Text := '&Properties...';
  FPropertiesButton.SetBounds(294, 19, 82, DialogButtonHeight);
  FPropertiesButton.OnClick := @PropertiesClicked;
  FDetails := TPrinterDetails.Create(Group);
  FDetails.SetBounds(12, 50, 360, PrinterDetailsHeight);
  FNameBox.OnChange := @PrinterChanged;
  AddOkAndCancel(DialogWidth, DialogHeight);
  PrinterChanged(nil);
end;

function TPrinterChoiceDialog.ChosenPrinter: TPrinterInfo;
begin
  Result := FPrinters[FNameBox.ItemIndex];
end;

procedure TPrinterChoiceDialog.PrinterChanged(Sender: TControl);
begin
  FDetails.ShowPrinter(ChosenPrinter);
  FJob.PrinterName := ChosenPrinter.Name;
end;

procedure TPrinterChoiceDialog.PropertiesClicked(Sender: TControl);
begin
  EditPrinterPreferences(ChosenPrinter, FJob, Self);
end;

function ChoosePrinter(var Job: TPrintJobSettings; AOwner: TWindow): Boolean;
var
  Dialog: TPrinterChoiceDialog;
begin
  Dialog := TPrinterChoiceDialog.CreatePrinterChoice(Job, AOwner);
  try
    Result := Dialog.Execute;
    if Result then
      Job := Dialog.Job;
  finally
    Dialog.Free;
  end;
end;

end.
