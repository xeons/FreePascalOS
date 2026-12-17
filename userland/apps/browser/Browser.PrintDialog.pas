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
  The browser's print dialog (File > Print...) and Page Setup (File >
  Page Setup...), the system's own (Controls.PrintDialog, Controls.
  PageSetupDialog) with the web's choices added:

  - Page Setup: paper, source, orientation and margins in the user's
    units with the page's picture, the header's and footer's left,
    centre and right (blank, title, address, date, page number, page n
    of m, as Firefox has them), and Options: the scale, background
    colours and images, and whether the page's own @page size and
    margins win;
  - Print: the printer (Save as PDF), its preferences (paper and
    orientation), the pages (all, or ranges such as 1-3,5), copies and
    collation, and an Options page with the same three choices.
}
unit Browser.PrintDialog;

{$mode objfpc}
{$H+}

interface

uses
  Windowing.Windows,
  WebView.PrintSettings;

{ The print dialog; True (Settings changed) on Print. Settings' pages,
  copies and order are this print's. }
function EditPrintSettings(Owner: TWindow; var Settings: TPrintSettings): Boolean;
{ Page Setup; True (Settings changed) on OK. }
function EditPageSetup(Owner: TWindow; var Settings: TPrintSettings): Boolean;

implementation

uses
  SysUtils,
  Configuration.PaperSizes,
  Configuration.PageSetup,
  Configuration.PageHeaders,
  Configuration.PageRanges,
  Configuration.Printers,
  Controls.Base,
  Controls.Labels,
  Controls.Toggles,
  Controls.NumericUpDown,
  Controls.PageSetupDialog,
  Controls.PrintDialog;

var
  { Where the paper comes from: the web view has no use for it, the
    dialogs show it. }
  PaperSource: TPaperSource = SourceAutomatic;

type
  { The web's own choices, on a page or group of either dialog. }
  TWebPrintOptions = class
  public
    ScaleNumber: TNumericUpDown;
    PageRules, Backgrounds: TCheckBox;
    procedure Build(Parent: TControl; constref Settings: TPrintSettings);
    procedure Take(var Settings: TPrintSettings);
  end;

procedure TWebPrintOptions.Build(Parent: TControl; constref Settings: TPrintSettings);
var
  Caption: TLabel;
begin
  Caption := TLabel.Create(Parent);
  Caption.Text := '&Scale (%):';
  Caption.SetBounds(12, 23, 80, 18);
  ScaleNumber := TNumericUpDown.Create(Parent);
  ScaleNumber.SetRange(30, 200);
  ScaleNumber.Value := Settings.Scale;
  ScaleNumber.SetBounds(96, 20, 70, 22);
  Backgrounds := TCheckBox.Create(Parent);
  Backgrounds.Text := 'Print &background colors and images';
  Backgrounds.SetBounds(190, 21, 220, 20);
  Backgrounds.Checked := Settings.PrintBackgrounds;
  PageRules := TCheckBox.Create(Parent);
  PageRules.Text := 'Use the page''s own page si&ze and margins (@page)';
  PageRules.SetBounds(12, 48, 400, 20);
  PageRules.Checked := Settings.UsePageRules;
end;

procedure TWebPrintOptions.Take(var Settings: TPrintSettings);
begin
  Settings.Scale := ScaleNumber.IntegerValue;
  Settings.PrintBackgrounds := Backgrounds.Checked;
  Settings.UsePageRules := PageRules.Checked;
end;

function PageSetupOf(constref Settings: TPrintSettings): TPageSetup;
begin
  Result := DefaultPageSetup(UserMeasurementUnits, '', '');
  Result.Paper := Settings.Paper;
  Result.Source := PaperSource;
  Result.Landscape := Settings.Landscape;
  Result.Margins := MakeMargins(Settings.MarginTop, Settings.MarginRight, Settings.MarginBottom,
    Settings.MarginLeft);
end;

procedure TakePageSetup(constref Setup: TPageSetup; var Settings: TPrintSettings);
begin
  Settings.Paper := Setup.Paper;
  PaperSource := Setup.Source;
  Settings.Landscape := Setup.Landscape;
  Settings.MarginTop := Setup.Margins.Top;
  Settings.MarginRight := Setup.Margins.Right;
  Settings.MarginBottom := Setup.Margins.Bottom;
  Settings.MarginLeft := Setup.Margins.Left;
end;

function FieldNames: TStringArray;
var
  Field: THeaderFooterField;
begin
  Result := nil;
  SetLength(Result, Ord(High(THeaderFooterField)) + 1);
  for Field := Low(THeaderFooterField) to High(THeaderFooterField) do
    Result[Ord(Field)] := HeaderFooterFieldName(Field);
end;

function EditPageSetup(Owner: TWindow; var Settings: TPrintSettings): Boolean;
var
  Dialog: TPageSetupDialog;
  Options: TWebPrintOptions;
  Place: THeaderPlace;
begin
  Dialog := TPageSetupDialog.CreatePageSetupDialog('Page Setup', PageSetupOf(Settings),
    [PageSetupHeaderFooterPlaces], Owner, 78);
  Options := TWebPrintOptions.Create;
  try
    Dialog.SetPlaceChoices(FieldNames);
    for Place := Low(THeaderPlace) to High(THeaderPlace) do
    begin
      Dialog.HeaderPlace[Place] := Ord(Settings.Header[Ord(Place)]);
      Dialog.FooterPlace[Place] := Ord(Settings.Footer[Ord(Place)]);
    end;
    Options.Build(Dialog.ExtraBox, Settings);
    Result := Dialog.Execute;
    if not Result then
      Exit;
    TakePageSetup(Dialog.Setup, Settings);
    for Place := Low(THeaderPlace) to High(THeaderPlace) do
    begin
      if Dialog.HeaderPlace[Place] >= 0 then
        Settings.Header[Ord(Place)] := THeaderFooterField(Dialog.HeaderPlace[Place]);
      if Dialog.FooterPlace[Place] >= 0 then
        Settings.Footer[Ord(Place)] := THeaderFooterField(Dialog.FooterPlace[Place]);
    end;
    Options.Take(Settings);
  finally
    Options.Free;
    Dialog.Free;
  end;
end;

{ The print's job as the dialog takes it. }
function JobOf(constref Settings: TPrintSettings): TPrintJobSettings;
var
  Ranges: TPageRanges;
begin
  Result := DefaultPrintJobSettings(PageSetupOf(Settings));
  Result.Copies := Settings.Copies;
  Result.Collate := Settings.Collate;
  if Settings.BackToFront then
    Result.Order := OrderBackToFront;
  if (Settings.PageRanges <> '') and ParsePageRanges(Settings.PageRanges, Ranges) then
  begin
    Result.Range := RangePages;
    Result.Pages := Ranges;
    Result.PagesText := Settings.PageRanges;
  end;
end;

procedure TakeJob(constref Job: TPrintJobSettings; var Settings: TPrintSettings);
begin
  TakePageSetup(Job.Page, Settings);
  Settings.FirstPage := 0;
  Settings.LastPage := 0;
  Settings.PageRanges := '';
  if Job.Range = RangePages then
    Settings.PageRanges := PageRangesText(Job.Pages);
  Settings.Copies := Job.Copies;
  Settings.Collate := Job.Collate;
  Settings.BackToFront := Job.Order = OrderBackToFront;
end;

function EditPrintSettings(Owner: TWindow; var Settings: TPrintSettings): Boolean;
var
  Dialog: TPrintDialog;
  Options: TWebPrintOptions;
begin
  Dialog := TPrintDialog.CreatePrintDialog('Print', JobOf(Settings), [PrintShowFindPrinter], Owner);
  Options := TWebPrintOptions.Create;
  try
    Options.Build(Dialog.AddPage('Options'), Settings);
    Result := Dialog.Execute;
    if Result then
      TakeJob(Dialog.Job, Settings)
    else if Dialog.Applied then
      TakeJob(Dialog.AppliedJob, Settings);
    if Result or Dialog.Applied then
      Options.Take(Settings);
  finally
    Options.Free;
    Dialog.Free;
  end;
end;

end.
