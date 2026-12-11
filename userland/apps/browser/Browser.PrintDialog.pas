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
  The print dialog (File > Print...) and Page Setup (File > Page
  Setup...): one dialog, Page Setup without the destination and the
  range. The system has no printers, so the destination is Save as PDF.
  - Print range: all pages, or pages from .. to;
  - Page: paper, orientation, scale, margins, and whether the page's
    own @page size and margins win;
  - Headers and footers: left, centre and right of each (blank, title,
    address, date, page number, page n of m), like Firefox's;
  - Print background colours and images.
}
unit Browser.PrintDialog;

{$mode objfpc}
{$H+}

interface

uses
  Windowing.Windows,
  WebView.PrintSettings;

{ The print dialog; True (Settings changed) on Print. }
function EditPrintSettings(Owner: TWindow; var Settings: TPrintSettings): Boolean;
{ Page Setup; True (Settings changed) on OK. }
function EditPageSetup(Owner: TWindow; var Settings: TPrintSettings): Boolean;

implementation

uses
  SysUtils,
  Controls.Base,
  Controls.Labels,
  Controls.Panels,
  Controls.Toggles,
  Controls.ComboBox,
  Controls.NumericUpDown,
  Controls.CommonDialogs;

const
  DialogWidth = 470;
  MarginNames: array[0..3] of string = ('Default (0.5 in)', 'None', 'Narrow (0.25 in)', 'Wide (1 in)');
  MarginPoints: array[0..3] of Double = (36, 0, 18, 72);
  PlaceNames: array[0..2] of string = ('Left', 'Centre', 'Right');

type
  TPrintDialog = class(TCommonDialog)
  public
    AllPages, SomePages: TRadioButton;
    FromPage, ToPage: TNumericUpDown;
    Paper, Margins: TComboBox;
    Portrait, Landscape: TRadioButton;
    ScaleNumber: TNumericUpDown;
    PageRules, Backgrounds: TCheckBox;
    Headers, Footers: array[0..2] of TComboBox;
    procedure RangeEdited(Sender: TControl);
  end;

procedure TPrintDialog.RangeEdited(Sender: TControl);
begin
  SomePages.Checked := True;
end;

function AddLabel(Parent: TControl; const Text: string; Left, Top, Width: LongInt): TLabel;
begin
  Result := TLabel.Create(Parent);
  Result.Text := Text;
  Result.SetBounds(Left, Top + 3, Width, 18);
end;

function AddRadio(Parent: TControl; const Text: string; Left, Top, Width: LongInt): TRadioButton;
begin
  Result := TRadioButton.Create(Parent);
  Result.Text := Text;
  Result.SetBounds(Left, Top, Width, 20);
end;

function AddCombo(Parent: TControl; const Items: array of string; Left, Top, Width: LongInt): TComboBox;
var
  Index: Integer;
begin
  Result := TComboBox.Create(Parent);
  for Index := 0 to High(Items) do
    Result.Items.Add(Items[Index]);
  Result.SetBounds(Left, Top, Width, 22);
  Result.ItemIndex := 0;
end;

function AddNumber(Parent: TControl; Minimum, Maximum, Value: Double; Left, Top, Width: LongInt): TNumericUpDown;
begin
  Result := TNumericUpDown.Create(Parent);
  Result.Minimum := Minimum;
  Result.Maximum := Maximum;
  Result.Value := Value;
  Result.SetBounds(Left, Top, Width, 22);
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

function PaperNames: TStringArray;
var
  Kind: TPaperKind;
begin
  Result := nil;
  SetLength(Result, Ord(High(TPaperKind)) + 1);
  for Kind := Low(TPaperKind) to High(TPaperKind) do
    Result[Ord(Kind)] := PaperName(Kind);
end;

function MarginChoice(constref Settings: TPrintSettings): Integer;
var
  Index: Integer;
begin
  Result := 0;
  for Index := 0 to High(MarginPoints) do
    if (Abs(Settings.MarginTop - MarginPoints[Index]) < 0.5) and (Abs(Settings.MarginLeft - MarginPoints[Index]) < 0.5) then
      Exit(Index);
end;

function RunDialog(Owner: TWindow; var Settings: TPrintSettings; WithRange: Boolean): Boolean;
var
  Dialog: TPrintDialog;
  Group: TGroupBox;
  Top, Height, Place: Integer;
  Fields: TStringArray;
