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
  Paint's File > Page Setup... and File > Print... (Ctrl+P).

  Page Setup is the system's dialog (paper, orientation, margins, the
  page's picture) with Paint's own choices under it, as XP's Paint has
  them: Scaling (Adjust to a percentage of the picture's size, or Fit
  to one page) and Centering (across, down). They are kept in the
  user's settings:

    Paint/PageSetup/...         Configuration.PageSetup
    Paint/Print/Scale = 100     percent; 0: fit to one page
    Paint/Print/CenterAcross = false
    Paint/Print/CenterDown = false

  Print shows the print dialog (pages: the sheets a large picture goes
  over) and writes the PDF where a save dialog says.
}
unit Paint.PrintCommands;

{$mode objfpc}
{$H+}

interface

uses
  Windowing.Windows,
  Image.Model;

procedure ShowPaintPageSetup(Owner: TWindow);
procedure PrintPicture(Owner: TWindow; Image: TImage; const Name, Folder: string);

implementation

uses
  Classes,
  SysUtils,
  Configuration.Settings,
  Configuration.Locations,
  Configuration.PageSetup,
  Configuration.PageRanges,
  Configuration.Printers,
  Controls.Base,
  Controls.Labels,
  Controls.Toggles,
  Controls.NumericUpDown,
  Controls.MessageBoxes,
  Controls.FileDialog,
  Controls.PageSetupDialog,
  Controls.PrintDialog,
  Paint.Settings,
  Paint.Printing,
  Paint.Output;

const
  ScaleSetting = 'Paint/Print/Scale';
  CenterAcrossSetting = 'Paint/Print/CenterAcross';
  CenterDownSetting = 'Paint/Print/CenterDown';

procedure ReadPrintChoices(out Setup: TPageSetup; out Layout: TPicturePrintLayout);
var
  Store: TSettings;
begin
  Store := OpenSettings;
  try
    Setup := ReadPageSetup(Store, PaintSettingsGroup, DefaultPageSetup(ReadMeasurementUnits(Store), '', ''));
    Layout.ScalePercent := Store.ReadIntegerWithin(ScaleSetting, 100, 0, 400);
    Layout.CenterAcross := Store.ReadBoolean(CenterAcrossSetting, False);
    Layout.CenterDown := Store.ReadBoolean(CenterDownSetting, False);
  finally
    Store.Free;
  end;
end;

procedure WritePrintChoices(constref Setup: TPageSetup; constref Layout: TPicturePrintLayout);
var
  Store: TSettings;
begin
  Store := OpenSettings;
  try
    WritePageSetup(Store, PaintSettingsGroup, Setup);
    Store.WriteInteger(ScaleSetting, Layout.ScalePercent);
    Store.WriteBoolean(CenterAcrossSetting, Layout.CenterAcross);
    Store.WriteBoolean(CenterDownSetting, Layout.CenterDown);
  finally
    Store.Free;
  end;
end;

procedure ShowPaintPageSetup(Owner: TWindow);
var
  Setup: TPageSetup;
  Layout: TPicturePrintLayout;
  Dialog: TPageSetupDialog;
  Caption: TLabel;
  AdjustButton, FitButton: TRadioButton;
  Percent: TNumericUpDown;
  AcrossBox, DownBox: TCheckBox;
begin
  ReadPrintChoices(Setup, Layout);
  Dialog := TPageSetupDialog.CreatePageSetupDialog('Page Setup', Setup, [], Owner, 82);
  try
    Dialog.ExtraBox.Text := 'Scaling and centering';
    AdjustButton := TRadioButton.Create(Dialog.ExtraBox);
    AdjustButton.Text := 'A&djust to:';
    AdjustButton.SetBounds(12, 22, 90, 20);
    Percent := TNumericUpDown.Create(Dialog.ExtraBox);
    Percent.SetRange(10, 400);
    Percent.SetBounds(104, 21, 64, 22);
    Caption := TLabel.Create(Dialog.ExtraBox);
    Caption.Text := '% normal size';
    Caption.SetBounds(172, 24, 100, 18);
    FitButton := TRadioButton.Create(Dialog.ExtraBox);
    FitButton.Text := 'F&it to one page';
    FitButton.SetBounds(12, 50, 140, 20);
    AcrossBox := TCheckBox.Create(Dialog.ExtraBox);
    AcrossBox.Text := 'Center &horizontally';
    AcrossBox.SetBounds(270, 22, 150, 20);
    DownBox := TCheckBox.Create(Dialog.ExtraBox);
    DownBox.Text := 'Center &vertically';
    DownBox.SetBounds(270, 50, 150, 20);
    if Layout.ScalePercent > 0 then
    begin
      AdjustButton.Checked := True;
      Percent.Value := Layout.ScalePercent;
    end
    else
    begin
      FitButton.Checked := True;
      Percent.Value := 100;
    end;
    AcrossBox.Checked := Layout.CenterAcross;
    DownBox.Checked := Layout.CenterDown;
    if not Dialog.Execute then
      Exit;
    if FitButton.Checked then
      Layout.ScalePercent := 0
    else
      Layout.ScalePercent := Percent.IntegerValue;
    Layout.CenterAcross := AcrossBox.Checked;
    Layout.CenterDown := DownBox.Checked;
    WritePrintChoices(Dialog.Setup, Layout);
    Say('page-setup scale ' + IntToStr(Layout.ScalePercent));
  finally
    Dialog.Free;
  end;
end;

function WriteBytes(const Path: string; const Data: TBytes): Boolean;
var
  Stream: TFileStream;
begin
  Result := False;
  try
    Stream := TFileStream.Create(Path, fmCreate);
    try
      if Length(Data) > 0 then
        Stream.WriteBuffer(Data[0], Length(Data));
    finally
      Stream.Free;
    end;
    Result := True;
  except
    on E: Exception do
      Result := False;
  end;
end;

procedure PrintPicture(Owner: TWindow; Image: TImage; const Name, Folder: string);
var
  Setup: TPageSetup;
  Layout: TPicturePrintLayout;
  Job: TPrintJobSettings;
  Printer: TPicturePrinter;
  Pdf: TBytes;
  Order: TPageNumbers;
  Path, Title: string;
  Destination: TPrinterInfo;
  Problem: string;
begin
  ReadPrintChoices(Setup, Layout);
  Job := DefaultPrintJobSettings(Setup);
  Printer := TPicturePrinter.Create(Image, Job.Page, Layout);
  try
    if not ChoosePrintJob(Job, [PrintShowFindPrinter], Owner, 1, Printer.PageCount) then
      Exit;
  finally
    Printer.Free;
  end;
  Printer := TPicturePrinter.Create(Image, Job.Page, Layout);
  try
    Order := PagesToPrint(Job, Printer.PageCount, 1);
    Pdf := Printer.WritePdf(Order, Name);
  finally
    Printer.Free;
  end;
  { A print service printer takes the PDF document (the copies are in
    it, PagesToPrint's). }
  if not Job.PrintToFile and FindPrinter(Job.PrinterName, Destination) and
     (Destination.Output = OutputPrintService) then
  begin
    if SendToPrintService(Destination.Name, ExtractFileName(Name), Pdf, 1, Problem) then
      Say('printed to ' + Destination.Name + ' ' + IntToStr(Length(Order)))
    else
      ShowMessageBox('Paint', 'The pages could not be printed on ' + Destination.Name + ': ' + Problem + '.', MessageOk,
        SignError, Owner);
    Exit;
  end;
  if Job.PrintToFile then
    Title := 'Print to File'
  else
    Title := 'Save Print Output As';
  if not ChooseFileToSave(Title, Folder, '*.pdf', Path, ChangeFileExt(Name, '') + '.pdf') then
    Exit;
  if LowerCase(ExtractFileExt(Path)) <> '.pdf' then
    Path := Path + '.pdf';
  if WriteBytes(Path, Pdf) then
    Say('printed ' + Path + ' ' + IntToStr(Length(Order)))
  else
    ShowMessageBox('Paint', 'The pages could not be written to ' + Path + '.', MessageOk, SignError, Owner);
end;

end.