begin
  Height := 336;
  if WithRange then
    Height := Height + 88;
  if WithRange then
    Dialog := TPrintDialog.CreateDialog('Print', DialogWidth, Height, Owner)
  else
    Dialog := TPrintDialog.CreateDialog('Page Setup', DialogWidth, Height, Owner);
  try
    Top := DialogMargin;
    if WithRange then
    begin
      AddLabel(Dialog.Root, 'Printer:', DialogMargin, Top, 80);
      AddLabel(Dialog.Root, 'Save as PDF (there are no printers on this system)', 96, Top, 360);
      Inc(Top, 28);
      Group := TGroupBox.Create(Dialog.Root);
      Group.Text := 'Print range';
      Group.SetBounds(DialogMargin, Top, DialogWidth - 2 * DialogMargin, 54);
      Dialog.AllPages := AddRadio(Group, '&All pages', 12, 22, 120);
      Dialog.SomePages := AddRadio(Group, 'Pa&ges', 140, 22, 70);
      Dialog.FromPage := AddNumber(Group, 1, 9999, 1, 214, 21, 70);
      AddLabel(Group, 'to', 292, 21, 20);
      Dialog.ToPage := AddNumber(Group, 1, 9999, 1, 318, 21, 70);
      if Settings.FirstPage > 0 then
      begin
        Dialog.SomePages.Checked := True;
        Dialog.FromPage.Value := Settings.FirstPage;
        Dialog.ToPage.Value := Settings.LastPage;
      end
      else
        Dialog.AllPages.Checked := True;
      Dialog.FromPage.OnValueChanged := @Dialog.RangeEdited;
      Dialog.ToPage.OnValueChanged := @Dialog.RangeEdited;
      Inc(Top, 60);
    end;

    Group := TGroupBox.Create(Dialog.Root);
    Group.Text := 'Page';
    Group.SetBounds(DialogMargin, Top, DialogWidth - 2 * DialogMargin, 136);
    AddLabel(Group, 'Pa&per:', 12, 22, 90);
    Dialog.Paper := AddCombo(Group, PaperNames, 110, 22, 200);
    Dialog.Paper.ItemIndex := Ord(Settings.Paper);
    AddLabel(Group, 'Orientation:', 12, 50, 90);
    Dialog.Portrait := AddRadio(Group, 'P&ortrait', 110, 50, 100);
    Dialog.Landscape := AddRadio(Group, '&Landscape', 214, 50, 110);
    Dialog.Portrait.Checked := not Settings.Landscape;
    Dialog.Landscape.Checked := Settings.Landscape;
    AddLabel(Group, '&Scale (%):', 12, 78, 90);
    Dialog.ScaleNumber := AddNumber(Group, 30, 200, Settings.Scale, 110, 78, 80);
    AddLabel(Group, '&Margins:', 210, 78, 70);
    Dialog.Margins := AddCombo(Group, MarginNames, 280, 78, 150);
    Dialog.Margins.ItemIndex := MarginChoice(Settings);
    Dialog.PageRules := TCheckBox.Create(Group);
    Dialog.PageRules.Text := 'Use the page''s own page si&ze and margins (@page)';
    Dialog.PageRules.SetBounds(12, 108, 400, 20);
    Dialog.PageRules.Checked := Settings.UsePageRules;
    Inc(Top, 142);

    Group := TGroupBox.Create(Dialog.Root);
    Group.Text := 'Headers and footers';
    Group.SetBounds(DialogMargin, Top, DialogWidth - 2 * DialogMargin, 104);
    Fields := FieldNames;
    for Place := 0 to 2 do
      AddLabel(Group, PlaceNames[Place], 80 + Place * 124, 18, 110);
    AddLabel(Group, '&Header:', 12, 40, 66);
    AddLabel(Group, '&Footer:', 12, 70, 66);
    for Place := 0 to 2 do
    begin
      Dialog.Headers[Place] := AddCombo(Group, Fields, 80 + Place * 124, 40, 116);
      Dialog.Headers[Place].ItemIndex := Ord(Settings.Header[Place]);
      Dialog.Footers[Place] := AddCombo(Group, Fields, 80 + Place * 124, 70, 116);
      Dialog.Footers[Place].ItemIndex := Ord(Settings.Footer[Place]);
    end;
    Inc(Top, 110);

    Dialog.Backgrounds := TCheckBox.Create(Dialog.Root);
    Dialog.Backgrounds.Text := 'Print &background colors and images';
    Dialog.Backgrounds.SetBounds(DialogMargin + 4, Top + 2, 400, 20);
    Dialog.Backgrounds.Checked := Settings.PrintBackgrounds;

    Dialog.AddOkAndCancel(DialogWidth, Height);
    if WithRange then
      Dialog.OkButton.Text := '&Print';
    Result := Dialog.Execute;
    if not Result then
      Exit;
    if WithRange then
    begin
      Settings.FirstPage := 0;
      Settings.LastPage := 0;
      if Dialog.SomePages.Checked then
      begin
        Settings.FirstPage := Dialog.FromPage.IntegerValue;
        Settings.LastPage := Dialog.ToPage.IntegerValue;
        if Settings.LastPage < Settings.FirstPage then
          Settings.LastPage := Settings.FirstPage;
      end;
    end;
    if Dialog.Paper.ItemIndex >= 0 then
      Settings.Paper := TPaperKind(Dialog.Paper.ItemIndex);
    Settings.Landscape := Dialog.Landscape.Checked;
    Settings.Scale := Dialog.ScaleNumber.IntegerValue;
    if Dialog.Margins.ItemIndex >= 0 then
    begin
      Settings.MarginTop := MarginPoints[Dialog.Margins.ItemIndex];
      Settings.MarginRight := Settings.MarginTop;
      Settings.MarginBottom := Settings.MarginTop;
      Settings.MarginLeft := Settings.MarginTop;
    end;
    Settings.UsePageRules := Dialog.PageRules.Checked;
    for Place := 0 to 2 do
    begin
      if Dialog.Headers[Place].ItemIndex >= 0 then
        Settings.Header[Place] := THeaderFooterField(Dialog.Headers[Place].ItemIndex);
      if Dialog.Footers[Place].ItemIndex >= 0 then
        Settings.Footer[Place] := THeaderFooterField(Dialog.Footers[Place].ItemIndex);
    end;
    Settings.PrintBackgrounds := Dialog.Backgrounds.Checked;
  finally
    Dialog.Free;
  end;
end;

function EditPrintSettings(Owner: TWindow; var Settings: TPrintSettings): Boolean;
begin
  Result := RunDialog(Owner, Settings, True);
end;

function EditPageSetup(Owner: TWindow; var Settings: TPrintSettings): Boolean;
begin
  Result := RunDialog(Owner, Settings, False);
end;

end.
